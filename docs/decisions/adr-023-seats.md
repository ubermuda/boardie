# ADR-023: Only a hosted beta has seats, and invites for everybody

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner decided on one exact count that anybody can see live, that an invite takes a
  seat when it is sent, that each person can invite one other, that adding seats has to be easy,
  and that this stays in Boardie, apart from what isn't only for the beta. The rest was chosen
  while building.

## Why it came up

The hosted version starts with a limited number of people, see
[ADR-019](adr-019-several-teams.md).

## What is for the beta, and what isn't

| Only for a hosted beta | For any server |
| --- | --- |
| The number of seats, `boardie seats`, how many are left | Several teams, kept apart ([ADR-019](adr-019-several-teams.md)) |
| Invites for everybody (`BOARDIE_BETA_INVITES_EACH`) | Limits on what a team stores ([ADR-020](adr-020-limits-per-team.md)) |
| The waiting list ([ADR-024](adr-024-emailed-invites.md)) | Invites by email, and terms of use ([ADR-024](adr-024-emailed-invites.md)) |
| | Confirmed email addresses ([ADR-022](adr-022-confirmed-addresses.md)) |
| | How many people can be on a board (`BOARDIE_BOARD_PEOPLE`, [PDR-021](pdr-021-several-people.md)) |

The rules for the beta are in `internal/beta`. What it needs elsewhere is in files called
`beta`: in `internal/api`, `internal/postgres`, `internal/sqlite`, `cmd/boardie`, and `web/src`.
The rest of Boardie only knows that something may have a say in who comes in (`access.Door`),
and who invited somebody.

## Decision

- **Whoever can sign in has a seat, and so does every invite that still works**, in any team.
  They are counted when it is needed, and not added up, so the count can't get out of step when
  somebody is removed or an invite runs out.
- **An invite takes its seat when it is made**, and has it for the 7 days that the link works.
  So nobody gets an invite that they can't use. Without a seat left, nobody can be invited.
  After the 7 days, a new link for the same person needs a seat again.
- **Inviting waits for a lock that all teams share**, and counts after it. Two people can't take
  the last seat, also with several servers on one database. It is the lock of an events stream
  that belongs to nobody, so there is no second kind of lock. Coming in needs no lock: a seat is
  kept for a minute after an invite ran out, for whoever is using it at that moment.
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
- Taking a seat only when somebody comes in: unused links wouldn't hold any, and the owner
  chose that first. But then somebody can get an invite, and find that there is no seat.
- A setting for the number of seats: it needs a restart.
- A number of people for each team: the owner decided that whoever was invited can invite
  somebody too, so a team can grow until there are no seats left.

## What follows

- An unused invite holds a seat for up to 7 days, unless whoever sent it takes it back.
- Those who watch see up to 30 seconds late that an invite ran out, because nothing happens then.
- With SQLite, a server doesn't hear of a change by `boardie seats` at once, because that is
  another program. Those who watch see it within 30 seconds.
