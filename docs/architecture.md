# Architecture

## The H

The design is shaped like the letter H. It has two posts and two crossbars.

- **Left post:** Chief A on top, Specialist A below. Side A of the household.
- **Right post:** Chief B on top, Specialist B below. Side B.
- **Top crossbar:** the chiefs talk to each other through the message queue. This is how the two sides coordinate things like a family calendar.
- **Bottom crossbar:** the two specialists talk to each other and share one ledger of joint records. The chiefs never see its detail.
- **The posts themselves:** each chief talks to its own specialist, and only its own.

There are no diagonals. Chief A never talks to Specialist B; Chief B never talks to Specialist A.

```mermaid
flowchart TB
    CA["Chief A"] <-->|queue| CB["Chief B"]
    CA <--> SA["Specialist A"]
    CB <--> SB["Specialist B"]
    SA <-->|"queue + shared_records"| SB
```

## Why the specialists are walled

Take shared money. Both partners need the same facts: who paid for the groceries, what is owed, what was settled. Neither needs the other side's chief reading the detail, and neither partner wants a general-purpose assistant on the other side holding a copy of the ledger.

So the two money specialists work on the facts directly with each other. Each tells its own chief only what that chief needs ("you owe a net amount this month; two items are unsettled"). The raw rows stay between the specialists.

## Parts

Everything lives in schema `hb`. The exact definitions are in `db/`; where this document and `db/` differ, `db/` wins.

| Part | Where | Purpose |
|---|---|---|
| `hb_owner` | 001 | Owns every object. Cannot log in. Under forced row-level security it sees no ledger rows and, in `messages`, only claimed rows (the ones it may requeue) |
| `hb_bot` | 001 | Group role (cannot log in) holding the grants all four bots share |
| `chief_a`, `chief_b`, `spec_a`, `spec_b` | 001 | The bot logins. Not superusers, no BYPASSRLS, no password in SQL |
| `hb.bots` | 001 | One row per bot: name (same as its role), kind (`chief` or `specialist`), side (`a` or `b`) |
| `hb.allowed_links` | 001 | The eight allowed (from, to) directions |
| `hb.messages` | 001 | The queue. A composite foreign key to `allowed_links` refuses any other direction |
| `messages_guard` trigger | 001 | Allows only queued to claimed to acked, and sets the timestamps itself |
| `hb.shared_records` | 001 | The joint money ledger: amount, currency, description, paid_by_side, settled, plus automatic id, timestamps, created_by and creator_side. Triggers stamp the creator and enforce the per-side description rule |
| Grants and row-level security | 002 | Column-level grants; row-level security enabled and forced on `messages` and `shared_records` |
| `hb.send`, `hb.claim`, `hb.ack` | 003 | The queue functions, all `SECURITY INVOKER` with a pinned `search_path` |
| `hb.requeue_stale` | 003 | Operator-only: moves stale claimed messages back to queued. Executable by `hb_owner` only |
| Wall tests | `db/tests/run.sh` | Throwaway database; checks every allowed and forbidden path |

Setup, tests and backups use a separate superuser login of your own (the setup guide calls it `hb_setup`). `hb_owner` is never a login.

## Allowed-links matrix

A "yes" means the database lets the sender (row) message the recipient (column). Everything else is refused.

| From \ To | chief_a | chief_b | spec_a | spec_b |
|---|---|---|---|---|
| chief_a | no | yes | yes | **no** |
| chief_b | yes | no | **no** | yes |
| spec_a | yes | **no** | no | yes |
| spec_b | **no** | yes | yes | no |

Eight directed pairs: chief_a<->chief_b, chief_a<->spec_a, chief_b<->spec_b, spec_a<->spec_b. Self-sends are refused too (no self rows, and a check on `allowed_links`). The refusal comes from the foreign key on `messages`, so it applies whether a bot calls `hb.send` or inserts directly. The sender cannot be faked: a row-level security policy requires `from_slug` to equal the logged-in role.

## Who can see and do what

| Object | Chiefs | Specialists |
|---|---|---|
| `hb.bots`, `hb.allowed_links` | read only | read only |
| `hb.messages`, rows it sent or received | read | read |
| `hb.messages`, rows between other roles | invisible | invisible |
| Send (insert) a message | only `from_slug`, `to_slug`, `subject`, `body`; sender must be itself | same |
| Update a message | only as recipient, only the delivery state, only forward | same |
| Delete a message | no | no |
| `hb.shared_records` | **no access at all** ("permission denied") | read all rows; insert; update `settled` on any row and `description` only on rows its own side created |
| Delete a ledger row | no | no |
| Change roles, links, policies or functions | no | no |

So Chief A cannot read a message from Specialist A to Specialist B, and cannot read `shared_records`. What Chief A knows about the ledger is what Specialist A chose to put in a message to it. Bots can read the allowed-links table, so a bot can check whom it may message before trying.

Within the ledger, each row carries `creator_side`, stamped by a trigger from the side of the bot that inserted it (`created_by` is stamped the same way). A bot cannot set or change either. Only the creating side may change a row's `description`; either side may set `settled`. `paid_by_side` is independent of `creator_side`, because one side often records a shared expense the other side paid. Amount, currency and paying side cannot be changed by either bot; a correction goes through the operator's superuser login.

## Message lifecycle

1. **Queued.** A sender calls `hb.send(p_to, p_subject, p_body)`. The database checks the direction (foreign key), the sender (policy), the subject (1 to 200 characters) and the body (a JSON object of at most 256 KiB). If any check fails, nothing is stored.
2. **Claimed.** The recipient calls `hb.claim(p_n)` (`p_n` from 1 to 1000). The database takes up to `p_n` of that recipient's queued messages, oldest first, locks them with `FOR UPDATE SKIP LOCKED` so parallel workers neither wait nor collide, and marks them claimed. The trigger stamps `claimed_at` and `claimed_by`.
3. **Acked.** The recipient calls `hb.ack(p_id)`. It returns `true` if the message was the caller's and claimed, and stamps `acked_at`. Any other case (wrong id, someone else's message, not claimed, already acked) returns `false`.
4. **Requeued (operator only).** `hb.requeue_stale(p_older_than interval)` moves messages claimed longer ago than `p_older_than` back to queued, clearing `claimed_by` and `claimed_at`, and returns how many it moved. Only `hb_owner` can execute it, so the operator runs it from a superuser session after `SET ROLE hb_owner`. The guard trigger allows claimed to queued only while that function has switched on its transaction-local `hb.requeue` setting, only for `hb_owner` or a superuser, and never when the current role or session user is a bot, so a bot cannot fake a requeue.

There is no other move: a message cannot skip claimed, go from acked anywhere, or be deleted by a bot, and nothing runs on a timer. Stuck-claim recovery has two layers. First, a bot that crashes after claiming finds its unfinished messages on its next turn by reading its own rows with `status = 'claimed'` and finishes them; the briefs tell each bot to do that first. Second, if the bot is gone or stuck, the operator runs `hb.requeue_stale` with a generous age. A requeued message may be handled twice if its first bot was only slow, so bots should make their work safe to repeat; that bot's later `hb.ack` returns `false`.

Messages are kept for history. Old rows can be removed only by the operator's superuser login.

## Specialist record exchange

Specialists coordinate in two ways, both private to the pair:

- **Messages** between `spec_a` and `spec_b`, for requests and replies ("please confirm row 12").
- **`shared_records`** rows for the durable facts: each row is one joint expense or payment, with amount, currency, description, which side paid, and whether it is settled.

A good habit: the specialist whose side paid adds the row (any specialist may add a row for either paying side, but only its own side may later edit the description); the other confirms by message; `settled` is set to true only once both humans agree it is squared up.

## Threat model

**What we assume.** Any bot may misbehave. It may be confused, wrongly configured, or fed hostile text (prompt injection) through an email, a web page, or a message. Assume it will try whatever its login allows, including things an attacker slipped into its instructions.

**What the database stops.**

- A chief reading `shared_records`: no grant at all.
- A chief messaging the other side's specialist, or a specialist messaging the other side's chief: no row in `allowed_links`, so the foreign key refuses it.
- A bot reading messages between other roles: row-level security hides them.
- A bot pretending to be another bot: the insert policy requires `from_slug` to be the logged-in role.
- A recipient forging timestamps or rewinding a message: column grants plus the guard trigger.
- A specialist changing an amount or deleting a row: no grant.
- A specialist rewriting the description of a row the other side created, or faking which side created it: a trigger stamps `creator_side` and refuses the edit.
- A function being used to borrow more power: all functions are `SECURITY INVOKER`, so they can do only what the caller could do anyway.
- A bot changing the rules: only a superuser can edit roles, links, policies or functions.
- A bot putting messages back in the queue: only `hb_owner` may run `hb.requeue_stale`, and the guard trigger refuses a requeue whenever a bot role is involved.

`db/tests/run.sh` tries each of these as the real role and expects a refusal. It creates and drops the cluster-wide hb roles, so it refuses to start (exit code 3) on a server where they already exist unless `HB_TESTS_ALLOW_EXISTING_ROLES=1` is set. Run it on a throwaway server.

**What it does not stop.**

- A bot leaking what it is *allowed* to see, for example a specialist who copies raw rows into a message to its own chief. The briefs forbid it; only people and review catch it.
- Either specialist setting `settled` on any row. Allowed by design; visible in `updated_at`.
- A bot sending a large volume of messages within its allowed links. There is a size limit per message, not a rate limit.
- Anyone with a superuser login or a database backup. These see everything. Guard them.
- Someone who steals a bot's connection string. They get exactly that bot's access, no more. Change the password.
- A bot being talked into a real-world action it can take outside the database, such as emailing as the human. The briefs require the human's own yes; the database cannot help.
- Network exposure, and on macOS Homebrew the default password-free local login. The setup guide covers both.

**The main idea.** If a bot is manipulated into trying to read the other side's walled data, the database refuses. It does not matter how clever the injected text was.

## Design choices

- **Postgres, not a chat room.** Roles, row-level security, foreign keys and transactions come built in, and they are the part that must not be wrong.
- **Pull, not push.** Bots claim messages on their own schedule. The database never calls a bot.
- **No definer functions.** The functions add convenience, never privilege.
- **One example pair.** Money is the example because both sides need the same facts but not each other's chiefs. The same pattern fits any pair; see "Add a second walled pair" in the setup guide.
- **Summaries up, records across.** Detail stays at the specialist level; chiefs get the headline.
