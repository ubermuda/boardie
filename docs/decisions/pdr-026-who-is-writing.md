# PDR-026: Who is writing shows in the open card, and is never saved

- Status: Accepted. [PDR-037](pdr-037-who-is-working.md) adds a ring on the board for agents that work on a card.
- Date: 2026-12-26
- Decided by: the owner asked for it, and chose where it shows. How long signs last and how
  they travel was chosen while building.

## Why it came up

With several people on a board, two can answer the same comment or edit the same description.
An agent that reacts to a comment can take minutes, and nothing said that it had started.

## Decision

- An open card shows who writes a comment, edits the description, or thinks about an answer.
  It shows where the result will be. Agents and scripts say it themselves.
- Such a sign is not a change. It lives in the memory of the server, and is sent in the live
  updates as `working`, without a number. It isn't in the history, the message about what
  happened while away, or what `boardie watch` prints.
- It goes away by itself: 15 seconds after the last letters of a comment, 2 minutes after
  those of a description, and 5 minutes after an agent's call, or up to 30 if it asks for
  that. It also ends when its author adds the comment or changes the card.
- Everyone on the board sees it, except whoever shows it: their own live updates leave it out,
  also in another window or script with the same key. Only who can change a card can show one.
- `boardie watch --quiet` waits while a person writes on a card with changes that wait, so
  that an agent doesn't answer half of what they want to say.

## Turned down

- Dots on the cards of the board: they draw the eye to what isn't there yet. The owner wants
  them only in the open card.
- One line at the top of the card for everybody: it is far from where the result comes.
- Locking a description while somebody edits it: a forgotten window would keep everyone out.
  A line next to *Save* warns instead, and the other version stays in the history.
- Showing the text while it is written: nobody should read what somebody may still take back.
- Printing signs in `boardie watch`: agents would wake each other without a result.
- Sharing signs through the database: it would be written to all the time for something that
  is gone in seconds.

## What follows

- With several servers on one PostgreSQL, a sign only reaches who is connected to the same
  server. A restart forgets all signs, and people who go on writing show them again within
  10 seconds.
- Any other server for the same web app has to send `working` too, and send the ones there are
  after somebody connects.
