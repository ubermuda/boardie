# PDR-009: Each device remembers its collapsed lists

- Status: Accepted
- Date: 2026-12-24
- Decided by: the owner

## Why it came up

Collapsing a list was saved for the whole board, so expanding one on a phone expanded it on
the computer too. The two have very different room.

## Decision

Each device remembers its own collapsed lists. The first time it shows a list, that starts
as the board has it.

## Turned down

- Saving it for the whole board, as before.

## What follows

`collapsed` in the API and MCP only sets how a list starts, and changes nothing on a
device that has shown the list before.
