# PDR-005: No account needed on a local network

- Status: Replaced by [PDR-013](../pdr-013-no-sign-in-is-a-choice.md)
- Date: 2026-12-24
- Decided by: the owner. When it is offered was chosen while building.

## Why it came up

The owner asked for it while trying the first-time setup. Before that, setup always made an
account, and signing in at home could only be turned off.

## Decision

On a local network, the first-time setup can skip the account. The install is then open to
everyone on that network, settings included, and closed to everyone else. Whether local
visits have to sign in is a setting, and visits from outside always have to.

The skip is only offered when the app is sure that the visit is local. When Docker hides
where a visit comes from, as on a Mac, setup explains the `BOARDIE_ONLY_LOCAL` setting
instead.

## Turned down

- Treating visits as local when Docker hides where they come from: they could come from
  outside.

## What follows

- Without a password or an OpenID Connect provider, the local network can't be set to ask
  for sign-in, because nobody could get in.
- Agents and scripts need a key or approval at home too, so that their changes have the
  right name.
