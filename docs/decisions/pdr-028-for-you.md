# PDR-028: "For you" has every card assigned to you, except in lists that mean done

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner, who chose the page by board out of three designs, and asked for a way to
  say that a list means done. The details were chosen while building.

## Why it came up

A card says who has it, but to find your own you had to open every board. Agents also assign
cards to people when they need an answer, and those have to be found.

## Decision

- "For you" shows what is assigned to you on all boards, grouped by board, with the list of each
  card and the newest comment. Nothing shows when you wrote that comment yourself, because then
  you aren't the one who has to answer.
- The card that was last assigned to you or commented on is first.
- What your agents and scripts have isn't there. It isn't waiting for you.
- Each list has a setting that its cards are done. They stay assigned, so that the board shows
  who did them, but "For you" only counts them in one line, which opens them.
- On a new board that setting is on for Done, unless the lists were named by whoever made the
  board. The update turned it on once for lists called "Done". After that, the name means nothing.
- Agents read the same setting, instead of going by the name of a list. They can ask for their
  own cards, and for those of the person who connected them.

## Turned down

- Taking lists that show only their last cards as done: a long list of ideas can do that too, and
  Done can show everything.
- Going by the name of a list: names are in every language, and people rename lists.
- Taking the assignee off a card that is done: then nobody sees who did it.
- One list per board next to each other, and one long list without boards: the owner saw both.
- Due dates, which cards didn't have then. [PDR-031](pdr-031-due-dates.md) added them.

## What follows

- Each card keeps when it was assigned. For cards from before this, that is taken from their
  history.
- The number in the bar has to be right on every page, so the web app always has these cards. It
  asks for them again only when something about one of them, or about a list or a board, changed.
- At most 500 cards show.
