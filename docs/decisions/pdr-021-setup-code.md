# PDR-021: Setting up from outside the local network needs a code from the server

- Status: Accepted. Adds to [PDR-013](pdr-013-no-sign-in-is-a-choice.md) and
  [PDR-015](pdr-015-hidden-visits.md).
- Date: 2026-12-26
- Decided by: the owner, that a code from the server's log is needed. The rest was chosen
  while building.

## Why it came up

A new install belongs to whoever sets it up first. On a server with a public address, that
should be the person who started it.

## Decision

A visit that counts as local sets up the app as before. Any other needs the code that the
server writes in its log. Only somebody with access to the server can read that.

This includes visits that Docker hides, also when they choose to go without an account.
Boardie can't tell the owner's own computer from a public network there. On a Mac, and on the
server itself, that means one more step. With `BOARDIE_ONLY_LOCAL`, hidden visits are local
and need no code.

The code is made at each start, isn't stored, and stops mattering once the app is set up.

## Turned down

- No code when the address in the browser is `localhost`: a visitor can claim any address.
- A setting in `.env` for the code: one more thing to fill in before the first start, also for
  those who don't need it.

## What follows

- A script that sets up an install through Docker has to read the code from the log, or use
  `BOARDIE_ONLY_LOCAL` when only that computer can reach the port.
