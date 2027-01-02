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
- A backend can also filter by what a board can be filtered by ([PDR-034](pdr-034-filters.md)). The
  database only finds the words. `server/src/views.zig` then says which of those cards fit, so that
  a filter means the same in search, in a view, and in a count. Capitals make no difference here,
  because two boards can write the same label in two ways.
- An answer can say how many cards there are of each kind: with the same board, labels, person, and
  date. An app adds them up for any filter, without asking again for each one that somebody tries.
- A filter with words asks the backend which cards of a board have them, because the web app doesn't have all
  texts of a board. It shows the cards that have them in the title until the answer is there.
- Late and soon depend on the day, which whoever asks can give, because the server doesn't know
  their time zone. Soon is as many days ahead as the board of the card says.
- The scan first picks the cards and then reads their texts. SQLite uses a function of ours that
  compares 32 characters at once. On PostgreSQL, compiling queries (`jit`) is off, because it
  took 10 times as long as the search.

With 2,000 cards of about 2 KB each, a search takes about 14 ms on SQLite and 34 ms on
PostgreSQL. It was 50 and 63 ms before. Filters and counts add about 2 ms to that, and with 10,000
cards a search with both takes 40 to 60 ms on SQLite.

## Turned down

- The index in SQLite (FTS5) and in PostgreSQL, for now: a migration, more to write for each
  change, and two that find different things. Not needed at this speed.
- Loading all texts into the browser: too much to download, and everybody would keep a copy.

## What follows

- A new backend that keeps a copy has to follow every change of a card, including moving it to
  another board, which gives it another number.
- A backend has to find parts of words, or say in its features that it doesn't.
