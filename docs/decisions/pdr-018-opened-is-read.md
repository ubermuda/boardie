# PDR-018: Opening the message about changes counts as reading it

- Status: Accepted. Replaces [PDR-014](archive/pdr-014-seen-per-account.md).
- Date: 2026-12-26
- Decided by: the owner. The details were chosen while building.

## Why it came up

A message tells what agents and scripts changed on a board while nobody looked at it. Only
its × cleared it. Reading it didn't, so it went on counting for hours, up to 267 changes.
Once it was cleared, there was no way to see them again.

## Decision

The server keeps what was seen, for the account and not for each device. This counts as seen
on all of them:

- What happens while any device has the board in front, and in use in the last five minutes.
- What was in the message, once it was opened and is then closed, or the board is left:
  for another board or page, for another tab, or for five minutes.
- Everything in the message when it is closed with the ×.

A message that nobody opens keeps counting. Another window in front of the board doesn't
count as leaving, because the two may be next to each other. What comes in then stays new.

"Recent changes" in the menu on the board name opens the same message with everything from the
last 7 days, and a line where reading stopped. Opening it counts as reading too.

What agents and scripts did is told, and on a shared board what other people did. What the
person did isn't, whichever device it was on. Each person has their own message.

## How devices agree

The device that has the board in front says so within half a second of a change. The others
wait a second and a half before they tell it. So the server doesn't have to know who is
looking: a device that goes to sleep or loses its connection simply says nothing, and the
next change is told.

## Turned down

- Clearing it with every visit to the board: a quick look on a phone would clear what nobody
  has read.
- Only the ×, as before.
- Remembering it in each browser: a phone told again what was already seen on the computer.
- Keeping on the server who is looking right now: that can go wrong when a device
  disappears, and with more than one server on the same database.

## What follows

- A board that an agent makes tells its changes when it is first opened.
- Events are kept for 7 days, and older changes are left out.
- Agents and scripts can read what wasn't seen, but only a person can mark it as seen.
  There is no MCP tool for it.
