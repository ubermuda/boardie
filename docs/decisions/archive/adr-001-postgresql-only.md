# ADR-001: PostgreSQL is the only database

- Status: Replaced by [ADR-006](../adr-006-sqlite-too.md)
- Date: 2026-12-23
- Decided by: the owner

## Why it came up

Boardie has to be easy to host and light. SQLite was proposed first: one container, a few
MB of memory, and one folder to back up.

## Decision

Only PostgreSQL, because SQLite "isn't great with concurrency", and several agents can
write at the same time. Adding another database has to stay easy, so all SQL sits behind
one layer.

## Turned down

- Only SQLite: the concern about concurrency. It wasn't measured then.
- Both from the start: every feature has to be built and tested twice.

## What follows

Whoever hosts Boardie runs a second container and keeps a database password.
