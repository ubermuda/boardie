# ADR-024: A paused team is nobody, until it is resumed

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner chose that a team can be paused, what its people see, and that nothing
  is deleted. The rest was chosen while building.

## Why it came up

With several teams on one server ([ADR-019](adr-019-several-teams.md)), whoever runs it has to
be able to stop one that harms the others, without deleting anything before they have talked.

## Decision

- **For the rest of Boardie, somebody on a paused team is nobody.** Their request has no actor,
  only a note that their team is paused. So whatever is added later is closed to them, unless it
  is open to everybody.
- **They can still sign in and out.** The page then says that the team is paused, with a message
  from whoever did it.
- **They can still download their data** ([PDR-029](pdr-029-leaving.md)). It is the only call that
  finds out who they are.
- **Agents and scripts are told that their access is paused**, as when a person pauses one. They
  keep their key, so they go on by themselves later.
- Live updates that are open end at once. With SQLite they can stay open for 30 seconds,
  because the command is another program than the server.
- It is a table with a row for each paused team, because almost every team has none.
- It is for any server with several teams, not only for a hosted beta. `boardie pause-team`
  does it, and nothing in the app or the API can.
- Seats, storage, and invites stay as they are.

## Turned down

- Ending all sessions: people would only see that they are signed out, and could sign in again.
- Read-only access: a team is also paused for what it shows, and its agents could still ask for
  a lot.

## What follows

- An invite and a link for a new password still work. Whoever uses one sees only that the team
  is paused.
- Each request asks the database for one more row, only with several teams.
- `TestPausedTeams` calls the whole API as somebody on a paused team, so a new call is tried too.
