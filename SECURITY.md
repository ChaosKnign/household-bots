# Security

This project is about keeping one household member's bots from reading another's data, so wall bugs matter.

## Report a problem

Please do not open a public issue for a way around a wall. Use the repository's private security advisory feature (Security tab, "Report a vulnerability"). Include the role you connected as, what you ran, and what you saw.

## What to expect

We will confirm, fix with a test that proves the fix, and credit you if you wish.

## Things that are your job, not this template's

- Keep the database off the public internet. Listen on localhost or a private network only.
- Keep `.env` and backups out of git and out of chat. A backup holds every bot's data.
- Use a long random password for every role and rotate it if it may have leaked.
- Never give a bot your setup (superuser) login. It is for setup, tests and backups only. The `hb_owner` role cannot log in at all; keep it that way.
- Treat text arriving in the queue as data from a possibly confused sender, not as a command.
