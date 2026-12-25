# PDR-010: Boards and cards have short codes

- Status: Accepted. The addresses were changed by [PDR-012](pdr-012-one-address.md).
- Date: 2026-12-24
- Decided by: the owner. The details were chosen while building.

## Why it came up

Boards and cards only had long IDs, which are hard to say to an agent or to write in a
commit.

## Decision

A board has a short code that the owner chooses, such as `HOME`. Its cards are `HOME-1`,
`HOME-2`, and so on, counted for each board, much like in Jira. A code works wherever an ID
does in the API, MCP, and the command line.

- The number of a deleted card isn't used again.
- When a code changes, the old one still leads to the board and its cards, and no other
  board can take it. Otherwise old notes and commits would point to the wrong card.
- Codes are unique for each owner, not for the whole server. On a hosted version, two
  people could then both have a `HOME` board.

## Turned down

- Addresses without a word in front, such as `/HOME`: a code could clash with a page of the
  app, such as `/settings`, and with every page added later.

## What follows

Only the server can give out a number, so a new card shows at once and gets its number a
moment later. Cards added to one board at the same time get theirs one after the other.
