# Brief templates

One file per bot. Copy the text into that bot's instructions after replacing every placeholder.

| File | Bot |
|---|---|
| `chief-a.md` | Chief A, chief of staff for the first person |
| `chief-b.md` | Chief B, chief of staff for the second person |
| `specialist-a-money.md` | Specialist A, shared money |
| `specialist-b-money.md` | Specialist B, shared money |

## Placeholders

| Placeholder | Meaning |
|---|---|
| `{{HOUSEHOLD_NAME}}` | What you call the household |
| `{{HUMAN_A_NAME}}`, `{{HUMAN_B_NAME}}` | The two people |
| `{{CHIEF_A_NAME}}`, `{{CHIEF_B_NAME}}` | The chiefs of staff |
| `{{SPECIALIST_A_NAME}}`, `{{SPECIALIST_B_NAME}}` | The money specialists |
| `{{CURRENCY}}` | For example USD |
| `{{CONFIRM_LIMIT}}` | The amount above which a specialist asks first |

The briefs describe behaviour and use the real queue calls from `db/003_queue.sql` (`hb.send`, `hb.claim`, `hb.ack`). The walls are enforced by the database, so a bot that ignores its brief still cannot cross them. Keep the two sides' briefs matching in structure, and change both when you change one.
