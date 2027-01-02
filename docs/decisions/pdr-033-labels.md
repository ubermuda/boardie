# PDR-033: Cards can have labels, with a value if needed, and each name has a color

- Status: Accepted
- Date: 2027-01-01
- Decided by: the owner, who chose names with values, the tinted pills, where they show, and how a
  color is picked. The details were chosen while building.

## Why it came up

Labels were left out on purpose ([PDR-002](pdr-002-simple-first.md)). Every other board app has
them. Without them, people made a board for each kind of work, or wrote the kind in the title.

## Decision

- A label is a name, or a name and a value: `bug`, or `milestone:beta`. `bug` and `bug:frontend`
  are the same label, and the value is optional.
- A card has each name once. Another value replaces the one it had.
- The color belongs to the name, not to the value, and is the same for everyone on the board. A
  new name gets one that no other name has yet.
- Labels need no setup. Typing one on a card makes it, and it is gone once no card has it. Cards
  in the archive count, so that restoring one never brings back a label without its color.
- A new name or value changes all cards of the board. One that is taken is an error, and two
  labels are never merged by accident. Capitals make no difference: `Bug` and `bug` are the same.
- Each board says whether labels show under the title, above it, or not at all.
- Whoever can change cards can also change names and colors.
- A card that goes to another board keeps its labels. That board's color counts for a name it
  already has.

## Turned down

- Custom fields. A name with a value does what most of them are for, without anything to set up.
- A color for each value: with many values, a color would no longer say which name it is.
- Groups of boards as a feature of their own. Labels can do that, with views ([PDR-035](pdr-035-views.md)).

## Left for later

- Several values for one name, such as `bug:frontend+backend`. A value can't have a `+`, so that
  this stays possible.
- Making values before a card has them.
- Filters, which came the day after ([PDR-034](pdr-034-filters.md)).
- Labels on "For you" and in the menu of a card on the board.

## What follows

- Agents and scripts have the same rules, over the API, MCP, and the command line. Where labels show is
  only in the web app and the API, because it changes only what people see.
