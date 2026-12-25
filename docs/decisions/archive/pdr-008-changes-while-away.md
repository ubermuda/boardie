# PDR-008: A message tells what changed while away

- Status: Replaced by [PDR-014](../pdr-014-seen-per-account.md)
- Date: 2026-12-24
- Decided by: the owner. The details were chosen while building.

## Why it came up

Agents change a board while the person is doing something else.

## Decision

A message tells what changed on a board since it was last looked at. It starts to gather
when the window isn't in front any more, or after five minutes of nothing. It shows with
the first change, not when the person comes back, and stays until it is closed.

What was last seen is kept in each browser, so a phone and a computer each tell what the
other did. What was done in the same browser is left out, and so is what isn't worth
telling, such as another place in the same list.

## Turned down

- Showing it when the person comes back: this was the first plan. The owner wanted it as
  soon as there is something to tell.

## What follows

- The first time a browser opens a board, it has nothing to tell.
- Events are kept for 7 days, and older changes are left out.
- There is no MCP tool for this, because agents are not away.
