# PDR-036: Search and filters use the same words, and one can become the other

- Status: Accepted
- Date: 2027-01-02
- Decided by: the owner, for the operators, where they complete, and that a phone filters where it searches. The
  rest was in a design that the owner approved, or was chosen while building.

## Why it came up

Search ([ADR-030](adr-030-search-backends.md)) and filters ([PDR-034](pdr-034-filters.md)) came one after the
other, and both answer "which cards?". Search couldn't find the bugs of one person, and a filter couldn't
find a word. On a phone they were two buttons for almost the same.

## Decision

- Search finds cards on all boards, and a filter changes what one board shows. Both narrow down by label,
  person, due date, and words, which mean the same in both.
- In search, those are operators: `label:`, `assignee:`, `due:`, and `board:`. `@me` is short for `assignee:@me`.
  `assignee:me` isn't the same, because somebody can be called that.
- Search keeps nothing. "Show these cards" makes it the filter of a board, and that can be saved as a view.
- Words are a filter, and a view can have them. A card has all of them somewhere, in any order. There is one
  text for each filter, and not several that each are enough: nobody would expect that of words.
- A phone has one place for both, which opens with the filter of the board. Nothing changes on the board until
  somebody asks for it, because the board is behind it.
- Labels and people that have the same name on two boards are one in search.

## Turned down

- Saving a search next to views: two things that look the same.
- The filters of a phone behind tabs: they hide what is there.

## Left for later

- A menu for commands in the same window.
- A filter for what has no label or no date.

## What follows

- On a board, the server has to be asked for the words of a filter, and again after something changes.
- A board can have at most 20 views with words, because the list of boards says how many cards each view has.
