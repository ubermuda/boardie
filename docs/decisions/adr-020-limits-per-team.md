# ADR-020: A team can be limited in what it stores

- Status: Accepted
- Date: 2026-12-28
- Decided by: chosen while building. The hosted version needs it, see
  [ADR-019](adr-019-several-teams.md).

## Why it came up

Teams on one server share its disk. Without a limit, one of them can fill it for all.

## Decision

- Two settings, one for files and one for text, both off by default. They are the same for
  every team.
- **Everything that stays on the disk counts**: also the history of cards, earlier
  descriptions, and a fixed part for each thing, because a million empty comments take room too.
- **It is added up in memory, and measured only when that says it is full.** What was added
  is never less than what the database grew. Measuring all texts for each change would be too
  slow: 100 MB in half a million small pieces takes 0.1 to 0.2 seconds. A team that is full
  can ask again and again, so measuring takes 5% of the time at most.
- **The trash and the events don't count, and have a limit of their own**, as large as the
  other one. A team can't empty them, so it couldn't make room. When there is too much, the
  oldest go before their time.
- When the text is full, archiving, deleting, and taking somebody off a board still work.
  Everything else on boards is refused, also moving a card, because each change adds to the
  history.
- The key of a file has the owner in it, so files of a deleted card still belong to a team.

## Turned down

- A running total in the database: exact with several servers too, but one more thing that has
  to stay right in every change, deletion, and migration.
- Counting what is in the trash: deleting a file wouldn't make room for 30 days.
- A number of cards, boards, or files: easy to explain, but one card can hold 100 MB.

## What follows

- With several servers on one PostgreSQL, each knows only what it added itself since it last
  measured, so a team can get past the limit by as much as it adds through the others.
- A team that removes a lot of files keeps them for less than 30 days. An older backup of the
  database can miss those.
- Nobody sees how full their team is until something is refused.
