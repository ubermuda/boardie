# PDR-023: A list can show only its last cards, and hides the older ones

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner, also that older cards load only when somebody asks for them, and that
  Done has the setting on a new board. The details were chosen while building.

## Why it came up

A list such as Done only gets longer. Nobody reads the end of it, but it has to be
scrolled past, and agents that read the board get all of it. A board with all of its old
cards also opens a little slower every week.

## Decision

- Each list has a setting for how many cards show: the last 20, for example, or those of the
  last 7 days. It is the same for everyone on the board. Without it, all of them show.
- On a new board, Done shows its last 20 cards, unless the lists were named by whoever made
  the board. Boards from before this keep showing everything.
- The older ones are hidden, not archived. A line above the cards says how many there are
  and shows them. That is only for the person who asks, until the page is loaded again.
- The web app gets only the cards that show, and how many there are besides. The older ones
  come when somebody asks for them, 100 at a time, so a board opens as fast with 5,000 cards
  in Done as with 50.
- "Last" goes by when a card came into the list, not by its place there or by when it was
  changed. Moving it within the list changes nothing.
- The card limit still counts every card. The number next to the name of the list says how
  many show, out of all of them.
- An agent that reads a whole board over MCP or with `boardie board show` gets what shows,
  and how many older cards there are. When it asks for a list by name, it gets all of it.
  The API has every card, unless it is asked for the recent ones.

## Turned down

- Archiving older cards after a while: then cards go away without anybody doing it, and
  bringing one back takes the archive.
- One setting for the whole board: only some lists grow forever.

## What follows

- Every card keeps the moment it came into its list. For cards from before this, it is taken
  from their history.
- The rule is in two places that have to agree: `internal/boards/recent.go` and
  `web/src/store.ts`. The web app follows live events about cards it doesn't have, to keep
  the count right. When a recent card leaves, it asks for the next older one.
- A list without the setting still loads all of its cards.
