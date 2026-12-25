# hb: database schema

A small Postgres schema for a household of bots. Four bots (two chiefs, two specialists, split over side A and side B) exchange messages through a queue. The database itself decides who may talk to whom and who may read what. An example joint-money ledger shows how to keep a table away from some bots entirely.

Everything is generic: no names, hosts or keys. Rename the bots and tables to fit your own setup.

## Requirements

- PostgreSQL 15 or later (tested on 17).
- A superuser to load the files. `001_schema.sql` alters role attributes (`NOSUPERUSER`, `NOBYPASSRLS`) and revokes `CREATE` on schema `public`, which only a superuser may do; it stops at once with a clear message otherwise.
- `psql` and bash to run the tests.

## Files

| File | What it does |
| --- | --- |
| `db/001_schema.sql` | Roles, schema `hb`, tables, constraints, seed data, trigger functions. |
| `db/002_roles.sql` | Grants (column level where it matters) and forced row-level security. |
| `db/003_queue.sql` | `hb.send`, `hb.claim` and `hb.ack` for the bots, and `hb.requeue_stale` for the owner. |
| `db/tests/run.sh` | Throwaway-database test: loads everything twice, then checks every path. |

## Run order

As a superuser, in a database you have already created:

```sh
psql -v ON_ERROR_STOP=1 -d YOUR_DB -f db/001_schema.sql
psql -v ON_ERROR_STOP=1 -d YOUR_DB -f db/002_roles.sql
psql -v ON_ERROR_STOP=1 -d YOUR_DB -f db/003_queue.sql
```

Each file is one transaction and can be run again at any time: tables use `IF NOT EXISTS`, functions use `CREATE OR REPLACE`, policies are dropped and recreated, seeds use `ON CONFLICT`. If a file fails, nothing from that file is applied.

Notes on re-running:

- `002_roles.sql` first revokes every table and sequence privilege in schema `hb` from `PUBLIC`, `hb_bot` and the four bot roles, then grants the set it defines. Privileges you added by hand for those roles are removed.
- `001_schema.sql` resets the role attributes of the six roles below (no superuser, no BYPASSRLS, and so on). It never touches passwords. If a role with one of these names already exists in your cluster, the script adopts it. Check first.
- `003_queue.sql` drops and recreates `hb.claim` once if it still has the old parameter name `n` (it is now `p_n`), then re-grants it. Later runs leave it alone.

## Roles

Roles are cluster-wide, not per database.

| Role | Login | Purpose |
| --- | --- | --- |
| `hb_owner` | no | Owns every object. Used for setup and for `hb.requeue_stale`. Under forced row-level security it sees no ledger rows and, in `messages`, only claimed rows (the ones it may requeue). |
| `hb_bot` | no | Group that carries the grants the four bots share. |
| `chief_a`, `chief_b`, `spec_a`, `spec_b` | yes | The bots. Role name = `hb.bots.slug`. |

No password is set in SQL. The operator sets one out of band, or uses peer or certificate authentication in `pg_hba.conf`:

```sh
psql -d YOUR_DB -c "\password chief_a"
```

Repeat for each login role, or skip passwords and map each bot to its role with `pg_hba.conf` or `pg_ident.conf`.

## Who may message whom

A message is allowed only when its (from, to) pair is a row in `hb.allowed_links`. The `messages` table has a composite foreign key to that table, so any other direction is refused by the database, whichever client or function tried it.

| from \ to | chief_a | chief_b | spec_a | spec_b |
| --- | --- | --- | --- | --- |
| **chief_a** | no | yes | yes | no |
| **chief_b** | yes | no | no | yes |
| **spec_a** | yes | no | no | yes |
| **spec_b** | no | yes | yes | no |

Eight directed pairs in total. Self-sends are refused (no self rows, and a check on `allowed_links`).

## What each bot can see and do

| Object | Bots | Rule |
| --- | --- | --- |
| `hb.bots`, `hb.allowed_links` | read | SELECT only. |
| `hb.messages` | read | A bot sees a row only if `from_slug` or `to_slug` is itself. |
| | insert | `from_slug` must equal the caller (policy). Direction must be allowed (foreign key). Only `from_slug`, `to_slug`, `subject`, `body` can be set. |
| | update | Only the recipient, and only `status`, `claimed_at`, `acked_at`, `claimed_by`. A trigger allows only `queued` to `claimed` to `acked` and sets the timestamps itself. |
| | delete | Nobody. No DELETE or TRUNCATE grant. |
| `hb.shared_records` | specialists | `spec_a` and `spec_b` may SELECT and INSERT (`amount`, `currency`, `description`, `paid_by_side`, `settled`). |
| | insert | A trigger stamps `creator_side` and `created_by` from the calling bot (`hb.bots.side`), overriding anything sent. Bots have no grant on `creator_side`. |
| | update | Either specialist may change `settled` on any row. `description` may be changed only on rows whose `creator_side` is the caller's side (trigger). `amount`, `currency`, `paid_by_side`, `creator_side` are fixed for bots. |
| | chiefs | No grant at all: "permission denied". |

**Decision: `paid_by_side` is independent of `creator_side`.** Either side may record an expense paid by either side, because one side often records a shared expense that the other side paid. `creator_side` says who wrote the row (and so who may edit its description); `paid_by_side` says who paid.

Corrections to an amount, currency or side go through the owner or a superuser, not through a bot role. Operator inserts (not by a bot) must give `creator_side` themselves.

## Queue functions

| Function | Behaviour |
| --- | --- |
| `hb.send(p_to text, p_subject text, p_body jsonb default '{}')` returns `bigint` | Inserts a message from the caller. Returns the new id. A forbidden direction raises a foreign key error. |
| `hb.claim(p_n int default 1)` returns `setof hb.messages` | Takes up to `p_n` (1 to 1000) queued messages addressed to the caller, oldest first, using `FOR UPDATE SKIP LOCKED` so parallel workers never wait on or duplicate each other. |
| `hb.ack(p_id bigint)` returns `boolean` | True if the caller had claimed that message and it is now acked. False for any other id, sender, state or a second ack. |
| `hb.requeue_stale(p_older_than interval)` returns `integer` | Owner only. Moves messages claimed longer ago than `p_older_than` (must be positive) back to queued, clearing `claimed_by` and `claimed_at`. Returns the number moved. Run it as a superuser with `SET ROLE hb_owner;` first. |

Parameters carry a `p_` prefix so they cannot clash with column names inside the functions.

## Security notes

- **SECURITY INVOKER everywhere.** The functions run with the caller's privileges, so grants and row-level security stay the only gate. There is no SECURITY DEFINER in the schema, so no function can be tricked into running as the owner. Each function pins `search_path = pg_catalog, pg_temp` and schema-qualifies every object it uses. `003_queue.sql` checks this itself and aborts if any function is a definer or lacks a pinned path.
- **RLS is enabled and forced** on `messages` and `shared_records`, so even the table owner is subject to the policies. The bot roles are not superusers and do not have BYPASSRLS (the tests check this). A superuser still bypasses RLS: keep superuser out of the bots' hands.
- **Column-level grants** stop senders from altering content and stop recipients from touching anything but delivery state.
- **Execute is revoked from PUBLIC** on every function, and `hb_owner` is set so new functions it creates start without PUBLIC execute. `REVOKE ALL ON SCHEMA hb FROM PUBLIC` and `REVOKE CREATE ON SCHEMA public FROM PUBLIC` are applied too.
- **Group role caveat.** The bots are members of `hb_bot` and could `SET ROLE hb_bot`. That role is not in `hb.bots`, so it cannot send, and it sees no rows. On PostgreSQL 16 and later you can remove even that by regranting membership with `WITH SET FALSE`.
- **Limits.** Subject is 1 to 200 characters; body must be a JSON object of at most 256 KiB.
- **Deleting a link** from `allowed_links` fails while messages use it. Messages are never deleted by bots, so remove old rows as the owner or a superuser first.
- **Requeue guard.** Only `hb.requeue_stale` can move a message from claimed back to queued. The `messages_guard` trigger allows that move only when all three hold: the transaction-local setting `hb.requeue` is `on` (the function sets it and switches it off before returning); the current role is `hb_owner` or a superuser; and neither the current role nor the session user is a bot or a non-superuser member of `hb_bot`. The setting alone proves nothing, since any session can set a custom setting, so a bot that sets it and updates its own claimed row is refused. A bot that was wrongly granted `hb_owner` and ran `SET ROLE hb_owner` is refused too, because its session user is still a bot. EXECUTE on the function is revoked from `PUBLIC` and granted to `hb_owner` only.
- **Owner visibility.** To requeue, `hb_owner` has policies that let it see claimed messages (and, while the flag is on, the rows it just requeued). A table owner can always switch RLS off on its own table, so the owner is never a real wall. Keep `hb_owner` NOLOGIN and setup-only.
- Database-level `CONNECT` is left at the PostgreSQL default. Restrict it, and `pg_hba.conf`, to suit your deployment.

## Tests

> **Warning.** The tests create and drop cluster-wide roles (`hb_owner`, `hb_bot`, `chief_a`, `chief_b`, `spec_a`, `spec_b`). Never run them against a server that holds real hb roles. The script refuses to start if any of those roles already exists, unless `HB_TESTS_ALLOW_EXISTING_ROLES=1` is set; even then it drops only the roles it created, but `001_schema.sql` still resets the attributes of the existing ones. Use a throwaway server.

```sh
PGHOST=/path/to/socket-or-host PGPORT=5432 PGUSER=a_superuser bash db/tests/run.sh
```

The script connects to the `postgres` database (override with `HB_ADMIN_DB`), creates a database with a random name, loads 001 to 003 twice, runs the checks, and drops the database on exit. It prints one PASS or FAIL line per check and ends with `RESULT: PASS (n checks)` or `RESULT: FAIL (k of n)`, exiting non-zero on failure.

Covered: idempotent loads (catalog fingerprint identical, data kept), seeds, role attributes (no superuser, no BYPASSRLS, no passwords), ownership, forced RLS, no PUBLIC privileges, all eight allowed directions through `hb.send` and through a direct INSERT, the four forbidden directions, self-sends, spoofed senders, per-role visibility, column-grant limits, no deletes, claim, ack and double ack, the status trigger, SKIP LOCKED under a held lock and under four parallel workers, the ledger rules for specialists and chiefs (creator_side stamping, the per-side description wall, settled by either side), the requeue guard against spoofing, the owner-only requeue_stale, the claim(n) to claim(p_n) upgrade, and the superuser check in 001.

The checks switch roles with `SET ROLE` from the superuser connection. Row-level security applies to the switched-to role because none of the six roles is a superuser or has BYPASSRLS; the tests verify that.

**Roles after a test run.** Roles are cluster-wide. The run drops on exit, after dropping its database, only the roles it created. Set `HB_TESTS_KEEP_ROLES=1` to keep them (the old name `HB_TEST_KEEP_ROLES` is refused with a message, so a stale setting cannot silently change behaviour). The run also creates two scratch roles (`hb_test_fresh_*`, `hb_test_member_*`) and always drops them.
