# PDR-020: A card keeps its last 100 earlier descriptions

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner

## Why it came up

Every change to a description kept the whole text from before it, forever. An agent that
keeps long notes on a card can change them hundreds of times. In a test, 1,100 changes to a
description of 190 KB made a database of 421 MB.

## Decision

Each card keeps its last 100 earlier descriptions. When there is one more, the text of the
oldest goes. Its line in the history stays, with who changed it and when.

The update to this version does the same with what is already there.

## Turned down

- Keeping everything, as before: the database only ever grows.

## What follows

- A description from more than 100 changes ago can't be brought back.
- The database file doesn't get smaller by itself. The space is used again for what comes
  next.
