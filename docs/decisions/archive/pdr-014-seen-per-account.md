# PDR-014: What was seen is kept for the account

- Status: Replaced by [PDR-018](../pdr-018-opened-is-read.md). Replaces [PDR-008](pdr-008-changes-while-away.md).
- Date: 2026-12-25
- Decided by: the owner. The details were chosen while building.

## Why it came up

A message tells what changed on a board while nobody looked at it. Each browser remembered
for itself what it had seen, so a phone told again what was already seen on the computer.

## Decision

The server keeps what was seen, for the account and not for each device:

- What happens while any device has the board in front, and in use in the last five
  minutes, counts as seen on all of them.
- Closing the message closes it everywhere.
- Only what agents and scripts did is told. What the person did isn't, whichever device it
  was on.

As before, the message shows with the first change and stays until it is closed.

## How devices agree

The device that has the board in front says so within half a second of a change. The others
wait a second and a half before they tell it. So the server doesn't have to know who is
looking: a device that goes to sleep or loses its connection simply says nothing, and the
next change is told.

## Turned down

- Remembering it in each browser, as before.
- Keeping on the server who is looking right now: that can go wrong when a device
  disappears, and with more than one server on the same database.

## What follows

- A board that an agent makes tells its changes when it is first opened.
- Changes from before the update that brought this aren't told.
- Events are kept for 7 days, and older changes are left out.
- Agents and scripts can read what wasn't seen, but only a person can mark it as seen.
  There is no MCP tool for it.
