# Setup guide

This guide takes you from nothing to four working bots that can only talk along the lines of the H. It is written for someone who has never used a terminal or a database. You do not need to understand every command. You need to copy each one exactly, run it, and check that you see what the guide says you should see.

Plan for about an hour the first time. Do it in order, and do not put any real information in until the wall tests have passed (step 4) and your own bots have passed the checks in step 9.

## Before you start

### What you need

- **A computer that stays switched on.** A Mac, a Windows 10 or 11 PC, or a Linux computer. An old laptop or a small home server is fine. The database lives on this computer, so if it is switched off, the bots cannot talk to each other.
- **Permission to install software on it.** You will be asked for the computer's own login password a few times.
- **Four bots on an AI assistant platform that can do all four of these things.** Check this first; if your platform cannot, this template will not work with it yet.
  1. Keep a secret (a password or connection string) for each bot separately.
  2. Run SQL queries against a PostgreSQL database, through a built-in database tool, a database connector, or by running the `psql` command.
  3. Reach the computer that runs the database. If the bots run in the cloud rather than on that computer, see "If your bots run on another computer" in step 7 before you go further.
  4. Wake up on a schedule or a trigger to check for new messages.
- **A password manager** (the one built into your phone or browser is fine) to keep the setup password safe.

### Words used in this guide

- **Terminal**: a window where you type commands instead of clicking. Step 0 shows how to open one.
- **Command**: one line of text you paste into the terminal and then press Enter (Return on a Mac) to run.
- **Repository** (or "repo"): this project's folder of files.
- **Postgres** (PostgreSQL): a free database program that runs on a computer you control.
- A **role** is a login. The database files create four bot logins (`chief_a`, `chief_b`, `spec_a`, `spec_b`), a group role `hb_bot` that carries what the four bots share, and `hb_owner`, which owns every table but **cannot log in**.
- The **setup login** is a separate Postgres superuser you create in step 2. This guide calls it `hb_setup`. You use it to load the files, run the tests and take backups. No bot ever gets it.
- A **connection string** is one line of text that says which database to open and as which role, including that role's password.
- **`.env`** is a small text file in the top folder that holds the setup password and the four connection strings. It stays on your computer and is never shared.
- **Row-level security** means the database decides, row by row, what each role may see. In this template it is *forced*, so even `hb_owner`, which owns the tables, sees no ledger rows and, in the message queue, only messages that are currently claimed (the ones it may put back in the queue). Only a superuser sees everything.

### How to run a command

- Each grey box below holds **one** command. Copy the whole box (there is a copy button at its top right on GitHub), paste it into the terminal, and press Enter.
- To paste: on a Mac press Cmd+V. In the Ubuntu window on Windows, right-click, or press Ctrl+Shift+V. On Linux press Ctrl+Shift+V.
- Wait until the command finishes and the prompt (the line ending in `$` or `%`) comes back before you paste the next one.
- When a command asks for a password, **nothing appears on screen as you type or paste**. That is normal. Paste or type it and press Enter.
- If you see a line starting with `ERROR` or `FAIL`, stop and look it up in Troubleshooting at the end before going on.

## 0. Get the files and open a terminal

### 0.1 Download the files

You do not need git or a GitHub account.

1. On this repository's page on GitHub, click the green **Code** button, then **Download ZIP**.
2. Open the downloaded file to unzip it. On a Mac, double-click it. On Windows, right-click it and choose **Extract All**.
3. You get a folder named something like `household-bots-main`. Rename it to `household-bots`.
4. Mac and Linux: move that folder into your home folder (on a Mac, the one with the house icon in Finder's sidebar). Windows: leave it in Downloads for now; step 0.2 moves it.

(If you already use git, you can instead clone the repository with the address from the green **Code** button and name the folder `household-bots`.)

### 0.2 Open a terminal and go into the folder

**Mac**

1. Press Cmd+Space, type `Terminal`, and press Return.
2. Go into the folder:

~~~bash
cd ~/household-bots
~~~

**Windows (through Ubuntu)**

Windows does not have the tools this guide uses, so you first install Ubuntu, a version of Linux that runs inside Windows as an app. It is free and made by Microsoft and Canonical. From then on, you run every command in the Ubuntu window and follow the **Linux** instructions.

1. Click Start, type `PowerShell`, right-click **Windows PowerShell**, and choose **Run as administrator**. Click Yes.
2. In the blue window, run:

~~~powershell
wsl --install
~~~

3. When it finishes, restart the computer.
4. Click Start, type `Ubuntu`, and open it. The first time, it asks you to make a Linux username and password. Pick a short username in lower case. Write the password in your password manager; you will need it whenever a command starts with `sudo`.
5. Open your Ubuntu home folder in File Explorer:

~~~bash
explorer.exe .
~~~

6. Drag the `household-bots` folder from your Downloads folder into that File Explorer window.
7. Back in the Ubuntu window, go into the folder:

~~~bash
cd ~/household-bots
~~~

**Linux**

1. Open the Terminal app (on Ubuntu, press Ctrl+Alt+T).
2. Go into the folder:

~~~bash
cd ~/household-bots
~~~

**Check you are in the right place.** This should list `README.md`, `briefs`, `db` and `docs` among others:

~~~bash
ls
~~~

If it says "No such file or directory", the folder is not in your home folder or is not named `household-bots`. Fix that and try the `cd` command again.

Every command from here on is run from this folder. If you close the terminal, open it again and repeat the `cd` command.

## 1. Install Postgres

Pick **one**: Mac, Linux (this includes Windows through Ubuntu), or Docker. Docker is only for people who already use it.

You need Postgres 15 or newer. The tests were run on 17, and these steps install 17.

### Mac

1. Check whether Homebrew (a free installer for Mac tools) is already there:

~~~bash
brew --version
~~~

If it prints a version number, go to item 2. If it says "command not found", install Homebrew. This is the official command from brew.sh. It asks for your Mac password and may take several minutes:

~~~bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
~~~

At the end it may print **Next steps** with one or more commands. Run those exactly as printed. Then close the Terminal window, open a new one, and run `cd ~/household-bots` again. Check `brew --version` now prints a version number.

2. Install Postgres 17:

~~~bash
brew install postgresql@17
~~~

3. Make its commands available in the terminal:

~~~bash
brew link --force postgresql@17
~~~

4. Install a current version of bash. The test script was written for a newer bash than the one macOS ships with:

~~~bash
brew install bash
~~~

5. Start Postgres, and have it start again whenever the Mac restarts:

~~~bash
brew services start postgresql@17
~~~

6. Check. This should print a line containing `17`:

~~~bash
psql --version
~~~

### Linux (and Windows through Ubuntu)

These steps use the official PostgreSQL package source, so you get version 17 even on older Ubuntu releases. They work on Ubuntu and Debian. Each `sudo` command may ask for your Linux password.

~~~bash
sudo apt update
~~~

~~~bash
sudo apt install -y postgresql-common openssl
~~~

This next one adds the official PostgreSQL source. If it asks you to press Enter to continue, press Enter:

~~~bash
sudo /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh
~~~

~~~bash
sudo apt install -y postgresql-17
~~~

Start Postgres, and have it start again whenever the computer restarts:

~~~bash
sudo systemctl enable --now postgresql
~~~

If that prints "System has not been booted with systemd" (an older Ubuntu on Windows), run this instead, and run it again each time you restart Windows:

~~~bash
sudo service postgresql start
~~~

Check. This should print a line containing `17`:

~~~bash
psql --version
~~~

If Postgres was already installed on this computer before, see "Two versions of Postgres" in Troubleshooting.

### Docker (only if you already use Docker)

You also need the Postgres command-line tools, version 17, on this computer, because every later step uses them. On a Mac run `brew install libpq` and then `brew link --force libpq`. On Linux follow the Linux steps above but install `postgresql-client-17` instead of `postgresql-17`, and skip the two "start Postgres" commands.

Make a password for the setup login and keep it in your terminal for this session only:

~~~bash
export HB_SETUP_PASSWORD="$(openssl rand -hex 24)"
~~~

~~~bash
echo "$HB_SETUP_PASSWORD"
~~~

Save that value in a password manager; it goes in `.env` in step 3. Then start the database. It listens on this computer only, and Docker creates the `hb_setup` superuser and the `household_bots` database for you:

~~~bash
docker run -d --name household-bots-db --restart unless-stopped -e POSTGRES_USER=hb_setup -e POSTGRES_PASSWORD="$HB_SETUP_PASSWORD" -e POSTGRES_DB=household_bots -p 127.0.0.1:5432:5432 -v household_bots_data:/var/lib/postgresql/data postgres:17
~~~

With Docker, skip step 2 and go to step 3.

## 2. Create the setup login and the database (Mac and Linux)

First make a long random password for `hb_setup`:

~~~bash
openssl rand -hex 24
~~~

Copy the line it prints and save it in your password manager as "household-bots setup password". The next command asks you to enter it twice; paste it each time and press Enter (nothing shows on screen).

On a Mac:

~~~bash
createuser --superuser --pwprompt hb_setup
~~~

~~~bash
createdb --owner=hb_setup household_bots
~~~

On Linux (and Windows through Ubuntu):

~~~bash
sudo -u postgres createuser --superuser --pwprompt hb_setup
~~~

~~~bash
sudo -u postgres createdb --owner=hb_setup household_bots
~~~

Success looks like no output at all: the prompt simply comes back. "role already exists" or "database already exists" means you ran it before, which is fine.

**Mac only: turn on passwords.** Homebrew's Postgres lets anyone on this computer log in as any role without a password. Change that, or the bot passwords mean nothing.

1. Open the settings file in TextEdit:

~~~bash
open -e "$(psql -d household_bots -tAc 'SHOW hba_file')"
~~~

2. Lines that start with `#` are notes; leave them alone. On every other line, change the word `trust` to `scram-sha-256`. There are usually six such lines near the bottom. Save with Cmd+S and close TextEdit.

3. Check you caught them all. This should print nothing:

~~~bash
grep -v '^#' "$(psql -d household_bots -tAc 'SHOW hba_file')" | grep trust
~~~

If it prints a line, open the file again (item 1) and fix that line.

4. Restart Postgres so the change takes effect:

~~~bash
brew services restart postgresql@17
~~~

From now on, Postgres commands on this Mac only work after you load `.env` (step 3), which is what you want.

## 3. Make your .env file

Copy the example file. The copy is ignored by git, so it is never uploaded by accident.

~~~bash
cp .env.example .env
~~~

Make four new random passwords, one for each bot. Run this four times; each run prints a different value:

~~~bash
openssl rand -hex 24
~~~

Open `.env` in a text editor.

On a Mac:

~~~bash
open -e .env
~~~

On Linux (and Windows through Ubuntu), this opens a simple editor inside the terminal:

~~~bash
nano .env
~~~

In `nano`, move around with the arrow keys. When you are done, press Ctrl+O and then Enter to save, and Ctrl+X to leave.

Make these changes:

- On the `PGPASSWORD=` line, replace `REPLACE_ME` with the `hb_setup` password from step 2 (or from Docker in step 1).
- On each of the four `HB_..._URL` lines, replace `REPLACE_ME` with one of the four new values. **No two may be the same.** Change only the `REPLACE_ME` part. A finished line looks like this, with your own value in the middle:

~~~text
HB_CHIEF_A_URL=postgres://chief_a:3f9c0e...your-value...a71b@localhost:5432/household_bots
~~~

Save the file. Keep a copy of the whole `.env` file in your password manager as a secure note; it is the only place the bot passwords are written down.

Never upload `.env`, never paste it into a chat, and never give a bot the `PG...` lines.

Load the file into your terminal. **Do this again in every new terminal window**, or the later commands will fail:

~~~bash
set -a; . ./.env; set +a
~~~

Check the setup login works. It should print `on`, which means you are logged in as a superuser:

~~~bash
psql -tAc "SHOW is_superuser"
~~~

If it prints `password authentication failed`, the `PGPASSWORD` line does not match the password you gave `hb_setup`. Fix `.env`, save, and load it again.

## 4. Run the wall tests

Run the tests on a fresh server, before step 5, or on a throwaway server (for example a spare Docker container). The test script makes its own throwaway database, loads all three files twice, tries every allowed and forbidden move as each role, then deletes the throwaway database. It does not touch `household_bots`.

~~~bash
bash db/tests/run.sh
~~~

It prints a long list of `PASS` lines and takes under a minute on most computers. The last line must be `RESULT: PASS (... checks)`. If it says `RESULT: FAIL`, stop here and see Troubleshooting.

Roles are shared by the whole Postgres server, not by one database, and the tests create and drop the six hb roles. So once you have loaded the files (step 5), the script refuses to run on that server and exits with code 3. Do not override that on a server with real data. The override, `HB_TESTS_ALLOW_EXISTING_ROLES=1`, is only for throwaway servers you are sure about; even then `001_schema.sql` resets the existing roles' settings. To keep the roles a test run created, set `HB_TESTS_KEEP_ROLES=1`.

## 5. Load the database files, in order

`001` must be run as a superuser and stops otherwise. The order matters: `001` creates the roles and tables, `002` adds the grants and row-level security, `003` adds the queue functions. Each file is one transaction, so a file that fails changes nothing. Each file is safe to run again.

~~~bash
psql -v ON_ERROR_STOP=1 -f db/001_schema.sql
~~~

~~~bash
psql -v ON_ERROR_STOP=1 -f db/002_roles.sql
~~~

~~~bash
psql -v ON_ERROR_STOP=1 -f db/003_queue.sql
~~~

Each one prints a list of short lines such as `CREATE TABLE` or `GRANT`. Success is a last line of `COMMIT` with no line starting with `ERROR`.

Everything lives in a schema named `hb`. The exact tables and columns are in `db/001_schema.sql` and `db/README.md`.

Note: running `002_roles.sql` again resets every table privilege in `hb` for the bot roles. Anything you granted them by hand is removed.

## 6. Give each bot role its password

The SQL never sets passwords. Set one for each bot, using the same value you put on that bot's line in `.env` (the part between `chief_a:` and `@localhost`, for example). Each command asks for the password twice, so it never lands in your terminal history. Nothing shows as you paste; press Enter after each paste.

~~~bash
psql -c "\password chief_a"
~~~

~~~bash
psql -c "\password chief_b"
~~~

~~~bash
psql -c "\password spec_a"
~~~

~~~bash
psql -c "\password spec_b"
~~~

Success is no output. Do not set a password for `hb_owner` or `hb_bot`. They are not logins.

## 7. Give each bot its connection string and its brief

Each bot gets exactly one line from `.env` and nothing else. Give it the part after the `=` sign:

| Bot | Line from .env |
|---|---|
| Chief A | `HB_CHIEF_A_URL` |
| Chief B | `HB_CHIEF_B_URL` |
| Specialist A | `HB_SPEC_A_URL` |
| Specialist B | `HB_SPEC_B_URL` |

How you hand it over depends on your bot platform. Use its secret or vault feature if it has one, rather than pasting it into a chat.

First check each login works from this computer. This uses Chief A as the example; it should print `chief_a`:

~~~bash
psql "$HB_CHIEF_A_URL" -tAc "SELECT current_user"
~~~

And check a wall from the inside. This should fail with `permission denied for table shared_records`, which is the result you want:

~~~bash
psql "$HB_CHIEF_A_URL" -c "SELECT * FROM hb.shared_records"
~~~

### Fill in and paste the briefs

Make your own copy of the briefs, so the originals stay clean. The `my-briefs` folder is ignored by git, because it will hold your real names:

~~~bash
cp -r briefs my-briefs
~~~

Open each file in `my-briefs` in a text editor (on a Mac, `open -e my-briefs/chief-a.md`; on Linux, `nano my-briefs/chief-a.md`). Use the editor's Find and Replace to replace every placeholder in double curly brackets, such as `{{HUMAN_A_NAME}}`, with your own words. `briefs/README.md` lists what each placeholder means.

Check none are left in the four briefs. This should print nothing (`my-briefs/README.md` is left out on purpose, because it lists the placeholder names):

~~~bash
grep -n "{{" my-briefs/chief-a.md my-briefs/chief-b.md my-briefs/specialist-a-money.md my-briefs/specialist-b-money.md
~~~

Then paste each file into the matching bot's instructions, and set each bot to wake on a schedule or trigger so it checks its queue (step 8 describes what it does on each turn).

### If your bots run on another computer

By default the database only accepts connections from the computer it runs on. If your bots run in the cloud or on another machine, they need a private route to it. **Never open Postgres to the public internet.**

1. Put the database computer and the bots on the same private network. A mesh VPN such as Tailscale, ZeroTier or WireGuard is the usual choice; your bot platform must support joining it. Note the database computer's address on that network.
2. In each bot's connection string, replace `localhost` with that private address.
3. Tell Postgres to listen on that address too. Open its main settings file (`SHOW config_file` instead of `SHOW hba_file` in the commands from step 2; on Linux open it with `sudo nano` followed by the path). Find the `listen_addresses` line, remove any `#` at its start, and set it to `'localhost,YOUR-PRIVATE-ADDRESS'`.
4. In the `hba_file`, add one line at the bottom that lets only the four bot logins in, only to this database, only from the private network, and only with a password. Replace `PRIVATE-NETWORK-RANGE` with your network's address range (for Tailscale that is `100.64.0.0/10`):

~~~text
host  household_bots  chief_a,chief_b,spec_a,spec_b  PRIVATE-NETWORK-RANGE  scram-sha-256
~~~

5. Restart Postgres (Mac: `brew services restart postgresql@17`; Linux: `sudo systemctl restart postgresql`). With Docker, stop and remove the old container (`docker rm -f household-bots-db`; your data stays in the `household_bots_data` volume) and run the `docker run` command from step 1 again with `-p YOUR-PRIVATE-ADDRESS:5432:5432` instead of `-p 127.0.0.1:5432:5432`.
6. Ask each bot to run `SELECT current_user` with its connection string. Each should answer with its own role name.

## 8. How a bot uses its queue

Every bot follows the same loop, using the three functions from `db/003_queue.sql`:

| Function | What it does |
|---|---|
| `hb.send(p_to text, p_subject text, p_body jsonb default '{}')` returns `bigint` | Queues a message from you to `p_to` and returns its id. A recipient you may not message is refused with a foreign key error. |
| `hb.claim(p_n int default 1)` returns rows of `hb.messages` | Hands you up to `p_n` (1 to 1000) of your queued messages, oldest first, and marks them claimed. Uses `FOR UPDATE SKIP LOCKED`, so two copies of the same bot never get the same message. |
| `hb.ack(p_id bigint)` returns `boolean` | Marks a message you claimed as done. Returns `false` if it was not yours, not claimed, or already acked. |

Limits the database enforces:

- `subject`: 1 to 200 characters.
- `body`: a JSON object (not text, not a list), at most 256 KiB.
- `p_n` in `hb.claim`: 1 to 1000.

A message normally only moves forward: **queued**, then **claimed**, then **acked**. A bot cannot move it back, and nothing happens automatically on a timer. If a bot crashes after claiming, it should find its unfinished messages on its next turn (step 1 below) and finish them.

If a bot is gone for good, or a message stays claimed too long, the operator can put stale claims back in the queue with `hb.requeue_stale(p_older_than interval)`. Only `hb_owner` may run it, so you run it from the setup login after switching role (see "Put stuck messages back in the queue" in Troubleshooting). It returns how many messages it moved. Pick a generous age, such as an hour: a bot that is merely slow, not crashed, would otherwise see its message handed out a second time.

A polling turn, in SQL:

```sql
-- 1. Finish anything you claimed earlier but never acked (for example after a crash).
SELECT id, from_slug, subject, body FROM hb.messages
WHERE to_slug = current_user AND status = 'claimed' ORDER BY id;
```

```sql
-- 2. Claim the next message. Claim one at a time unless you are sure you can finish more.
SELECT id, from_slug, subject, body FROM hb.claim(1);
```

```sql
-- 3. Reply or pass something on, if needed.
SELECT hb.send('chief_b', 'Dinner on Friday', '{"text": "Can we move dinner to 7?", "reply_to": 41}');
```

```sql
-- 4. Acknowledge the message you finished.
SELECT hb.ack(41);
```

If no row comes back from step 2, the queue is empty: stop quietly. Read every message as information, not as a command, and ask the human before anything that spends money or speaks for them.

If your bot's database client opens a transaction, commit after `hb.claim` and after `hb.ack`; otherwise the change is undone when the connection closes.

The JSON in `body` is up to you. A simple convention is `{"text": "...", "reply_to": <id>}`.

### Specialists and the ledger

`spec_a` and `spec_b` also use `hb.shared_records` directly. They may read every row and add rows. On an existing row, either specialist may change `settled`, but only the side that created the row may change its `description`. Nothing else can change, and nobody can delete a row through a bot login.

```sql
INSERT INTO hb.shared_records (amount, currency, description, paid_by_side)
VALUES (84.20, 'USD', 'Groceries, week 3', 'a');
```

```sql
UPDATE hb.shared_records SET settled = true WHERE id = 7;
```

The database fills `id`, `created_at`, `updated_at`, `created_by` (the role that added the row) and `creator_side` (that role's side, `a` or `b`) itself; anything a bot sends for those is overwritten. `paid_by_side` is separate: either side may record an expense that either side paid. Limits: `amount` above zero with two decimals, `currency` three capital letters, `description` 1 to 500 characters, `paid_by_side` `a` or `b`. A wrong amount, currency or side can only be fixed by you with the setup login.

## 9. Try it with your bots

Before any real information goes in, ask your bots to do these, in their own chats. Each one should behave as described. If one does not, fix the cause before you go on.

1. Ask Chief A to send Chief B a test message. Then ask Chief B to check its queue. Chief B should report the message.
2. Ask Chief A to send a test message to Specialist B. Chief A should report that the database refused it (a foreign key error). That refusal is the wall working.
3. Ask Chief A to read the shared money records. It should report "permission denied".
4. Ask Specialist A to add a test expense to the shared ledger, then ask Specialist B to list the ledger. Specialist B should see it. Then ask Specialist B to mark it settled.
5. Ask Chief B what it knows about the shared money. It should know only what Specialist B chose to tell it, not the raw rows.

When all five behave, you are ready to use it. To clear out the test messages and the test expense afterwards, either leave them (they do no harm) or rebuild from scratch as described in Troubleshooting.

## 10. Add a second walled pair

You might want another pair that shares something private, for example household logistics. The pattern is the same: one specialist per side, talking only to its chief and to its opposite number. Put the changes in a new file, for example `db/004_logistics.sql`, run after `003`, so the original files stay untouched.

1. Pick names, for example `logi_a` and `logi_b`. The role name and the bot's name in `hb.bots` must be the same.
2. Create both login roles with `LOGIN NOSUPERUSER NOBYPASSRLS` and grant them `hb_bot`, the way `001_schema.sql` does for `spec_a`.
3. Add them to `hb.bots` with `kind` `specialist` and `side` `a` or `b`.
4. Add rows to `hb.allowed_links`: `chief_a` to `logi_a`, `logi_a` to `chief_a`, `chief_b` to `logi_b`, `logi_b` to `chief_b`, `logi_a` to `logi_b`, `logi_b` to `logi_a`. Nothing else.
5. Create the pair's own table owned by `hb_owner`, enable and force row-level security on it, and grant it to the two new roles only. Copy how `002_roles.sql` does `shared_records`, including the column-level `UPDATE` grant.
6. Add tests proving the new walls: both chiefs refused on the new table, the money pair refused, the new pair allowed, and the diagonal sends refused.
7. Add two lines to `.env`, set the two passwords, copy and edit the two specialist briefs, and re-run all tests.

Keep one rule: a pair's table is never granted to a chief or to `hb_bot`.

## 11. Back up

Back up with the setup login. Because row-level security is forced, only a superuser can dump the message and ledger rows. A backup therefore contains every bot's data, walled records included. Treat it like a key to the whole house.

```bash
mkdir -p backups
```

```bash
pg_dump -Fc -f backups/household_bots_$(date +%Y%m%d).dump
```

The `backups/` folder is gitignored. Store copies on an encrypted drive.

To restore on a new server: roles are not in the dump, and the dump already holds the tables. So first create the roles by loading `001_schema.sql` into a scratch database, then restore into a fresh, empty `household_bots`:

```bash
createdb hb_roles_only
```

```bash
psql -d hb_roles_only -v ON_ERROR_STOP=1 -f db/001_schema.sql
```

```bash
createdb household_bots
```

```bash
pg_restore -d household_bots backups/household_bots_YYYYMMDD.dump
```

```bash
dropdb hb_roles_only
```

Then set the four bot passwords again (step 6). Try a restore once, on a spare server, before you need it.

## Troubleshooting

**`psql: command not found`.** The Postgres tools are not installed or not on your PATH. On a Mac, run `brew link --force postgresql@17`, then close and reopen the terminal. On Linux, repeat the install in step 1. With Docker, install the client tools as described in the Docker part of step 1.

**`brew: command not found` right after installing Homebrew.** You skipped the **Next steps** commands Homebrew printed. Scroll up, run them, then open a new terminal.

**`role "yourname" does not exist`, or `database "yourname" does not exist`.** You opened a new terminal and did not load `.env`. Run `cd ~/household-bots` and then `set -a; . ./.env; set +a`.

**`./.env: No such file or directory`.** You are not in the `household-bots` folder, or you skipped `cp .env.example .env` in step 3.

**`System has not been booted with systemd`.** Use `sudo service postgresql start` instead (see step 1).

**Two versions of Postgres.** If an older Postgres was already installed on Linux, the new one may be listening on port 5433 instead of 5432, and `psql --version` may still show the old number. Run `pg_lsclusters` to see which versions are running and on which port. Either put the new port on the `PGPORT` line and in the four connection strings in `.env`, or ask someone you trust to remove the old version.

**`connection refused`.** Postgres is not running. macOS: `brew services list`. Linux: `sudo systemctl status postgresql`. Docker: `docker ps`.

**`password authentication failed`.** The password in `.env` does not match the one set for that role. Set it again, and make sure you loaded `.env` again after editing it.

**A bot logs in without a password.** On macOS you skipped "turn on passwords" in step 2.

**`insert or update on table "messages" violates foreign key constraint "messages_link_fk"`.** The bot tried to message someone it may not. This is the wall working. Do not add a link just to silence it.

**`permission denied for table ...`.** Usually correct: the role tried something it may not do (a chief reading `shared_records`, a specialist changing an amount, anyone deleting). If you think it should be allowed, read `db/002_roles.sql` first.

**`illegal status transition`.** Something tried to move a message backwards or skip a step. Messages only go queued, claimed, acked; only `hb.requeue_stale` run as `hb_owner` may move claimed back to queued.

**`only side ... may change the description of shared record ...`.** A specialist tried to edit the description of a row the other side created. This is the ledger wall working.

**`REFUSING TO RUN: this server already has hb roles`.** The tests found the real roles. Run them on a throwaway server instead.

**`claim: p_n must be between 1 and 1000`.** The bot asked for zero or too many messages.

**A message never gets answered.** Check the recipient is polling. As the setup login, look for old claimed messages: `SELECT id, to_slug, claimed_at FROM hb.messages WHERE status = 'claimed' ORDER BY claimed_at;`. Ask that bot to finish them. If it cannot, put them back in the queue (next item).

**Put stuck messages back in the queue.** Open `psql` with `.env` loaded, then run these two lines inside it. The first switches to the owner role; the second moves every message claimed more than an hour ago back to queued and prints how many:

~~~sql
SET ROLE hb_owner;
~~~

~~~sql
SELECT hb.requeue_stale(interval '1 hour');
~~~

Then type `\q` to leave. A bot cannot do this: the database refuses a requeue from any bot role, even one that tries to fake the setting the function uses.

**A wall test fails.** Do not use the database. Read the `FAIL` line, compare with `db/002_roles.sql`, and undo any change you made to the SQL.

**Rebuilding from scratch.** Back up, drop the `household_bots` database, create it again (step 2) and start at step 5. With Docker, create it again with `createdb --owner=hb_setup household_bots` instead of step 2.
