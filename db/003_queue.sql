-- 003_queue.sql: send, claim and ack.
--
-- Plus hb.requeue_stale for the owner. All are SECURITY INVOKER: they run with the caller's own privileges,
-- so the grants and row-level security from 002_roles.sql do the enforcing.
-- There is no SECURITY DEFINER anywhere. Each function pins search_path and
-- schema-qualifies every object it touches.
--
-- Run after 002_roles.sql, as a superuser. Safe to run repeatedly.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL client_min_messages = warning;

-- Queue a message from the caller to p_to. Returns the new id.
-- A direction that is not in hb.allowed_links fails with a foreign key error.
CREATE OR REPLACE FUNCTION hb.send(p_to text, p_subject text, p_body jsonb DEFAULT '{}'::jsonb)
RETURNS bigint
LANGUAGE plpgsql SECURITY INVOKER VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  new_id bigint;
BEGIN
  INSERT INTO hb.messages (from_slug, to_slug, subject, body)
  VALUES (current_user, p_to, p_subject, coalesce(p_body, '{}'::jsonb))
  RETURNING id INTO new_id;
  RETURN new_id;
END
$$;

-- The parameter was renamed from n to p_n. CREATE OR REPLACE cannot rename a
-- parameter, so drop the old version first; only when it still has the old
-- name, so a re-run does not churn. Grants are re-applied further down.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc
    WHERE oid = to_regprocedure('hb.claim(integer)')::oid
      AND proargnames IS DISTINCT FROM ARRAY['p_n']::text[]
  ) THEN
    DROP FUNCTION hb.claim(integer);
  END IF;
END
$$;

-- Claim up to p_n queued messages addressed to the caller, oldest first.
-- FOR UPDATE SKIP LOCKED lets parallel workers take disjoint messages without
-- waiting on each other.
CREATE OR REPLACE FUNCTION hb.claim(p_n int DEFAULT 1)
RETURNS SETOF hb.messages
LANGUAGE plpgsql SECURITY INVOKER VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  IF p_n IS NULL OR p_n < 1 OR p_n > 1000 THEN
    RAISE EXCEPTION 'claim: p_n must be between 1 and 1000' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  RETURN QUERY
  WITH picked AS (
    SELECT m.id
    FROM hb.messages m
    WHERE m.to_slug = current_user AND m.status = 'queued'
    ORDER BY m.id
    LIMIT p_n
    FOR UPDATE SKIP LOCKED
  ), upd AS (
    UPDATE hb.messages u
    SET status = 'claimed', claimed_by = current_user, claimed_at = now()
    FROM picked
    WHERE u.id = picked.id
    RETURNING u.*
  )
  SELECT * FROM upd ORDER BY id;
END
$$;

-- Acknowledge a message the caller has claimed. Returns false when there is
-- nothing to ack: wrong id, not addressed to the caller, not claimed, or
-- already acked.
CREATE OR REPLACE FUNCTION hb.ack(p_id bigint)
RETURNS boolean
LANGUAGE plpgsql SECURITY INVOKER VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  UPDATE hb.messages
  SET status = 'acked', acked_at = now()
  WHERE id = p_id AND to_slug = current_user AND status = 'claimed';
  RETURN FOUND;
END
$$;

-- Move claims older than p_older_than back to queued (for a bot that crashed
-- after claiming). Returns the number of rows moved. Only hb_owner may execute
-- it: as a superuser, run  SET ROLE hb_owner;  first. SECURITY INVOKER: the
-- messages_guard trigger checks the caller (see 001_schema.sql), and the
-- hb.requeue flag is transaction-local and switched off again before return.
CREATE OR REPLACE FUNCTION hb.requeue_stale(p_older_than interval)
RETURNS integer
LANGUAGE plpgsql SECURITY INVOKER VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  moved integer;
BEGIN
  IF p_older_than IS NULL OR p_older_than <= interval '0' THEN
    RAISE EXCEPTION 'requeue_stale: p_older_than must be positive' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  PERFORM set_config('hb.requeue', 'on', true);
  UPDATE hb.messages
  SET status = 'queued', claimed_by = NULL, claimed_at = NULL
  WHERE status = 'claimed' AND claimed_at < now() - p_older_than;
  GET DIAGNOSTICS moved = ROW_COUNT;
  PERFORM set_config('hb.requeue', 'off', true);
  RETURN moved;
END
$$;

ALTER FUNCTION hb.send(text, text, jsonb) OWNER TO hb_owner;
ALTER FUNCTION hb.claim(int) OWNER TO hb_owner;
ALTER FUNCTION hb.ack(bigint) OWNER TO hb_owner;
ALTER FUNCTION hb.requeue_stale(interval) OWNER TO hb_owner;

REVOKE ALL ON FUNCTION hb.send(text, text, jsonb) FROM PUBLIC, hb_bot;
REVOKE ALL ON FUNCTION hb.claim(int) FROM PUBLIC, hb_bot;
REVOKE ALL ON FUNCTION hb.ack(bigint) FROM PUBLIC, hb_bot;
GRANT EXECUTE ON FUNCTION hb.send(text, text, jsonb) TO hb_bot;
GRANT EXECUTE ON FUNCTION hb.claim(int) TO hb_bot;
GRANT EXECUTE ON FUNCTION hb.ack(bigint) TO hb_bot;
REVOKE ALL ON FUNCTION hb.requeue_stale(interval) FROM PUBLIC, hb_bot;
GRANT EXECUTE ON FUNCTION hb.requeue_stale(interval) TO hb_owner;

DO $$
DECLARE
  bad int;
BEGIN
  SELECT count(*) INTO bad
  FROM pg_proc p
  WHERE p.pronamespace = 'hb'::regnamespace
    AND (p.prosecdef OR p.proconfig IS NULL OR NOT (p.proconfig::text LIKE '%search_path%'));
  IF bad > 0 THEN
    RAISE EXCEPTION 'every hb function must be SECURITY INVOKER with a pinned search_path';
  END IF;
END
$$;

COMMIT;
