-- 001_schema.sql: roles, schema hb, tables, constraints, seed data.
--
-- MUST be run as a superuser. It runs ALTER ROLE ... NOSUPERUSER NOBYPASSRLS
-- on the hb roles and REVOKE CREATE ON SCHEMA public, and both need
-- superuser. It stops at once with a clear message if the caller is not one.
-- Safe to run any number of times. No passwords are set here.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL client_min_messages = warning;

DO $$
BEGIN
  IF current_setting('server_version_num')::int < 150000 THEN
    RAISE EXCEPTION 'hb requires PostgreSQL 15 or later';
  END IF;
  IF NOT coalesce((SELECT r.rolsuper FROM pg_roles r WHERE r.rolname = current_user), false) THEN
    RAISE EXCEPTION '001_schema.sql must be run as a superuser (current role: %)', current_user
      USING HINT = 'It alters role attributes (NOSUPERUSER, NOBYPASSRLS) and revokes CREATE on schema public.';
  END IF;
END
$$;

-- Roles ------------------------------------------------------------------
-- hb_owner: owns every object, NOLOGIN, used only for setup.
-- hb_bot:   NOLOGIN group that carries the grants common to all four bots.
-- chief_a, chief_b, spec_a, spec_b: the bot login roles (no password here).
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['hb_owner', 'hb_bot'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I NOLOGIN', r);
    END IF;
    EXECUTE format('ALTER ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS', r);
  END LOOP;

  FOREACH r IN ARRAY ARRAY['chief_a', 'chief_b', 'spec_a', 'spec_b'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I LOGIN', r);
    END IF;
    EXECUTE format('ALTER ROLE %I LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS', r);
    IF NOT EXISTS (
      SELECT 1
      FROM pg_auth_members m
      JOIN pg_roles g ON g.oid = m.roleid AND g.rolname = 'hb_bot'
      JOIN pg_roles u ON u.oid = m.member AND u.rolname = r
    ) THEN
      EXECUTE format('GRANT hb_bot TO %I', r);
    END IF;
  END LOOP;
END
$$;

-- Schema -----------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS hb AUTHORIZATION hb_owner;
ALTER SCHEMA hb OWNER TO hb_owner;
REVOKE ALL ON SCHEMA hb FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Anything hb_owner creates later gets no EXECUTE for PUBLIC.
ALTER DEFAULT PRIVILEGES FOR ROLE hb_owner REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- Bots ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hb.bots (
  slug text NOT NULL,
  kind text NOT NULL,
  side text NOT NULL,
  CONSTRAINT bots_pkey PRIMARY KEY (slug),
  CONSTRAINT bots_slug_format CHECK (slug ~ '^[a-z][a-z0-9_]{0,62}$'),
  CONSTRAINT bots_kind_check CHECK (kind IN ('chief', 'specialist')),
  CONSTRAINT bots_side_check CHECK (side IN ('a', 'b'))
);

INSERT INTO hb.bots (slug, kind, side) VALUES
  ('chief_a', 'chief',      'a'),
  ('chief_b', 'chief',      'b'),
  ('spec_a',  'specialist', 'a'),
  ('spec_b',  'specialist', 'b')
ON CONFLICT (slug) DO UPDATE SET kind = EXCLUDED.kind, side = EXCLUDED.side;

-- Allowed directions -------------------------------------------------------
CREATE TABLE IF NOT EXISTS hb.allowed_links (
  from_slug text NOT NULL,
  to_slug text NOT NULL,
  CONSTRAINT allowed_links_pkey PRIMARY KEY (from_slug, to_slug),
  CONSTRAINT allowed_links_from_fk FOREIGN KEY (from_slug) REFERENCES hb.bots (slug),
  CONSTRAINT allowed_links_to_fk FOREIGN KEY (to_slug) REFERENCES hb.bots (slug),
  CONSTRAINT allowed_links_no_self CHECK (from_slug <> to_slug)
);

INSERT INTO hb.allowed_links (from_slug, to_slug) VALUES
  ('chief_a', 'chief_b'), ('chief_b', 'chief_a'),
  ('chief_a', 'spec_a'),  ('spec_a',  'chief_a'),
  ('chief_b', 'spec_b'),  ('spec_b',  'chief_b'),
  ('spec_a',  'spec_b'),  ('spec_b',  'spec_a')
ON CONFLICT (from_slug, to_slug) DO NOTHING;

-- Message queue ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hb.messages (
  id bigint GENERATED ALWAYS AS IDENTITY,
  from_slug text NOT NULL,
  to_slug text NOT NULL,
  subject text NOT NULL,
  body jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'queued',
  created_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  acked_at timestamptz,
  claimed_by text,
  CONSTRAINT messages_pkey PRIMARY KEY (id),
  -- The database itself refuses any direction that is not in allowed_links.
  CONSTRAINT messages_link_fk FOREIGN KEY (from_slug, to_slug)
    REFERENCES hb.allowed_links (from_slug, to_slug),
  CONSTRAINT messages_subject_len CHECK (char_length(subject) BETWEEN 1 AND 200),
  CONSTRAINT messages_body_object CHECK (jsonb_typeof(body) = 'object'),
  CONSTRAINT messages_body_size CHECK (octet_length(body::text) <= 262144),
  CONSTRAINT messages_status_check CHECK (status IN ('queued', 'claimed', 'acked')),
  CONSTRAINT messages_claimed_by_recipient CHECK (claimed_by IS NULL OR claimed_by = to_slug),
  CONSTRAINT messages_status_fields CHECK (
    (status = 'queued'  AND claimed_at IS NULL     AND acked_at IS NULL     AND claimed_by IS NULL)
 OR (status = 'claimed' AND claimed_at IS NOT NULL AND acked_at IS NULL     AND claimed_by IS NOT NULL)
 OR (status = 'acked'   AND claimed_at IS NOT NULL AND acked_at IS NOT NULL AND claimed_by IS NOT NULL
                        AND acked_at >= claimed_at)
  )
);

-- Claim path: next queued message for a recipient, oldest first.
CREATE INDEX IF NOT EXISTS messages_claim_idx
  ON hb.messages (to_slug, status, id) WHERE status = 'queued';
-- Sender-side reads (RLS lets a sender see what it sent).
CREATE INDEX IF NOT EXISTS messages_from_idx ON hb.messages (from_slug, id);

-- Shared records (example joint-money ledger) --------------------------------
-- creator_side is the side of the bot that inserted the row. A trigger stamps
-- it from hb.bots.side and bots can never set or change it. Only the creator's
-- side may edit the description; either specialist may change settled.
-- DECISION: paid_by_side is recorded separately and may be either side,
-- independent of creator_side, because one side often records a shared
-- expense that the other side paid.
CREATE TABLE IF NOT EXISTS hb.shared_records (
  id bigint GENERATED ALWAYS AS IDENTITY,
  amount numeric(12, 2) NOT NULL,
  currency char(3) NOT NULL,
  description text NOT NULL,
  paid_by_side text NOT NULL,
  creator_side text NOT NULL,
  settled boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by text NOT NULL DEFAULT current_user,
  CONSTRAINT shared_records_pkey PRIMARY KEY (id),
  CONSTRAINT shared_records_amount_pos CHECK (amount > 0),
  CONSTRAINT shared_records_currency_fmt CHECK (currency ~ '^[A-Z]{3}$'),
  CONSTRAINT shared_records_description_len CHECK (char_length(description) BETWEEN 1 AND 500),
  CONSTRAINT shared_records_side_check CHECK (paid_by_side IN ('a', 'b')),
  CONSTRAINT shared_records_creator_side_check CHECK (creator_side IN ('a', 'b'))
);

-- Upgrade path for a database created before creator_side existed: take the
-- side from created_by when it is a bot, otherwise fall back to paid_by_side.
ALTER TABLE hb.shared_records ADD COLUMN IF NOT EXISTS creator_side text;
UPDATE hb.shared_records r SET creator_side = b.side
  FROM hb.bots b WHERE r.creator_side IS NULL AND b.slug = r.created_by;
UPDATE hb.shared_records SET creator_side = paid_by_side WHERE creator_side IS NULL;
ALTER TABLE hb.shared_records ALTER COLUMN creator_side SET NOT NULL;
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'hb.shared_records'::regclass AND conname = 'shared_records_creator_side_check'
  ) THEN
    ALTER TABLE hb.shared_records
      ADD CONSTRAINT shared_records_creator_side_check CHECK (creator_side IN ('a', 'b'));
  END IF;
END
$$;

-- Trigger functions ----------------------------------------------------------
CREATE OR REPLACE FUNCTION hb.touch_updated_at() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END
$$;

-- Status moves: queued -> claimed -> acked, with the timestamps set by the
-- database so a recipient cannot forge them. claimed -> queued is the requeue
-- path used only by hb.requeue_stale (see 003_queue.sql).
--
-- Requeue anti-spoofing: the hb.requeue flag alone proves nothing, because
-- any session, a bot included, can set a custom setting. The move is allowed
-- only when ALL of these hold:
--   1. hb.requeue = 'on' (hb.requeue_stale sets it transaction-locally);
--   2. the current role is hb_owner or a superuser;
--   3. neither the current role nor the session user is a bot or a
--      non-superuser member of hb_bot (so a bot that was wrongly granted
--      hb_owner and did SET ROLE hb_owner is still refused).
CREATE OR REPLACE FUNCTION hb.messages_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  caller_super boolean;
  bot_involved boolean;
BEGIN
  IF OLD.status = 'queued' AND NEW.status = 'claimed' THEN
    NEW.claimed_at := now();
    NEW.claimed_by := OLD.to_slug;
    NEW.acked_at := NULL;
  ELSIF OLD.status = 'claimed' AND NEW.status = 'acked' THEN
    NEW.claimed_at := OLD.claimed_at;
    NEW.claimed_by := OLD.claimed_by;
    NEW.acked_at := now();
  ELSIF OLD.status = 'claimed' AND NEW.status = 'queued' THEN
    SELECT r.rolsuper INTO caller_super FROM pg_roles r WHERE r.rolname = current_user;
    SELECT EXISTS (SELECT 1 FROM hb.bots b WHERE b.slug IN (current_user, session_user))
        OR EXISTS (SELECT 1 FROM pg_roles r
                   WHERE r.rolname IN (current_user, session_user)
                     AND NOT r.rolsuper
                     AND pg_has_role(r.oid, 'hb_bot', 'MEMBER'))
      INTO bot_involved;
    IF NOT (
          coalesce(current_setting('hb.requeue', true), '') = 'on'
      AND (current_user = 'hb_owner' OR coalesce(caller_super, false))
      AND NOT bot_involved
    ) THEN
      RAISE EXCEPTION 'illegal status transition % -> % (requeue is for hb.requeue_stale run by hb_owner)', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.claimed_at := NULL;
    NEW.claimed_by := NULL;
    NEW.acked_at := NULL;
  ELSE
    RAISE EXCEPTION 'illegal status transition % -> %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

-- Ledger insert: stamp creator_side and created_by from the calling bot,
-- overriding anything the client sent. Operators (superuser or owner) are not
-- bots and must supply creator_side themselves.
CREATE OR REPLACE FUNCTION hb.shared_records_stamp() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  caller_side text;
  caller_super boolean;
BEGIN
  SELECT b.side INTO caller_side FROM hb.bots b WHERE b.slug = current_user;
  IF caller_side IS NOT NULL THEN
    NEW.creator_side := caller_side;
    NEW.created_by := current_user;
  ELSE
    SELECT r.rolsuper INTO caller_super FROM pg_roles r WHERE r.rolname = current_user;
    IF NOT coalesce(caller_super, false) AND pg_has_role(current_user, 'hb_bot', 'MEMBER') THEN
      RAISE EXCEPTION 'role % is not a bot and cannot add shared records', current_user
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- Ledger update wall: a bot may change description only on rows its own side
-- created. settled may be changed by either side. Everything else is fixed for
-- bots (the column grants already say so; this is a second lock).
CREATE OR REPLACE FUNCTION hb.shared_records_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  caller_side text;
  caller_super boolean;
BEGIN
  SELECT b.side INTO caller_side FROM hb.bots b WHERE b.slug = current_user;
  SELECT r.rolsuper INTO caller_super FROM pg_roles r WHERE r.rolname = current_user;
  IF caller_side IS NOT NULL
     OR (NOT coalesce(caller_super, false) AND pg_has_role(current_user, 'hb_bot', 'MEMBER')) THEN
    IF NEW.description IS DISTINCT FROM OLD.description AND caller_side IS DISTINCT FROM OLD.creator_side THEN
      RAISE EXCEPTION 'only side % may change the description of shared record %', OLD.creator_side, OLD.id
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.amount IS DISTINCT FROM OLD.amount
       OR NEW.currency IS DISTINCT FROM OLD.currency
       OR NEW.paid_by_side IS DISTINCT FROM OLD.paid_by_side
       OR NEW.creator_side IS DISTINCT FROM OLD.creator_side
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
      RAISE EXCEPTION 'bots may change only description and settled on shared records'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE TRIGGER shared_records_stamp
  BEFORE INSERT ON hb.shared_records
  FOR EACH ROW EXECUTE FUNCTION hb.shared_records_stamp();

CREATE OR REPLACE TRIGGER shared_records_guard
  BEFORE UPDATE ON hb.shared_records
  FOR EACH ROW EXECUTE FUNCTION hb.shared_records_guard();

CREATE OR REPLACE TRIGGER shared_records_touch
  BEFORE UPDATE ON hb.shared_records
  FOR EACH ROW EXECUTE FUNCTION hb.touch_updated_at();

CREATE OR REPLACE TRIGGER messages_guard
  BEFORE UPDATE ON hb.messages
  FOR EACH ROW EXECUTE FUNCTION hb.messages_guard();

-- Ownership and function privileges -------------------------------------------
ALTER TABLE hb.bots OWNER TO hb_owner;
ALTER TABLE hb.allowed_links OWNER TO hb_owner;
ALTER TABLE hb.messages OWNER TO hb_owner;
ALTER TABLE hb.shared_records OWNER TO hb_owner;
ALTER FUNCTION hb.touch_updated_at() OWNER TO hb_owner;
ALTER FUNCTION hb.messages_guard() OWNER TO hb_owner;
ALTER FUNCTION hb.shared_records_stamp() OWNER TO hb_owner;
ALTER FUNCTION hb.shared_records_guard() OWNER TO hb_owner;
REVOKE ALL ON FUNCTION hb.touch_updated_at() FROM PUBLIC;
REVOKE ALL ON FUNCTION hb.messages_guard() FROM PUBLIC;
REVOKE ALL ON FUNCTION hb.shared_records_stamp() FROM PUBLIC;
REVOKE ALL ON FUNCTION hb.shared_records_guard() FROM PUBLIC;

COMMIT;
