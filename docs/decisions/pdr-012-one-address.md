# PDR-012: A card's address is its board's address with the number added

- Status: Accepted. Changes the addresses in [PDR-010](pdr-010-short-codes.md).
- Date: 2026-12-25
- Decided by: the owner found the problem. The addresses were proposed as the answer.

## Why it came up

Boards were at `/b/HOME` and cards at `/c/HOME-42`. To go from a board to one of its cards
by typing, `/b` had to be changed to `/c`. The owner expected to just add `-42`.

## Decision

`/b/HOME` is a board and `/b/HOME-42` is a card. There are no other addresses for them:
links with `/c/` or a long ID stop working (see
[ADR-008](adr-008-no-legacy-behavior.md)).

## Turned down

- Keeping `/c/` links as well: the owner didn't want old behavior to pile up.

## What follows

The code of a board never has a hyphen and the code of a card always has one, so an address
can't mean both. A test holds on to that.
