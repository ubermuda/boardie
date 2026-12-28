# ADR-023: A server with several teams can have a number of seats

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner decided on one exact count that anybody can see live, that no seat is
  kept for an invite, that each person can invite one other, and that adding seats has to be
  easy. The rest was chosen while building.

## Why it came up

The hosted version starts with a limited number of people, see
[ADR-019](adr-019-several-teams.md).

## Decision

- **Whoever can sign in has a seat**, in any team. It is counted when it is needed, and not
  added up, so it can't get out of step when somebody is removed.
- **An invite keeps no seat.** Without one left, making an invite fails, and so does coming in
  with one that was sent before.
- **Coming in waits for a lock that all teams share**, and counts again after it. Two people
  can't get the last seat, also with several servers on one database. It is the lock of an
  events stream that belongs to nobody, so there is no second kind of lock.
- The number is in the database and not a setting, because `boardie seats +50` then works at
  once, without a restart.
- `BOARDIE_TEAM_PEOPLE` limits each team. With 2, the owner of a team can invite one person.
  Those who are invited count here, or an owner could send any number of links.
- **The count is public**, with an address that pushes each change. It says nothing about
  anybody. The server counts once for all who watch, and only while somebody does. At most
  1,000 can watch at once, and 20 from one address.
- Without teams nothing changes.

## Turned down

- Keeping a seat for each invite: the owner decided against it. Unused links would block seats
  for a week.
- A setting for the number of seats: it needs a restart.
- Letting everybody invite, also those who were invited: a team would then have no end, and
  only its owner can invite people today.

## What follows

- Somebody can be invited, and find that there is no spot when they open the link.
- With SQLite, a server doesn't hear of a change by `boardie seats` at once, because that is
  another program. Those who watch see it within 30 seconds.
