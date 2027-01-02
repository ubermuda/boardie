# PDR-035: A view is a filter with a name, the same for everyone on the board

- Status: Accepted
- Date: 2027-01-02
- Decided by: the owner, for what a view is, where views are, and how an open one looks. Its address,
  who can change it, and what happens when somebody else does were chosen while building.

## Why it came up

Saved filters were left for later in [PDR-034](pdr-034-filters.md), and so were groups of boards in
[PDR-033](pdr-033-labels.md). A part of a board, such as `milestone:beta`, should be as easy to open as
a board.

## Decision

- Saved filters and views are one thing, called a view. It belongs to one board, and everyone on
  the board sees the same views. A filter without a name stays each person's own.
- Views are listed under their board in the menu on the bird, in its tile on the page with all boards, and
  on top of the *Filter* menu.
- Whoever can change cards can make, change, order, and delete views, as with labels. Others can
  open a view and change its filter for themselves.
- A view has an address with its name, such as `/b/HOME/this-week`, and another one after it is
  renamed. Changes that aren't saved are in the address too, so a link has them.
- When somebody else changes a view that is open, it follows, unless it has changes of one's own.
  When somebody deletes it, its filter stays as a plain one, so the cards don't suddenly change.
- *Me* in a view means whoever looks at it. Late and soon follow each person's own day.
- A label that is renamed is renamed in views too. A label or a person that is gone finds nothing,
  and can be taken out.
- Agents and scripts can read, make, and change views, and read only the cards of one.

## Turned down

- Saved filters that only one person sees, next to views: two things that look the same, and a
  name that others can't find.
- Showing the filter all the time while a view is open. The name says enough, and the line with the
  filter comes once it differs from the view.
- Keeping the old address after a view is renamed. It would keep the name taken for a new view.

## Left for later

- Views over several boards.
- A view that somebody starts with each time.

## What follows

- The server now knows what a filter means too, for the number of cards in a view and for agents.
  `server/src/views.zig` and `web/src/filters.ts` have to agree.
- Without the day it is for a person, the server counts late and soon in UTC, because it doesn't know
  their time zone. The web app counts for itself.
- The filter is kept as JSON. A new kind of filter is a new field in it, and needs no migration.
