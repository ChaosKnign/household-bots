-- 002_roles.sql: grants and row-level security.
--
-- Run after 001_schema.sql, as a superuser. Safe to run repeatedly: it resets
-- the table privileges it manages, then grants them again.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL client_min_messages = warning;

-- Reset ------------------------------------------------------------------
GRANT USAGE ON SCHEMA hb TO hb_bot;
REVOKE ALL ON ALL TABLES IN SCHEMA hb
  FROM PUBLIC, hb_bot, chief_a, chief_b, spec_a, spec_b;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA hb
  FROM PUBLIC, hb_bot, chief_a, chief_b, spec_a, spec_b;

-- Directory tables: read only ----------------------------------------------
GRANT SELECT ON hb.bots, hb.allowed_links TO hb_bot;

-- Messages -------------------------------------------------------------------
-- Senders choose only the four content columns; the database fills the rest.
-- Recipients may move status, claimed_* and acked_at, nothing else. No DELETE.
GRANT SELECT ON hb.messages TO hb_bot;
GRANT INSERT (from_slug, to_slug, subject, body) ON hb.messages TO hb_bot;
GRANT UPDATE (status, claimed_at, acked_at, claimed_by) ON hb.messages TO hb_bot;

ALTER TABLE hb.messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE hb.messages FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS messages_select ON hb.messages;
CREATE POLICY messages_select ON hb.messages
  FOR SELECT TO hb_bot
  USING (from_slug = current_user OR to_slug = current_user);

DROP POLICY IF EXISTS messages_insert ON hb.messages;
CREATE POLICY messages_insert ON hb.messages
  FOR INSERT TO hb_bot
  WITH CHECK (from_slug = current_user);

DROP POLICY IF EXISTS messages_update ON hb.messages;
CREATE POLICY messages_update ON hb.messages
  FOR UPDATE TO hb_bot
  USING (to_slug = current_user)
  WITH CHECK (to_slug = current_user);

-- hb_owner may see claimed rows and move them back to queued, for
-- hb.requeue_stale only; messages_guard still demands the requeue flag and an
-- hb_owner or superuser caller. A table owner can always turn RLS off on its
-- own table, so this is a narrow default, not a wall against the owner.
DROP POLICY IF EXISTS messages_owner_requeue_select ON hb.messages;
-- The updated row must also pass a SELECT policy, so while the flag is on
-- (inside hb.requeue_stale) the owner may also see the rows it just requeued.
CREATE POLICY messages_owner_requeue_select ON hb.messages
  FOR SELECT TO hb_owner
  USING (status = 'claimed'
         OR (status = 'queued' AND coalesce(current_setting('hb.requeue', true), '') = 'on'));

DROP POLICY IF EXISTS messages_owner_requeue ON hb.messages;
CREATE POLICY messages_owner_requeue ON hb.messages
  FOR UPDATE TO hb_owner
  USING (status = 'claimed')
  WITH CHECK (status = 'queued');

-- Shared records: specialists only, chiefs get nothing ------------------------
-- creator_side, created_by and the timestamps are never granted to bots.
-- Which side may edit a description is decided per row by the
-- shared_records_guard trigger (column grants cannot tell rows apart).
GRANT SELECT ON hb.shared_records TO spec_a, spec_b;
GRANT INSERT (amount, currency, description, paid_by_side, settled)
  ON hb.shared_records TO spec_a, spec_b;
GRANT UPDATE (description, settled) ON hb.shared_records TO spec_a, spec_b;

ALTER TABLE hb.shared_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE hb.shared_records FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS shared_records_select ON hb.shared_records;
CREATE POLICY shared_records_select ON hb.shared_records
  FOR SELECT TO spec_a, spec_b USING (true);

DROP POLICY IF EXISTS shared_records_insert ON hb.shared_records;
CREATE POLICY shared_records_insert ON hb.shared_records
  FOR INSERT TO spec_a, spec_b WITH CHECK (true);

DROP POLICY IF EXISTS shared_records_update ON hb.shared_records;
CREATE POLICY shared_records_update ON hb.shared_records
  FOR UPDATE TO spec_a, spec_b USING (true) WITH CHECK (true);

-- Self-check: abort (and roll back) if the result is not what we meant. ------
DO $$
DECLARE
  bad int;
BEGIN
  SELECT count(*) INTO bad
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'hb' AND c.relname IN ('messages', 'shared_records')
    AND NOT (c.relrowsecurity AND c.relforcerowsecurity);
  IF bad > 0 THEN
    RAISE EXCEPTION 'row-level security is not enabled and forced on every hb table';
  END IF;

  SELECT count(*) INTO bad FROM pg_roles
  WHERE rolname IN ('hb_owner', 'hb_bot', 'chief_a', 'chief_b', 'spec_a', 'spec_b')
    AND (rolsuper OR rolbypassrls);
  IF bad > 0 THEN
    RAISE EXCEPTION 'an hb role is a superuser or has BYPASSRLS';
  END IF;

  IF has_table_privilege('chief_a', 'hb.shared_records', 'SELECT')
     OR has_table_privilege('chief_b', 'hb.shared_records', 'SELECT') THEN
    RAISE EXCEPTION 'chiefs must have no access to hb.shared_records';
  END IF;

  IF has_column_privilege('spec_a', 'hb.shared_records', 'creator_side', 'INSERT')
     OR has_column_privilege('spec_a', 'hb.shared_records', 'creator_side', 'UPDATE')
     OR has_column_privilege('spec_b', 'hb.shared_records', 'creator_side', 'INSERT')
     OR has_column_privilege('spec_b', 'hb.shared_records', 'creator_side', 'UPDATE') THEN
    RAISE EXCEPTION 'bots must not be able to set creator_side';
  END IF;
END
$$;

COMMIT;
