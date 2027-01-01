# PDR-007: Boardie never updates itself

- Status: Accepted
- Date: 2026-12-24
- Decided by: the owner asked for the check, and for the daily one to show a message. The
  rest was proposed with it.

## Why it came up

People who host Boardie need to know when there is a new version.

## Decision

Settings has a "Check for updates" button, which shows what is new and how to update. The
app never installs anything. No separate reason for that was written down.

It can also look once a day. That is off by default, because many people who host their own
apps don't like them to contact the internet on their own.

The server asks GitHub, not the browser, and the request doesn't say which version is
running.

## What follows

- This is the only request to the outside that Boardie can repeat on its own, and only when
  asked for or turned on. No usage data is sent.
- "See what's new", after an update, makes the same request when the notes aren't known yet.
  Anybody who signs in can click it, so GitHub is asked at most once a minute. Asking for the
  notes of one version would be simpler, but would tell GitHub which one is running. So when
  a newer release is already out, there are no notes to show.
- Agents and scripts can't look for updates.
