# PDR-034: A board can be filtered, and its address has the filter

- Status: Accepted
- Date: 2027-01-02
- Decided by: the owner, who chose what several choices mean, the line under the bar, and where a
  filter is cleared. The rest was chosen while building.

## Why it came up

Filters were left out of the first version ([PDR-002](pdr-002-simple-first.md)). With labels on
cards ([PDR-033](pdr-033-labels.md)), people want to see only those with one of them.

## Decision

- A board can be filtered by label, by who a card is assigned to, and by what is late or due soon.
- Several of a kind mean any of them, and another kind narrows that down. Labels can also mean all
  of them. `bug` also finds `bug:frontend`.
- A filter is only for the person who set it. It is in the address of the board and nowhere on the
  server, so a reload, the way back, and a link that is sent to somebody all keep it. A label or
  a person that is gone finds nothing, and can still be taken out of the filter.
- *You* means whoever is looking, also in the address (`person=me`): a link to it shows everybody
  their own cards. Somebody's name, also one's own, always means that person.
- Older cards that a list hides are found too.
- Moving around, such as with J and K, only goes through the cards that show. A card that is moved
  goes right after the one above it, whatever is hidden in between.
- A new card gets the label and the person of the filter, where there is only one.

## Turned down

- One filter for everyone on the board: somebody else's cards would disappear while they work.
- What is picked in the *Filter* button itself, which has no room for more than one or two.

## Left for later

- Saved filters and views, which came right after ([PDR-035](pdr-035-views.md)).
- Cards without a label, such as everything but `beta`.
- Filters for agents and scripts. They can read a whole board, or a view of it, but the search of the API, MCP, and the
  command line doesn't know labels, people, or dates.

## What follows

- While a filter is on, the web app loads every card of the board, also those that a list hides.
