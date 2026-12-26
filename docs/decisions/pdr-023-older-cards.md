# PDR-023: A list can show only its last cards, and hides the older ones

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner. The details were chosen while building.

## Why it came up

A list such as Done only gets longer. Nobody reads the end of it, but it has to be
scrolled past, and agents that read the board get all of it.

## Decision

- Each list has a setting for how many cards show: the last 20, for example, or those of the
  last 7 days. It is the same for everyone on the board. Without it, all of them show.
- The older ones are hidden, not archived. A line above the cards says how many there are
  and shows them. That is only for the person who asks, until the page is loaded again.
- "Last" goes by when a card came into the list, not by its place there or by when it was
  changed. Moving it within the list changes nothing.
- The number next to the name of the list, and its card limit, still count every card.
- An agent that reads a whole board over MCP or with `boardie board show` gets what shows,
  and how many older cards there are. When it asks for a list by name, it gets all of it.
  The API always has every card.

## Turned down

- Archiving older cards after a while: then cards go away without anybody doing it, and
  bringing one back takes the archive.
- One setting for the whole board: only some lists grow forever.

## What follows

- Every card keeps the moment it came into its list. For cards from before this, it is taken
  from their history.
- The rule is in two places that have to agree: `internal/boards/recent.go` and
  `web/src/store.ts`.
