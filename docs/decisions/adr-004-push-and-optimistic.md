# ADR-004: The server pushes, and changes show at once

- Status: Accepted
- Date: 2026-12-23
- Decided by: the owner

## Why it came up

Everything should feel ultra fast, and a board changes while someone looks at it, because
agents work on it too.

## Decision

- A change shows before the server has answered, and is undone with a message if saving
  fails (optimistic UI).
- The server pushes changes to open boards. Nothing polls.
- A board opens in under 250 ms. The first proposal was a second, which the owner found
  too slow.
- When two people or agents change the same text, the last save wins.

## Turned down

- Reloading to see changes: a board that is open would be out of date.
- Working offline and syncing later: much harder to build well.

## What follows

- Every new action needs a way back for when saving fails.
- The checks fail when the server answers too slowly or the download gets too big.
