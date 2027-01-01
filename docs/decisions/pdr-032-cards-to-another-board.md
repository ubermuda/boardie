# PDR-032: Cards can go to another board, over the API, MCP, and the command line

- Status: Accepted
- Date: 2027-01-01
- Decided by: the owner, who wanted it without anything in the app for now, and confirmed what
  happens to a card. The command line and the events were chosen while building.

## Why it came up

Two boards about the same work couldn't become one, because a card could only move within its
board. A card has the code of its board, so a move has to change it, and the old code is in notes,
commits, and other cards.

## Decision

- The same calls that move a card take another board too, for up to 100 cards at once. Whoever
  moves them has to be able to change both boards.
- A card gets the next number of the board it goes to. Its old code leads to it for as long as
  the old board exists, also in the archive, and its old number isn't used again.
- Everything on the card comes along, with its history. Whoever is on the new board can read all
  of that.
- An assignee who isn't on the new board is taken off the card.
- It is an event on each board. Whoever is only on the board that a card left hears that it went to
  another board, and not to which.

## Turned down

- A place for it in the app. It is rare, and would make the menu of every card longer.
- Keeping the number: it can be taken on the new board.
- Moving archived cards. They have to be restored first, as for any other move.
- Taking a list of another board without naming that board: a wrong ID would move a card to where
  other people see it.

## What follows

Deleting a board also ends the old codes of cards that left it. After two boards became one,
archive the empty one instead. An old code isn't a redirect from an earlier version
([ADR-008](adr-008-no-legacy-behavior.md)): it is the same promise as for a board that gets
another code ([PDR-010](pdr-010-short-codes.md)).
