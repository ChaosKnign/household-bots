#!/usr/bin/env bash
# Throwaway-database test for the hb schema. See db/README.md.
#
# Needs PGHOST / PGPORT / PGUSER in the environment (PGUSER must be a superuser).
# Creates a database with a random name, loads 001-003 twice, runs every check,
# then drops the database on exit.
#
# Roles are cluster-wide. NEVER run this against a server that holds real hb
# roles. The script refuses to start if any of hb_owner, hb_bot, chief_a,
# chief_b, spec_a or spec_b already exists, unless
# HB_TESTS_ALLOW_EXISTING_ROLES=1 is set. Even then it only drops the roles
# it created itself; roles that existed before are left (but 001 normalizes
# their attributes). Set HB_TESTS_KEEP_ROLES=1 to keep the roles it created.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DBDIR="$(cd "$HERE/.." && pwd)"
ADMIN_DB="${HB_ADMIN_DB:-postgres}"
KEEP_ROLES="${HB_TESTS_KEEP_ROLES:-0}"
ALLOW_EXISTING="${HB_TESTS_ALLOW_EXISTING_ROLES:-0}"
if [ -n "${HB_TEST_KEEP_ROLES:-}" ]; then
  echo "HB_TEST_KEEP_ROLES was renamed HB_TESTS_KEEP_ROLES; set that instead." >&2
  exit 2
fi
SUFFIX="$(date +%s)_${RANDOM}${RANDOM}"
DB="hb_test_${SUFFIX}"
FRESH="hb_test_fresh_${SUFFIX}"
MEMBER="hb_test_member_${SUFFIX}"
ALL_ROLES=(hb_owner hb_bot chief_a chief_b spec_a spec_b)
CREATED_ROLES=()
TMP="$(mktemp -d)"
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
N=0
F=0
OUT=""
RC=0

adm() { "${PSQL[@]}" -d "$ADMIN_DB" -At -c "$1"; }
sup() { "${PSQL[@]}" -d "$DB" -At -c "$1"; }

# Refuse to touch a server that already holds hb roles (checked before
# anything is created and before the cleanup trap is armed).
existing="$(adm "SELECT string_agg(rolname, ' ' ORDER BY rolname) FROM pg_roles WHERE rolname IN ('hb_owner','hb_bot','chief_a','chief_b','spec_a','spec_b')")"
if [ -n "$existing" ] && [ "$ALLOW_EXISTING" != "1" ]; then
  echo "REFUSING TO RUN: this server already has hb roles: $existing" >&2
  echo "The tests create and drop cluster-wide roles. Use a throwaway server, or set HB_TESTS_ALLOW_EXISTING_ROLES=1 if you are sure." >&2
  exit 3
fi

cleanup() {
  local rc=$?
  set +e
  local pid
  for pid in $(jobs -p); do kill "$pid" 2>/dev/null; done
  adm "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)" >/dev/null 2>&1
  adm "DROP ROLE IF EXISTS \"$FRESH\"" >/dev/null 2>&1
  adm "DROP ROLE IF EXISTS \"$MEMBER\"" >/dev/null 2>&1
  if [ "$KEEP_ROLES" != "1" ]; then
    local r
    for r in "${CREATED_ROLES[@]}"; do
      adm "DROP ROLE IF EXISTS \"$r\"" >/dev/null 2>&1 || echo "note: could not drop role $r" >&2
    done
  fi
  rm -rf "$TMP"
  exit "$rc"
}
trap cleanup EXIT

# --- check helpers ---------------------------------------------------------
pass() { N=$((N + 1)); printf 'PASS  %s\n' "$1"; }
fail() { N=$((N + 1)); F=$((F + 1)); printf 'FAIL  %s  [%s]\n' "$1" "${2:-}"; }

# as_role ROLE SQL: run SQL in a new session after SET ROLE; sets OUT and RC.
as_role() {
  RC=0
  OUT="$("${PSQL[@]}" -d "$DB" -At -f - 2>&1 <<<"SET ROLE $1; $2")" || RC=$?
}
last_line() { printf '%s' "${OUT##*$'\n'}"; }

# ok NAME ROLE SQL: statement must succeed.
ok() {
  as_role "$2" "$3"
  if [ "$RC" -eq 0 ]; then pass "$1"; else fail "$1" "$OUT"; fi
}
# err NAME ROLE SQL PATTERN: statement must fail and the message must match.
err() {
  as_role "$2" "$3"
  if [ "$RC" -ne 0 ] && grep -qiE "$4" <<<"$OUT"; then pass "$1"; else fail "$1" "rc=$RC $OUT"; fi
}
# val NAME ROLE SQL EXPECTED: statement succeeds and its last output line equals EXPECTED.
val() {
  as_role "$2" "$3"
  if [ "$RC" -eq 0 ] && [ "$(last_line)" = "$4" ]; then pass "$1"; else fail "$1" "rc=$RC want '$4' got '$OUT'"; fi
}
# match NAME ROLE SQL REGEX: statement succeeds and its last line matches REGEX.
match() {
  as_role "$2" "$3"
  if [ "$RC" -eq 0 ] && grep -qE "$4" <<<"$(last_line)"; then pass "$1"; else fail "$1" "rc=$RC got '$OUT'"; fi
}
# sval NAME SQL EXPECTED: superuser scalar equals EXPECTED.
sval() {
  local got
  got="$(sup "$2" 2>&1)" || true
  if [ "$got" = "$3" ]; then pass "$1"; else fail "$1" "want '$3' got '$got'"; fi
}

# --- connect and prepare ---------------------------------------------------
ver_num="$(adm "SHOW server_version_num")"
ver="$(adm "SHOW server_version")"
if [ "$ver_num" -lt 150000 ]; then
  echo "PostgreSQL 15 or later is required (server is $ver)" >&2
  exit 2
fi
echo "server: PostgreSQL $ver"

for r in "${ALL_ROLES[@]}"; do
  if [ -z "$(adm "SELECT 1 FROM pg_roles WHERE rolname = '$r'")" ]; then CREATED_ROLES+=("$r"); fi
done
echo "roles created by this run: ${CREATED_ROLES[*]:-none}"

adm "CREATE DATABASE \"$DB\""
echo "database: $DB"

FP_SQL="$(cat <<'SQL'
SELECT md5(string_agg(x, E'\n' ORDER BY x)) FROM (
  SELECT 'schema:' || coalesce(nspacl::text, '') || pg_get_userbyid(nspowner) AS x FROM pg_namespace WHERE nspname = 'hb'
  UNION ALL SELECT 'rel:' || c.relname || ':' || c.relkind::text || ':' || coalesce(c.relacl::text, '') || ':' || c.relrowsecurity || c.relforcerowsecurity || ':' || pg_get_userbyid(c.relowner)
    FROM pg_class c WHERE c.relnamespace = 'hb'::regnamespace
  UNION ALL SELECT 'att:' || c.relname || '.' || a.attname || ':' || a.attacl::text
    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    WHERE c.relnamespace = 'hb'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped AND a.attacl IS NOT NULL
  UNION ALL SELECT 'con:' || conrelid::regclass::text || ':' || conname || ':' || pg_get_constraintdef(oid)
    FROM pg_constraint WHERE connamespace = 'hb'::regnamespace
  UNION ALL SELECT 'pol:' || tablename || ':' || policyname || ':' || cmd || ':' || roles::text || ':' || coalesce(qual, '') || ':' || coalesce(with_check, '')
    FROM pg_policies WHERE schemaname = 'hb'
  UNION ALL SELECT 'fn:' || p.oid::regprocedure::text || ':' || coalesce(p.proacl::text, '') || ':' || coalesce(p.proconfig::text, '') || ':' || p.prosecdef || ':' || pg_get_userbyid(p.proowner) || ':' || md5(p.prosrc)
    FROM pg_proc p WHERE p.pronamespace = 'hb'::regnamespace
  UNION ALL SELECT 'trg:' || pg_get_triggerdef(t.oid)
    FROM pg_trigger t WHERE NOT t.tgisinternal AND t.tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'hb'::regnamespace)
  UNION ALL SELECT 'idx:' || indexdef FROM pg_indexes WHERE schemaname = 'hb'
  UNION ALL SELECT 'role:' || rolname || rolsuper || rolinherit || rolcreaterole || rolcreatedb || rolcanlogin || rolreplication || rolbypassrls
    FROM pg_roles WHERE rolname IN ('hb_owner', 'hb_bot', 'chief_a', 'chief_b', 'spec_a', 'spec_b')
  UNION ALL SELECT 'member:' || g.rolname || '>' || u.rolname
    FROM pg_auth_members m JOIN pg_roles g ON g.oid = m.roleid JOIN pg_roles u ON u.oid = m.member WHERE g.rolname = 'hb_bot'
  UNION ALL SELECT 'bot:' || slug || kind || side FROM hb.bots
  UNION ALL SELECT 'link:' || from_slug || '>' || to_slug FROM hb.allowed_links
) s
SQL
)"

# --- load twice ------------------------------------------------------------
load_all() {
  local pass="$1" f lrc
  for f in 001_schema.sql 002_roles.sql 003_queue.sql; do
    lrc=0
    "${PSQL[@]}" -d "$DB" -f "$DBDIR/$f" >"$TMP/load.out" 2>&1 || lrc=$?
    if [ "$lrc" -eq 0 ] && ! grep -qiE 'error|fatal' "$TMP/load.out"; then
      pass "load pass $pass: $f"
    else
      fail "load pass $pass: $f" "$(head -c 600 "$TMP/load.out")"
    fi
  done
}

load_all 1
FP1="$(sup "$FP_SQL")"
sup "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('chief_a', 'chief_b', 'sentinel')" >/dev/null
load_all 2
FP2="$(sup "$FP_SQL")"
if [ -n "$FP1" ] && [ "$FP1" = "$FP2" ]; then pass "idempotence: catalog fingerprint identical after second load"; else fail "idempotence: catalog fingerprint" "$FP1 vs $FP2"; fi
sval "claim: the parameter is named p_n" "SELECT proargnames::text FROM pg_proc WHERE oid = 'hb.claim(integer)'::regprocedure" "{p_n}"
sup "DROP FUNCTION hb.claim(integer); CREATE FUNCTION hb.claim(n int DEFAULT 1) RETURNS SETOF hb.messages LANGUAGE sql AS 'SELECT * FROM hb.messages WHERE false'" >/dev/null
lrc=0
"${PSQL[@]}" -d "$DB" -f "$DBDIR/003_queue.sql" >"$TMP/load.out" 2>&1 || lrc=$?
if [ "$lrc" -eq 0 ]; then pass "upgrade: 003 replaces an old claim(n) with claim(p_n)"; else fail "upgrade: 003 over old claim(n)" "$(head -c 600 "$TMP/load.out")"; fi
FP3="$(sup "$FP_SQL")"
if [ "$FP3" = "$FP2" ]; then pass "upgrade: fingerprint after the rename equals a clean load (grants restored)"; else fail "upgrade: fingerprint after rename" "$FP3 vs $FP2"; fi
sval "idempotence: existing data survives a reload" "SELECT count(*) FROM hb.messages WHERE subject = 'sentinel'" "1"
sup "DELETE FROM hb.messages WHERE subject = 'sentinel'" >/dev/null
sval "seed: 4 bots, no duplicates after two loads" "SELECT count(*) FROM hb.bots" "4"
sval "seed: 8 allowed links, no duplicates after two loads" "SELECT count(*) FROM hb.allowed_links" "8"
sval "seed: links are exactly the four allowed pairs, both ways" \
  "SELECT string_agg(from_slug || '>' || to_slug, ',' ORDER BY from_slug, to_slug) FROM hb.allowed_links" \
  "chief_a>chief_b,chief_a>spec_a,chief_b>chief_a,chief_b>spec_b,spec_a>chief_a,spec_a>spec_b,spec_b>chief_b,spec_b>spec_a"

# --- roles and structure -----------------------------------------------------
sval "roles: none of the six is superuser or BYPASSRLS" \
  "SELECT count(*) FROM pg_roles WHERE rolname IN ('hb_owner','hb_bot','chief_a','chief_b','spec_a','spec_b') AND (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb)" "0"
sval "roles: only the four bots can log in" \
  "SELECT string_agg(rolname, ',' ORDER BY rolname) FROM pg_roles WHERE rolname IN ('hb_owner','hb_bot','chief_a','chief_b','spec_a','spec_b') AND rolcanlogin" \
  "chief_a,chief_b,spec_a,spec_b"
sval "roles: no password is set on any hb role" \
  "SELECT count(*) FROM pg_authid WHERE rolname IN ('hb_owner','hb_bot','chief_a','chief_b','spec_a','spec_b') AND rolpassword IS NOT NULL" "0"
sval "roles: the four bots are members of hb_bot" \
  "SELECT count(*) FROM pg_auth_members m JOIN pg_roles g ON g.oid = m.roleid AND g.rolname = 'hb_bot' JOIN pg_roles u ON u.oid = m.member WHERE u.rolname IN ('chief_a','chief_b','spec_a','spec_b')" "4"
sval "ownership: schema, tables, sequences and functions all owned by hb_owner" \
  "SELECT (SELECT count(*) FROM pg_namespace WHERE nspname='hb' AND nspowner <> 'hb_owner'::regrole)
        + (SELECT count(*) FROM pg_class WHERE relnamespace='hb'::regnamespace AND relowner <> 'hb_owner'::regrole)
        + (SELECT count(*) FROM pg_proc WHERE pronamespace='hb'::regnamespace AND proowner <> 'hb_owner'::regrole)" "0"
sval "rls: enabled and forced on messages and shared_records" \
  "SELECT count(*) FROM pg_class WHERE relnamespace='hb'::regnamespace AND relname IN ('messages','shared_records') AND relrowsecurity AND relforcerowsecurity" "2"
sval "functions: none is SECURITY DEFINER" \
  "SELECT count(*) FROM pg_proc WHERE pronamespace='hb'::regnamespace AND prosecdef" "0"
sval "functions: every hb function has search_path set in proconfig" \
  "SELECT count(*) FROM pg_proc WHERE pronamespace='hb'::regnamespace AND (proconfig IS NULL OR NOT proconfig::text LIKE '%search_path=pg_catalog, pg_temp%')" "0"
sval "functions: send, claim, ack, touch_updated_at and messages_guard exist" \
  "SELECT string_agg(proname, ',' ORDER BY proname) FROM pg_proc WHERE pronamespace='hb'::regnamespace" \
  "ack,claim,messages_guard,requeue_stale,send,shared_records_guard,shared_records_stamp,touch_updated_at"
sval "privileges: PUBLIC has EXECUTE on no hb function" \
  "SELECT count(*) FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a WHERE p.pronamespace='hb'::regnamespace AND a.grantee = 0" "0"
sval "privileges: PUBLIC has nothing on schema hb or on any hb table" \
  "SELECT (SELECT count(*) FROM pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a WHERE n.nspname='hb' AND a.grantee=0)
        + (SELECT count(*) FROM pg_class c, aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a WHERE c.relnamespace='hb'::regnamespace AND c.relkind='r' AND a.grantee=0)" "0"
sval "privileges: PUBLIC cannot create in schema public" \
  "SELECT count(*) FROM pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a WHERE n.nspname='public' AND a.grantee=0 AND a.privilege_type='CREATE'" "0"
sval "index: partial claim index on (to_slug, status, id) where status = 'queued'" \
  "SELECT count(*) FROM pg_indexes WHERE schemaname='hb' AND indexname='messages_claim_idx' AND indexdef LIKE '%(to_slug, status, id)%' AND indexdef LIKE '%queued%'" "1"
sval "bot roles have no table-level write on hb.bots or hb.allowed_links" \
  "SELECT count(*) FROM unnest(ARRAY['chief_a','chief_b','spec_a','spec_b']) r, unnest(ARRAY['hb.bots','hb.allowed_links']) t, unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p WHERE has_table_privilege(r, t, p)" "0"

# Extra roles for negative tests (cluster-wide, dropped on exit).
adm "CREATE ROLE \"$FRESH\" NOLOGIN" >/dev/null
adm "CREATE ROLE \"$MEMBER\" NOLOGIN" >/dev/null
sup "GRANT USAGE ON SCHEMA hb TO \"$FRESH\"" >/dev/null
sup "GRANT hb_bot TO \"$MEMBER\"" >/dev/null

err "001 refuses to run as a non-superuser, with a clear message" "$MEMBER" $'\n'"\\i $DBDIR/001_schema.sql" "must be run as a superuser"
sval "requeue_stale: only hb_owner holds EXECUTE" \
  "SELECT string_agg(DISTINCT a.grantee::regrole::text, ',') FROM pg_proc p, aclexplode(p.proacl) a WHERE p.oid = 'hb.requeue_stale(interval)'::regprocedure AND a.privilege_type = 'EXECUTE'" "hb_owner"

err "execute: a role with no grants cannot call hb.send (EXECUTE revoked from PUBLIC)" "$FRESH" \
  "SELECT hb.send('chief_b', 'x', '{}')" "permission denied for function send"
err "execute: ...nor hb.claim" "$FRESH" "SELECT * FROM hb.claim(1)" "permission denied for function claim"
err "execute: ...nor hb.ack" "$FRESH" "SELECT hb.ack(1)" "permission denied for function ack"
err "execute: bots cannot call the trigger functions directly" chief_a "SELECT hb.touch_updated_at()" "permission denied for function"

# --- allowed and forbidden directions ----------------------------------------
ALLOWED=("chief_a chief_b" "chief_b chief_a" "chief_a spec_a" "spec_a chief_a" "chief_b spec_b" "spec_b chief_b" "spec_a spec_b" "spec_b spec_a")
FORBIDDEN=("chief_a spec_b" "spec_b chief_a" "chief_b spec_a" "spec_a chief_b")
ROLES=(chief_a chief_b spec_a spec_b)

for pair in "${ALLOWED[@]}"; do
  read -r f t <<<"$pair"
  match "send: $f -> $t via hb.send" "$f" "SELECT hb.send('$t', 'fn $f>$t', '{\"k\": 1}'::jsonb)" '^[0-9]+$'
  ok "insert: $f -> $t via direct INSERT" "$f" "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('$f', '$t', 'direct $f>$t')"
done
sval "allowed directions produced 16 messages, all queued with no timestamps" \
  "SELECT count(*) FROM hb.messages WHERE status='queued' AND claimed_at IS NULL AND acked_at IS NULL AND claimed_by IS NULL" "16"

for pair in "${FORBIDDEN[@]}"; do
  read -r f t <<<"$pair"
  err "forbidden: $f -> $t via hb.send" "$f" "SELECT hb.send('$t', 'nope', '{}')" "violates foreign key constraint"
  err "forbidden: $f -> $t via direct INSERT" "$f" "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('$f', '$t', 'nope')" "violates foreign key constraint"
done
for r in "${ROLES[@]}"; do
  err "self-send refused via hb.send: $r -> $r" "$r" "SELECT hb.send('$r', 'self', '{}')" "violates foreign key constraint"
  err "self-send refused via INSERT: $r -> $r" "$r" "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('$r', '$r', 'self')" "violates foreign key constraint"
done
err "unknown recipient refused" chief_a "SELECT hb.send('nobody', 'x', '{}')" "violates foreign key constraint"
err "an hb_bot member that is not a bot cannot send (no bots row)" "$MEMBER" "SELECT hb.send('chief_a', 'x', '{}')" "violates foreign key constraint"
err "SET ROLE hb_bot (the group) cannot send either" chief_a "SET ROLE hb_bot; SELECT hb.send('chief_b', 'x', '{}')" "violates foreign key constraint|permission denied"
err "spoofing from_slug fails: chief_a claims to be chief_b" chief_a \
  "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('chief_b', 'chief_a', 'spoof')" "row-level security"
err "spoofing from_slug fails: spec_a claims to be chief_a" spec_a \
  "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('chief_a', 'spec_a', 'spoof')" "row-level security"
err "spoofing from_slug fails: spec_b claims to be spec_a" spec_b \
  "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('spec_a', 'spec_b', 'spoof')" "row-level security"
err "spoofing from_slug fails: chief_b claims to be spec_b" chief_b \
  "INSERT INTO hb.messages (from_slug, to_slug, subject) VALUES ('spec_b', 'chief_b', 'spoof')" "row-level security"
sval "no spoofed or forbidden message was stored" "SELECT count(*) FROM hb.messages WHERE subject IN ('spoof','nope','self','x')" "0"

# --- visibility ----------------------------------------------------------------
for r in "${ROLES[@]}"; do
  val "visibility: $r sees exactly the 8 messages it sent or received" "$r" "SELECT count(*) FROM hb.messages" "8"
  val "visibility: $r sees no message it neither sent nor received" "$r" "SELECT count(*) FROM hb.messages WHERE from_slug <> '$r' AND to_slug <> '$r'" "0"
done
val "visibility: a non-bot group member sees nothing" "$MEMBER" "SELECT count(*) FROM hb.messages" "0"
val "visibility: hb_owner sees nothing while no message is claimed" hb_owner "SELECT count(*) FROM hb.messages" "0"
sval "visibility: the superuser still sees all 16" "SELECT count(*) FROM hb.messages" "16"
for r in "${ROLES[@]}"; do
  val "directory: $r can read the 4 bots and 8 links" "$r" "SELECT (SELECT count(*) FROM hb.bots) || '/' || (SELECT count(*) FROM hb.allowed_links)" "4/8"
  err "directory: $r cannot write hb.bots" "$r" "INSERT INTO hb.bots VALUES ('evil_bot','chief','a')" "permission denied"
  err "directory: $r cannot write hb.allowed_links" "$r" "INSERT INTO hb.allowed_links VALUES ('chief_a','spec_b')" "permission denied"
  err "directory: $r cannot update hb.allowed_links" "$r" "UPDATE hb.allowed_links SET to_slug = to_slug" "permission denied"
done

# --- input validation --------------------------------------------------------
err "validation: empty subject refused" chief_a "SELECT hb.send('chief_b', '', '{}')" "messages_subject_len"
err "validation: 201-character subject refused" chief_a "SELECT hb.send('chief_b', repeat('s', 201), '{}')" "messages_subject_len"
ok  "validation: 200-character subject accepted" chief_a "SELECT hb.send('chief_b', repeat('s', 200), '{}')"
err "validation: NULL subject refused" chief_a "SELECT hb.send('chief_b', NULL, '{}')" "null value"
err "validation: JSON array body refused" chief_a "SELECT hb.send('chief_b', 'arr', '[1]'::jsonb)" "messages_body_object"
err "validation: body over 256 KiB refused" chief_a "SELECT hb.send('chief_b', 'big', jsonb_build_object('k', repeat('x', 300000)))" "messages_body_size"
ok  "validation: NULL body is stored as {}" chief_a "SELECT hb.send('spec_a', 'nullbody', NULL)"
sval "validation: the NULL-body message holds an empty object" "SELECT body::text FROM hb.messages WHERE subject = 'nullbody'" "{}"
ok  "validation: hb.send works with the body argument omitted" chief_a "SELECT hb.send('spec_a', 'nobody-arg')"

# --- column grants: no tampering ---------------------------------------------
err "insert: a sender cannot set status" chief_a "INSERT INTO hb.messages (from_slug, to_slug, subject, status) VALUES ('chief_a','chief_b','s','acked')" "permission denied"
err "insert: a sender cannot set claimed_by" chief_a "INSERT INTO hb.messages (from_slug, to_slug, subject, claimed_by) VALUES ('chief_a','chief_b','s','chief_b')" "permission denied"
err "insert: a sender cannot set id" chief_a "INSERT INTO hb.messages (id, from_slug, to_slug, subject) VALUES (999999,'chief_a','chief_b','s')" "permission denied|non-DEFAULT value"
err "insert: a sender cannot set created_at" chief_a "INSERT INTO hb.messages (from_slug, to_slug, subject, created_at) VALUES ('chief_a','chief_b','s','2000-01-01')" "permission denied"

SENDER_MSG="$(sup "SELECT id FROM hb.messages WHERE subject = 'fn chief_a>chief_b'")"
for col in "subject = 'edited'" "body = '{\"edited\": true}'" "from_slug = 'chief_b'" "to_slug = 'spec_a'"; do
  err "sender cannot UPDATE content: $col" chief_a "UPDATE hb.messages SET $col WHERE id = $SENDER_MSG" "permission denied"
done
val "sender cannot change status of what it sent (RLS hides the row from UPDATE)" chief_a \
  "WITH u AS (UPDATE hb.messages SET status = 'claimed' WHERE id = $SENDER_MSG RETURNING 1) SELECT count(*) FROM u" "0"
for col in "subject = 'edited'" "body = '{\"edited\": true}'" "from_slug = 'chief_a'" "to_slug = 'spec_b'" "created_at = now()"; do
  err "recipient cannot UPDATE content: $col" chief_b "UPDATE hb.messages SET $col WHERE id = $SENDER_MSG" "permission denied"
done
sval "no tampered content reached the table" "SELECT count(*) FROM hb.messages WHERE subject = 'edited' OR body ? 'edited'" "0"

# --- deletes -----------------------------------------------------------------
for r in "${ROLES[@]}"; do
  err "delete: $r cannot DELETE from hb.messages" "$r" "DELETE FROM hb.messages" "permission denied"
  err "delete: $r cannot TRUNCATE hb.messages" "$r" "TRUNCATE hb.messages" "permission denied"
done
err "delete: a group member cannot DELETE either" "$MEMBER" "DELETE FROM hb.messages" "permission denied"

# --- shared records ------------------------------------------------------------
# spec_a records an expense side b paid and vice versa: paid_by_side is
# independent of creator_side.
match "shared_records: spec_a can insert (paid by side b)" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (12.50, 'USD', 'ledger from spec_a', 'b') RETURNING id" '^[0-9]+$'
match "shared_records: spec_b can insert (paid by side a)" spec_b "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (7.25, 'EUR', 'ledger from spec_b', 'a') RETURNING id" '^[0-9]+$'
sval "shared_records: creator_side stamped from the caller, paid_by_side kept as given" \
  "SELECT string_agg(created_by || '=' || creator_side || '/' || paid_by_side, ',' ORDER BY created_by) FROM hb.shared_records" "spec_a=a/b,spec_b=b/a"
err "shared_records: a bot cannot pass creator_side on insert" spec_a \
  "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side, creator_side) VALUES (1,'USD','x','a','b')" "permission denied"
as_role NONE "BEGIN; GRANT INSERT (creator_side) ON hb.shared_records TO spec_a; SET LOCAL ROLE spec_a; INSERT INTO hb.shared_records (amount, currency, description, paid_by_side, creator_side) VALUES (1,'USD','override probe','b','b') RETURNING creator_side; ROLLBACK;"
if [ "$RC" -eq 0 ] && [ "$(last_line)" = "a" ]; then
  pass "shared_records: trigger turns a client creator_side 'b' into 'a' for spec_a (column granted for the probe, rolled back)"
else
  fail "shared_records: creator_side override probe" "rc=$RC $OUT"
fi
for r in spec_a spec_b; do
  val "shared_records: $r reads both specialists' rows" "$r" "SELECT count(*) FROM hb.shared_records" "2"
done
sval "shared_records: created_by and updated_at defaults are filled" \
  "SELECT count(*) FROM hb.shared_records WHERE created_by IN ('spec_a','spec_b') AND settled = false AND updated_at IS NOT NULL" "2"
val "shared_records: spec_b CAN set settled on spec_a's row" spec_b \
  "WITH u AS (UPDATE hb.shared_records SET settled = true WHERE created_by = 'spec_a' RETURNING 1) SELECT count(*) FROM u" "1"
sval "shared_records: updated_at trigger moved it past created_at" \
  "SELECT count(*) FROM hb.shared_records WHERE created_by = 'spec_a' AND updated_at > created_at AND settled" "1"
err "shared_records: spec_b cannot change the description of spec_a's row" spec_b \
  "UPDATE hb.shared_records SET description = 'edited by spec_b' WHERE created_by = 'spec_a'" "only side a may change the description"
err "shared_records: spec_a cannot change the description of spec_b's row" spec_a \
  "UPDATE hb.shared_records SET description = 'edited by spec_a' WHERE created_by = 'spec_b'" "only side b may change the description"
val "shared_records: spec_a can change the description of its own row" spec_a \
  "WITH u AS (UPDATE hb.shared_records SET description = 'edited by spec_a' WHERE created_by = 'spec_a' RETURNING 1) SELECT count(*) FROM u" "1"
val "shared_records: spec_a can settle spec_b's row while leaving its description as is" spec_a \
  "WITH u AS (UPDATE hb.shared_records SET settled = true, description = description WHERE created_by = 'spec_b' RETURNING 1) SELECT count(*) FROM u" "1"
sval "shared_records: each description is as its own side left it, both settled" \
  "SELECT string_agg(created_by || '=' || description || '/' || settled::text, ',' ORDER BY created_by) FROM hb.shared_records" "spec_a=edited by spec_a/true,spec_b=ledger from spec_b/true"
for col in "creator_side = 'b'" "amount = 1" "currency = 'EUR'" "paid_by_side = 'b'" "created_by = 'spec_b'" "created_at = now()" "updated_at = now()"; do
  err "shared_records: specialists cannot UPDATE $col" spec_a "UPDATE hb.shared_records SET $col" "permission denied"
done
err "shared_records: specialists cannot set created_by on insert" spec_a \
  "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side, created_by) VALUES (1,'USD','x','a','spec_b')" "permission denied"
err "shared_records: amount must be positive (zero)" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (0,'USD','x','a')" "shared_records_amount_pos"
err "shared_records: amount must be positive (negative)" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (-5,'USD','x','a')" "shared_records_amount_pos"
err "shared_records: currency must be uppercase" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (1,'usd','x','a')" "shared_records_currency_fmt"
err "shared_records: currency must be three letters" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (1,'US','x','a')" "shared_records_currency_fmt"
err "shared_records: paid_by_side must be a or b" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (1,'USD','x','c')" "shared_records_side_check"
err "shared_records: description must not be empty" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (1,'USD','','a')" "shared_records_description_len"
err "shared_records: amount beyond numeric(12,2) range refused" spec_a "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (99999999999,'USD','x','a')" "out of range|numeric field overflow"
for r in spec_a spec_b; do
  err "shared_records: $r cannot DELETE" "$r" "DELETE FROM hb.shared_records" "permission denied"
  err "shared_records: $r cannot TRUNCATE" "$r" "TRUNCATE hb.shared_records" "permission denied"
done
for r in chief_a chief_b; do
  err "shared_records: $r cannot SELECT" "$r" "SELECT * FROM hb.shared_records" "permission denied for table shared_records"
  err "shared_records: $r cannot SELECT count(*)" "$r" "SELECT count(*) FROM hb.shared_records" "permission denied for table shared_records"
  err "shared_records: $r cannot INSERT" "$r" "INSERT INTO hb.shared_records (amount, currency, description, paid_by_side) VALUES (1,'USD','x','a')" "permission denied for table shared_records"
  err "shared_records: $r cannot UPDATE" "$r" "UPDATE hb.shared_records SET settled = true" "permission denied for table shared_records"
  err "shared_records: $r cannot DELETE" "$r" "DELETE FROM hb.shared_records" "permission denied for table shared_records"
done
err "shared_records: a group member with no table grant is refused" "$MEMBER" "SELECT 1 FROM hb.shared_records" "permission denied for table shared_records"
val "shared_records: hb_owner (FORCE RLS, no policy) sees no rows" hb_owner "SELECT count(*) FROM hb.shared_records" "0"
sval "shared_records: still exactly 2 rows after all the refused writes" "SELECT count(*) FROM hb.shared_records" "2"

# --- claim and ack -------------------------------------------------------------
Q_SPEC_A="$(sup "SELECT count(*) FROM hb.messages WHERE to_slug='spec_a' AND status='queued'")"
Q_SPEC_B="$(sup "SELECT count(*) FROM hb.messages WHERE to_slug='spec_b' AND status='queued'")"
val "claim: a role claims only its own mail (spec_b claim(1000), rolled back)" spec_b \
  "BEGIN; SELECT count(*) || '/' || bool_and(to_slug = 'spec_b')::text FROM hb.claim(1000); ROLLBACK;" "${Q_SPEC_B}/true"
sval "claim: spec_a's queue was untouched by spec_b's claim" "SELECT count(*) FROM hb.messages WHERE to_slug='spec_a' AND status='queued'" "$Q_SPEC_A"
val "claim: an hb_bot member that is not a bot gets nothing" "$MEMBER" "SELECT count(*) FROM hb.claim(10)" "0"
err "claim: p_n = 0 refused" chief_b "SELECT * FROM hb.claim(0)" "between 1 and 1000"
err "claim: NULL refused" chief_b "SELECT * FROM hb.claim(NULL)" "between 1 and 1000"
err "claim: p_n = 1001 refused" chief_b "SELECT * FROM hb.claim(1001)" "between 1 and 1000"

Q_CHIEF_B="$(sup "SELECT count(*) FROM hb.messages WHERE to_slug='chief_b' AND status='queued'")"
val "claim: chief_b claim(2) returns 2 rows, claimed by chief_b with claimed_at set" chief_b \
  "SELECT count(*) || '/' || bool_and(status = 'claimed' AND claimed_by = 'chief_b' AND claimed_at IS NOT NULL AND acked_at IS NULL)::text FROM hb.claim(2)" "2/true"
C_IDS="$(sup "SELECT id FROM hb.messages WHERE to_slug='chief_b' AND status='claimed' ORDER BY id")"
C1="$(head -n1 <<<"$C_IDS")"
C2="$(tail -n1 <<<"$C_IDS")"
QUEUED_ID="$(sup "SELECT min(id) FROM hb.messages WHERE to_slug='chief_b' AND status='queued'")"
val "ack: a non-recipient (the sender) cannot ack" chief_a "SELECT hb.ack($C1)" "f"
val "ack: an unrelated bot cannot ack" spec_b "SELECT hb.ack($C1)" "f"
val "ack: cannot ack a message that is still queued" chief_b "SELECT hb.ack($QUEUED_ID)" "f"
val "ack: cannot ack an id that does not exist" chief_b "SELECT hb.ack(999999999)" "f"
val "ack: happy path, recipient acks its claimed message" chief_b "SELECT hb.ack($C1)" "t"
val "ack: a second ack returns false" chief_b "SELECT hb.ack($C1)" "f"
sval "ack: the row is acked with acked_at set" "SELECT status || '/' || (acked_at IS NOT NULL)::text || '/' || (acked_at >= claimed_at)::text FROM hb.messages WHERE id = $C1" "acked/true/true"
sval "ack: the other claimed row is still claimed" "SELECT status FROM hb.messages WHERE id = $C2" "claimed"
val "claim: claimed messages are not handed out again (remaining count)" chief_b "SELECT count(*) FROM hb.claim(100)" "$((Q_CHIEF_B - 2))"
val "claim: an empty queue returns no rows (named argument p_n)" chief_b "SELECT count(*) FROM hb.claim(p_n => 5)" "0"
val "ack: chief_b can ack the second claimed row" chief_b "SELECT hb.ack($C2)" "t"

# Direct UPDATE path (no functions) on spec_b's mail.
M="$(sup "SELECT min(id) FROM hb.messages WHERE to_slug='spec_b' AND status='queued'")"
M_FROM="$(sup "SELECT from_slug FROM hb.messages WHERE id = $M")"
val "update: the sender cannot move status on a message it sent" "$M_FROM" \
  "WITH u AS (UPDATE hb.messages SET status='claimed' WHERE id = $M RETURNING 1) SELECT count(*) FROM u" "0"
err "update: recipient cannot jump queued -> acked" spec_b "UPDATE hb.messages SET status='acked', claimed_at=now(), acked_at=now(), claimed_by='spec_b' WHERE id = $M" "illegal status transition"
err "update: recipient cannot set an unknown status" spec_b "UPDATE hb.messages SET status='done' WHERE id = $M" "messages_status_check|illegal status transition"
ok  "update: recipient can claim directly (queued -> claimed)" spec_b "UPDATE hb.messages SET status='claimed', claimed_at='2000-01-01', claimed_by='spec_b' WHERE id = $M"
sval "update: the database overrode the forged claimed_at" "SELECT (claimed_at > now() - interval '5 minutes')::text FROM hb.messages WHERE id = $M" "true"
err "update: recipient cannot move claimed -> queued" spec_b "UPDATE hb.messages SET status='queued', claimed_at=NULL, claimed_by=NULL WHERE id = $M" "illegal status transition"
ok  "update: recipient can ack directly (claimed -> acked)" spec_b "UPDATE hb.messages SET status='acked', acked_at='2000-01-01' WHERE id = $M"
sval "update: the database overrode the forged acked_at" "SELECT (acked_at > now() - interval '5 minutes')::text FROM hb.messages WHERE id = $M" "true"
err "update: an acked message cannot be changed again" spec_b "UPDATE hb.messages SET status='claimed' WHERE id = $M" "illegal status transition"

# --- requeue_stale ---------------------------------------------------------------
ok "requeue setup: chief_a queues stale 1" chief_a "SELECT hb.send('chief_b', 'stale 1', '{}')"
ok "requeue setup: chief_a queues stale 2" chief_a "SELECT hb.send('chief_b', 'stale 2', '{}')"
val "requeue setup: chief_b claims both" chief_b "SELECT count(*) FROM hb.claim(100)" "2"
sup "BEGIN; ALTER TABLE hb.messages DISABLE TRIGGER messages_guard; UPDATE hb.messages SET claimed_at = now() - interval '2 hours' WHERE subject = 'stale 1'; ALTER TABLE hb.messages ENABLE TRIGGER messages_guard; COMMIT;" >/dev/null
S1="$(sup "SELECT id FROM hb.messages WHERE subject = 'stale 1'")"
S2="$(sup "SELECT id FROM hb.messages WHERE subject = 'stale 2'")"
val "requeue: hb_owner sees only claimed rows (for requeue), never queued or acked" hb_owner \
  "SELECT count(*) FROM hb.messages WHERE status <> 'claimed'" "0"
err "requeue: recipient with set_config('hb.requeue','on') cannot move claimed -> queued" chief_b \
  "SELECT set_config('hb.requeue', 'on', false); UPDATE hb.messages SET status = 'queued', claimed_at = NULL, claimed_by = NULL WHERE id = $S1" "illegal status transition"
err "requeue: same with SET LOCAL hb.requeue inside a transaction" chief_b \
  "BEGIN; SET LOCAL hb.requeue = 'on'; UPDATE hb.messages SET status = 'queued' WHERE id = $S1; COMMIT;" "illegal status transition"
val "requeue: SET ROLE hb_bot with the flag set reaches no row" chief_b \
  "SET hb.requeue = 'on'; SET ROLE hb_bot; WITH u AS (UPDATE hb.messages SET status = 'queued' WHERE id = $S1 RETURNING 1) SELECT count(*) FROM u" "0"
for r in "${ROLES[@]}"; do
  err "requeue: $r gets permission denied on hb.requeue_stale" "$r" "SELECT hb.requeue_stale('1 hour')" "permission denied for function requeue_stale"
done
err "requeue: a bot wrongly granted hb_owner is still refused (session user is a bot)" NONE \
  "BEGIN; GRANT hb_owner TO chief_b; SET SESSION AUTHORIZATION chief_b; SET ROLE hb_owner; SELECT hb.requeue_stale('1 hour'); ROLLBACK;" "illegal status transition"
err "requeue: hb_owner without the flag cannot UPDATE claimed -> queued directly" hb_owner \
  "UPDATE hb.messages SET status = 'queued' WHERE id = $S1" "illegal status transition"
err "requeue: a superuser without the flag cannot either" NONE \
  "UPDATE hb.messages SET status = 'queued' WHERE id = $S1" "illegal status transition"
err "requeue: p_older_than must be positive (zero)" hb_owner "SELECT hb.requeue_stale('0')" "must be positive"
err "requeue: p_older_than must be positive (negative)" hb_owner "SELECT hb.requeue_stale('-1 hour')" "must be positive"
err "requeue: p_older_than must not be NULL" hb_owner "SELECT hb.requeue_stale(NULL)" "must be positive"
sval "requeue: the refused attempts moved nothing" "SELECT count(*) FROM hb.messages WHERE id IN ($S1, $S2) AND status = 'claimed'" "2"
CLAIMED_BEFORE="$(sup "SELECT count(*) FROM hb.messages WHERE status = 'claimed'")"
ACKED_BEFORE="$(sup "SELECT count(*) FROM hb.messages WHERE status = 'acked'")"
val "requeue: hb_owner's requeue_stale('1 hour') moves exactly the stale claim" hb_owner "SELECT hb.requeue_stale('1 hour')" "1"
sval "requeue: the stale message is queued with claimed_by, claimed_at and acked_at cleared" \
  "SELECT status || '/' || (claimed_by IS NULL)::text || '/' || (claimed_at IS NULL)::text || '/' || (acked_at IS NULL)::text FROM hb.messages WHERE id = $S1" "queued/true/true/true"
sval "requeue: the fresh claim under the cutoff stays claimed" "SELECT status || '/' || claimed_by FROM hb.messages WHERE id = $S2" "claimed/chief_b"
sval "requeue: claimed count fell by exactly one" "SELECT count(*) FROM hb.messages WHERE status = 'claimed'" "$((CLAIMED_BEFORE - 1))"
sval "requeue: acked messages untouched" "SELECT count(*) FROM hb.messages WHERE status = 'acked'" "$ACKED_BEFORE"
val "requeue: the flag is off again once the call returns" hb_owner \
  "BEGIN; SELECT hb.requeue_stale('1 hour'); SELECT coalesce(current_setting('hb.requeue', true), ''); COMMIT;" "off"
val "requeue: the recipient can claim the requeued message again" chief_b "SELECT id FROM hb.claim(1)" "$S1"

# --- concurrency: SKIP LOCKED ---------------------------------------------------
for i in 1 2 3 4 5 6; do
  ok "concurrency setup: chief_a queues conc $i for spec_a" chief_a "SELECT hb.send('spec_a', 'conc $i', '{}')"
done
Q_A="$(sup "SELECT count(*) FROM hb.messages WHERE to_slug='spec_a' AND status='queued'")"
"${PSQL[@]}" -d "$DB" -At -f - >"$TMP/s1.out" 2>&1 <<'SQL' &
SET ROLE spec_a;
BEGIN;
SELECT id FROM hb.messages WHERE to_slug = current_user AND status = 'queued' ORDER BY id LIMIT 1 FOR UPDATE;
SELECT pg_sleep(4);
COMMIT;
SQL
S1=$!
holding=0
for _ in $(seq 1 60); do
  holding="$(sup "SELECT count(*) FROM pg_stat_activity WHERE datname = '$DB' AND wait_event = 'PgSleep'")"
  if [ "$holding" -ge 1 ]; then break; fi
  sleep 0.2
done
if [ "$holding" -ge 1 ]; then pass "concurrency: session 1 holds a row lock on spec_a's oldest queued message"; else fail "concurrency: session 1 lock" "no PgSleep wait seen"; fi
LOCKED="$(head -n1 "$TMP/s1.out")"
as_role spec_a "SET lock_timeout = '1s'; SELECT id FROM hb.claim(1)"
if [ "$RC" -eq 0 ] && [ -n "$(last_line)" ] && [ "$(last_line)" != "$LOCKED" ]; then
  pass "concurrency: session 2 claim(1) skips the locked row and does not block"
else
  fail "concurrency: session 2 claim(1)" "locked=$LOCKED rc=$RC out=$OUT"
fi
val "concurrency: session 2 claim(100) takes the rest and never the locked row" spec_a \
  "SET lock_timeout = '1s'; SELECT count(*) || '/' || coalesce(bool_or(id = $LOCKED), false)::text FROM hb.claim(100)" "$((Q_A - 2))/false"
wait "$S1" || true
val "concurrency: after session 1 commits, the locked row is claimable" spec_a "SELECT id FROM hb.claim(1)" "$LOCKED"

# Four parallel workers draining one queue: every message exactly once.
for i in $(seq 1 24); do
  "${PSQL[@]}" -d "$DB" -At -c "SET ROLE chief_b" -c "SELECT hb.send('chief_a', 'race $i', '{}')" >/dev/null
done
Q_RACE="$(sup "SELECT count(*) FROM hb.messages WHERE to_slug='chief_a' AND status='queued'")"
pids=()
for i in 1 2 3 4; do
  "${PSQL[@]}" -d "$DB" -At -c "SET ROLE chief_a" -c "SELECT id FROM hb.claim(10)" >"$TMP/race$i.out" 2>&1 &
  pids+=("$!")
done
race_err=0
for p in "${pids[@]}"; do wait "$p" || race_err=1; done
race_total="$(cat "$TMP"/race*.out | grep -c . || true)"
race_dups="$(cat "$TMP"/race*.out | sort | uniq -d | grep -c . || true)"
if [ "$race_err" -eq 0 ] && [ "$race_total" -eq "$Q_RACE" ] && [ "$race_dups" -eq 0 ]; then
  pass "concurrency: 4 parallel claim(10) workers took all $Q_RACE messages, none twice"
else
  fail "concurrency: parallel claim" "err=$race_err total=$race_total want=$Q_RACE dups=$race_dups"
fi
sval "concurrency: nothing is left queued for chief_a" "SELECT count(*) FROM hb.messages WHERE to_slug='chief_a' AND status='queued'" "0"

# --- summary -----------------------------------------------------------------
echo
if [ "$F" -eq 0 ]; then
  echo "RESULT: PASS ($N checks)"
  exit 0
else
  echo "RESULT: FAIL ($F of $N)"
  exit 1
fi
