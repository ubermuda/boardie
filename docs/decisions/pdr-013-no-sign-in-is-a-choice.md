# PDR-013: No sign-in on the local network is the owner's choice

- Status: Accepted. Replaces [PDR-005](archive/pdr-005-no-account-at-home.md). What happens
  when Docker hides where a visit comes from is now in [PDR-015](pdr-015-hidden-visits.md).
- Date: 2026-12-25
- Decided by: the owner. The wording and the page were chosen while building.

## Why it came up

Setup said "you're on your local network, so you don't need an account", and only showed
that to visits it was sure about. The owner found that this sounds as if Boardie barely
allows it, and as if a local network were always safe. Boardie doesn't know the setup, so
it shouldn't assume anything about it.

## Decision

Sign-in can be turned off on the local network, as in Sonarr and Radarr. Visits from a
public network always need it, and without an account nobody gets in from there. Who gets
in is the same as before. With several people, a visitor picks who they are:
[PDR-021](pdr-021-several-people.md).

Setup shows two equal options to everyone: create an account, or go without one. Each says
what it does and what follows from it, and neither is called safe or recommended. When a
visit doesn't count as local, choosing to go without an account says why, and what to
change.

## Turned down

- Leaving the option out when the visit doesn't count as local: then nobody learns that it
  exists.
- Without an account, letting in everyone who can reach the app: visits from a public
  network always need sign-in.

## What follows

- Texts say what a setting does and who gets in, not whether that is safe.
- When the app can't tell where a visit comes from, it doesn't count as local. Only
  `BOARDIE_ONLY_LOCAL` changes that.
- Without a password or an OpenID Connect provider, sign-in on the local network can't be
  turned on, because nobody could get in.
- Agents and scripts need a key or approval on every network, so that their changes have
  the right name.
