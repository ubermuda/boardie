# ADR-006: SQLite next to PostgreSQL

- Status: Accepted. Replaces [ADR-001](archive/adr-001-postgresql-only.md).
- Date: 2026-12-24
- Decided by: the owner, after seeing the measurements

## Why it came up

The owner wanted Boardie to use less memory, and to see how SQLite compares. Concurrency
had ruled it out before, so a trial version was tested with 8 agents writing at once.

It turned out not to be a problem. Boardie already saves changes one at a time, also with
PostgreSQL. SQLite had no errors, and handled about 1,160 requests a second, against
680 with PostgreSQL as it was.

| | PostgreSQL before | PostgreSQL with less memory | SQLite |
|---|---|---|---|
| Memory held, three pages open | 70 MB | 38 MB | 20 MB |
| Memory held after heavy use | 80 MB | 59 MB | 30 MB |
| Opening a board while 8 agents write | 16 ms | 9 ms | 9 ms |

These are medians from the trial, without the file cache.

## Decision

Cut the memory use of PostgreSQL, and support SQLite as a second database. PostgreSQL
stays the default. SQLite is for whoever wants one container, less memory, and no database
password.

## Turned down

- Only PostgreSQL, with the cuts: less work, and what was recommended. The owner chose to
  have both.
- Only SQLite: the least memory, but existing boards would have to move, and a hosted
  version would lose PostgreSQL.

## What follows

- Every feature works the same with both. Each migration and query is written twice, and
  both pass the same tests.
- `boardie copy` moves everything from one to the other, in either direction.
- With SQLite only one server can run, on a local disk.
