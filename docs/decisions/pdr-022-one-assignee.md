# PDR-022: A card is assigned to one person or agent

- Status: Accepted. Changes the list in [PDR-002](pdr-002-simple-first.md).
- Date: 2026-12-26
- Decided by: the owner. The details were chosen while building.

## Why it came up

With several people on a board, somebody has to be able to see who does what.

## Decision

- A card has one assignee, or none.
- That is somebody on the board, or one of your own agents or scripts. Only you can give
  cards to your agents, but everybody on the board sees which ones they have.
- Everybody who can change the board can assign its cards, also to themselves.
- Whoever is taken off the board, or leaves, no longer has cards there. The same goes for an
  agent that is disconnected. The history says so.

## Turned down

- Several people on one card, as in Trello: then nobody knows who does it.
- A reporter next to the assignee: the history already says who made the card.
- The number of a card in its list: next to a face it was too much, and the open card has it.

## What follows

- An assigned card moves nowhere and notifies nobody. Who was away is told with the other
  changes. Agents can wait for it with `boardie watch --only card.assigned`.
