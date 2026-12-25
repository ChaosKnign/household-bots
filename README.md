# household-bots

A template for running a small household of AI assistant bots that coordinate through one shared Postgres database, with privacy walls enforced by the database itself.

**Status: template / example.** It is a starting point to copy and adapt, not a finished product. Read the schema, run the tests, and change it to fit your home before you trust it with anything private.

## The idea in one minute

Two people share a household. Each has a chief of staff bot. Each chief has a specialist for something the two sides share and also want to keep private from each other in detail, in this example, shared household money.

- **Chief A** and **Chief B** are the only bots that talk to each other, through a message queue in Postgres.
- **Specialist A** serves Chief A's side. **Specialist B** serves Chief B's side.
- Each specialist talks only to its own chief and to its opposite number.
- The two specialists keep a shared ledger (`shared_records`) of joint expenses and settlements. Only they can read or write it. The chiefs see summaries, not the raw rows.

## The H

Two vertical posts, two crossbars. Each post is one side of the household. The top crossbar is the chiefs' queue. The bottom crossbar is the specialists' private record exchange.

```mermaid
flowchart TB
    CA["Chief A"]
    CB["Chief B"]
    SA["Specialist A (money)"]
    SB["Specialist B (money)"]

    CA <-->|"chief queue (messages)"| CB
    CA <-->|"own side"| SA
    CB <-->|"own side"| SB
    SA <-->|"walled records (shared_records + messages)"| SB
```

Same picture in plain text:

```text
   Side A                                         Side B

  +---------+      chief queue (messages)      +---------+
  | Chief A |<-------------------------------->| Chief B |
  +---------+                                   +---------+
       ^                                             ^
       | own side                           own side |
       v                                             v
  +--------------+   walled records     +--------------+
  | Specialist A |<-------------------->| Specialist B |
  +--------------+  (shared_records)    +--------------+

  Not allowed, ever:  Chief A <-> Specialist B
                      Chief B <-> Specialist A
```

## Why walls matter

A household bot knows a lot about its person. If every bot could ask every other bot anything, one confused or manipulated bot could leak one partner's private business to the other, or to anything that can talk to a bot. Polite instructions ("please don't share this") are not a wall. A database permission is.

In this template the rules live in Postgres: separate login roles, an allowed-links table, and row-level security. A bot that is told, tricked, or prompt-injected into reading the other side's data gets an error from the database, not an answer.

## What is in this repo

| Path | What it is |
|---|---|
| `docs/setup-guide.md` | Plain-English, step-by-step setup for a non-developer |
| `docs/architecture.md` | The design in depth: links matrix, message lifecycle, threat model |
| `briefs/` | One brief template per bot, to paste into each bot's instructions |
| `.env.example` | Placeholder connection strings (copy to `.env`, which is gitignored) |
| `db/` | The SQL: schema, roles and row-level security, queue functions, tests |
| `CONTRIBUTING.md`, `SECURITY.md` | How to help, and how to report a problem safely |

The `db/` folder holds:

- `001_schema.sql` (must be run as a superuser): the roles (`hb_owner`, the `hb_bot` group, and the four bot logins), schema `hb`, the tables (`bots`, `allowed_links`, `messages`, `shared_records`), their limits, and a trigger that lets a message move only from queued to claimed to acked (plus the operator-only requeue from claimed back to queued).
- `002_roles.sql`: grants (column by column where it matters) and forced row-level security.
- `003_queue.sql`: the queue functions `hb.send`, `hb.claim` and `hb.ack`, plus `hb.requeue_stale` for the operator, all `SECURITY INVOKER` so they can never do more than the calling bot could do itself.
- `tests/run.sh`: builds a throwaway database, loads everything twice, and checks every allowed and forbidden move (246 checks at the time of writing). Run it only on a throwaway server; it refuses to start if the hb roles already exist.
- `db/README.md`: the exact contract. Where any other document differs from `db/`, `db/` wins.

## Quick start

You do not need to be technical. The setup guide assumes you have never opened a terminal or used a database, and it covers Mac, Windows (through Ubuntu, which Windows can install for free) and Linux, one copy-and-paste command at a time.

What you need before you start:

- A computer that stays switched on, where the database will live.
- Four bots on an AI assistant platform that can keep a secret for each bot, run SQL against a PostgreSQL database, reach that computer, and wake on a schedule or trigger. If yours cannot, this template will not work with it yet.
- A password manager, and about an hour.

Then follow [docs/setup-guide.md](docs/setup-guide.md) from the top. In outline:

1. Download this repository as a ZIP (green **Code** button, **Download ZIP**) and open a terminal in the folder.
2. Install Postgres, create the setup login and the database.
3. Make your `.env` file with a different random password for each bot.
4. Run the wall tests and watch them pass.
5. Load the `db/` files in order and set each bot's password.
6. Give each bot only its own connection string, and paste in its brief from [briefs/](briefs/) with the {{PLACEHOLDERS}} filled in.
7. Ask your bots to try the allowed and forbidden moves in step 9 of the guide before any real data goes in.

## What this is not

- Not a hosted service. You run the database.
- Not a way to make bots trustworthy. It limits the damage when one is not.
- Not a substitute for the humans' own approval on spending money or sending messages in their name. The briefs keep those gates with the humans.

## License

MIT. See [LICENSE](LICENSE).
