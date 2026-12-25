# ADR-008: No code for how earlier versions worked

- Status: Accepted
- Date: 2026-12-25
- Decided by: the owner. The exceptions were chosen while building.

## Why it came up

Card links changed (see [PDR-012](pdr-012-one-address.md)), and the plan was to keep the
old ones working.

## Decision

The old way goes when something replaces it: no redirects, no fallbacks, no second way to
do the same. The owner doesn't want to fill the app with things that no longer make sense.

Two things stay:

- Database migrations, because an update never loses data.
- What keeps connected agents working through an update (see
  [ADR-007](adr-007-loose-mcp-answers.md)).

## Turned down

- Keeping old links as redirects: every change would leave some code behind for good.

## What follows

An update can break bookmarks, scripts, and older command line tools. The pull request
lists what stops working, for the release notes.
