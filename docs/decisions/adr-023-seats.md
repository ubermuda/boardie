# ADR-023: Only a hosted beta has seats, and invites for everybody

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner decided on one exact count that anybody can see live, that no seat is
  kept for an invite, that each person can invite one other, that adding seats has to be easy,
  and that this stays in Boardie, apart from what isn't only for the beta. The rest was chosen
  while building.

## Why it came up

The hosted version starts with a limited number of people, see
[ADR-019](adr-019-several-teams.md).

## What is for the beta, and what isn't

| Only for a hosted beta | For any server |
| --- | --- |
| The number of seats, `boardie seats`, how many are left, and the page without a spot | Several teams, kept apart ([ADR-019](adr-019-several-teams.md)) |
| Invites for everybody (`BOARDIE_BETA_INVITES_EACH`) | Limits on what a team stores ([ADR-020](adr-020-limits-per-team.md)) |
| | Confirmed email addresses ([ADR-022](adr-022-confirmed-addresses.md)) |
| | How many people can be on a board (`BOARDIE_BOARD_PEOPLE`, [PDR-021](pdr-021-several-people.md)) |

The rules for the beta are in `internal/beta`. What it needs elsewhere is in files called
`beta`: in `internal/api`, `internal/postgres`, `internal/sqlite`, `cmd/boardie`, and `web/src`.
The rest of Boardie only knows that something may have a say in who comes in (`access.Door`),
and who invited somebody.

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
- **With `BOARDIE_BETA_INVITES_EACH=1`, everybody can invite one person**, also those who were
  invited themselves. They come to the same team, because a team is its owner. An invite counts
  from when it is made, or somebody could send any number of links. When the person is removed,
  it can be used again. Whoever invited somebody can take that back until they come in. After
  that, only the owner can remove them.
- **The count is public**, with an address that pushes each change. It says nothing about
  anybody. The server counts once for all who watch, and only while somebody does. At most
  1,000 can watch at once, and 20 from one address.
- Without teams nothing changes.

## Turned down

- A plugin, as a separate program that Boardie asks before somebody comes in: measured with
  everything off, this code costs other installs no queries and no time. The plugin would be
  one more program that has to run before anybody can join.
- Keeping a seat for each invite: the owner decided against it. Unused links would block seats
  for a week.
- A setting for the number of seats: it needs a restart.
- A number of people for each team: the owner decided that whoever was invited can invite
  somebody too, so a team can grow until there are no seats left.

## What follows

- Somebody can be invited, and find that there is no spot when they open the link.
- With SQLite, a server doesn't hear of a change by `boardie seats` at once, because that is
  another program. Those who watch see it within 30 seconds.
