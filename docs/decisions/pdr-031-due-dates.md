# PDR-031: A card can have a due date, and a board says what its cards show

- Status: Accepted
- Date: 2027-01-01
- Decided by: the owner, who chose when a date shows, how it reads, what "soon" is set by, and
  that icons can be hidden and put in another order. The details were chosen while building.

## Why it came up

Due dates were left out on purpose ([PDR-002](pdr-002-simple-first.md)). Every other board app
has them, and cards had started to get them in their titles. They also make a board busier, and
with icons for a description, steps, comments, and files, cards were crowded already.

## Decision

- A card has one due date, a day without a time. It is late from the day after, by the clock of
  whoever is looking.
- On a board a date shows only when it is late or soon. Each board says what soon is, a week
  unless somebody changes it. An open card always shows its date.
- Each board says which icons its cards show, and in which order. It is the same for everyone on
  the board. Descriptions and attachments don't show until somebody turns them on.
- A card in a list that means done is never late.
- "For you" can be in the order of the dates. It also has cards with a date that nobody has, on
  the boards that a person can open. Somebody on their own has nobody to assign cards to, and
  would otherwise never see those dates there.

## Turned down

- A time, a start date, and dates for items of a checklist: more to fill in, and few need it.
- Reminders. Boardie doesn't send notifications.
- Moving a card when its date comes near. Its place on the board is somebody's choice.
- Showing every date on the board: most of them don't matter yet.
- What cards show as a choice of each person: then two people who talk about a board see
  different ones.
- The two settings of a board in MCP and on the command line. They change only what people see.

## What follows

- After the update, cards no longer show that they have a description or attachments, until
  somebody turns those icons on for the board.
- What `GET /cards/assigned` answers for a person can have cards without an assignee.
- The server doesn't know what is late, because it doesn't know the day where somebody is. Apps
  work it out from `due`.
