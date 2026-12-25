# PDR-015: The owner can count visits that Docker hides as local

- Status: Accepted. Adds to [PDR-013](pdr-013-no-sign-in-is-a-choice.md).
- Date: 2026-12-25
- Decided by: the owner

## Why it came up

Docker Desktop makes every visit look as if it came from Docker itself. Going without
sign-in then took a change in `.env` and a restart, so on a Mac it wasn't much of a choice.

## Decision

Setup offers it there too. It says that every visit Docker hides then counts as local, and
that this includes people on a public network if they can reach the app. With an account, the
option "No sign-in" says so itself. The choice is saved with the account, and Settings has
a switch for it.

It is off until somebody turns it on. An update never does.

## Turned down

- Only the setting in `.env`: harder to turn on by mistake, but not an open choice.
- Always counting those visits as local, as Sonarr and Radarr do: nothing would say so,
  and an update would open installs that have sign-in turned off.

## What follows

- Only a hidden address is accepted this way. An unlisted proxy, another host name, and
  a public address still don't count as local, and other websites still can't use the
  browser's place on the network.
- `BOARDIE_ONLY_LOCAL` stays, because installs without an account can depend on it to get
  in.
- Without a way to sign in, the switch can't be turned off, because that could lock
  everyone out.
