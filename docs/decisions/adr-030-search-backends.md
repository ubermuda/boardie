# ADR-030: What searches the cards can be replaced

- Status: Accepted
- Date: 2027-01-01
- Decided by: the owner, who wants to be able to add a search index later, maybe an external
  one, with features that depend on it, and the fastest results for now. The details were chosen
  while building.

## Why it came up

The app got a search, which asks for each letter that somebody types. Finding cards reads all
texts on the boards somebody sees, in the database. That is simple and always right, but the
time it takes grows with the text.

## Decision

- `server/src/search.zig` is the only way to find cards. Behind it is a backend, and the first
  one is that scan. A backend answers with IDs in an order, and the text that says why each was
  found.
- The module then reads those cards from the database, only on boards that the person sees. So
  an index that is late or wrong can leave a card out, but never shows one to somebody who
  may not see it.
- A backend says what it can do. The API refuses what it can't, and leaves it out of answers.
  Apps only offer what an answer has: without `archived` in it, there is no line for the archive.
- The scan first picks the cards and then reads their texts. SQLite uses a function of ours that
  compares 32 characters at once. On PostgreSQL, compiling queries (`jit`) is off, because it
  took 10 times as long as the search.

With 2,000 cards of about 2 KB each, a search takes about 14 ms on SQLite and 34 ms on
PostgreSQL. It was 50 and 63 ms before.

## Turned down

- The index in SQLite (FTS5) and in PostgreSQL, for now: a migration, more to write for each
  change, and two that find different things. Not needed at this speed.
- Loading all texts into the browser: too much to download, and everybody would keep a copy.

## What follows

- A new backend that keeps a copy has to follow every change of a card, including moving it to
  another board, which gives it another number.
- A backend has to find parts of words, or say in its features that it doesn't.
