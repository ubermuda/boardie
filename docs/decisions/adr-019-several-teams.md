# ADR-019: Several teams can share a server and its database, off by default

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner chose one shared server and database for all teams. The details were
  chosen while building.

## Why it came up

A hosted version needs more than one team. An install had one owner, and everybody on it could
see the names of all others.

## Decision

- `BOARDIE_TEAMS=true` lets one server hold several teams. Without it nothing changes.
- **A team is its owner.** Boards, codes, and events already had an `owner_id`, and so did
  people. No table was added. What was missing is that people are only found through the owner
  of whoever asks.
- **An ID from a request goes to `PersonOf`**, which takes the owner too. `Person` finds
  anybody, so it is only for an ID from a session or an actor.
- **The install is nobody's.** There is no `account` row, so everybody signs in, on every
  network, and nobody who signs in can change the sign-in settings or see updates.
- **What is about the install isn't there**: setting it up, the local network, picking who you
  are, and new versions. The app doesn't show it, the API answers as for an address that doesn't
  exist, and the reference and `/agents.md` leave it out. All of that is in
  `internal/api/install.go`, so a new call about the install goes there. MCP never had any.
- **Something of another team doesn't exist.** The answer is the same as for an ID that
  nobody has.
- Teams are added on the server with `boardie add-team`. There is no sign-up.
- It is chosen with an empty database. The server doesn't start when the database was filled
  the other way, because that would mix people up or lock them out.

## Turned down

- A server and database for each team: safer by design, but every update, backup, and check
  then happens once for each team.
- Row-level security in PostgreSQL: a second wall, but SQLite has none, so the queries have to
  be right anyway.
- A table of teams with a name and settings: nothing needs one yet.

## What follows

- `TestTeamsCantReachEachOther` calls the whole API, and every MCP tool, with IDs of another
  team. It reads the lists of both, so it fails when a new one takes an ID it doesn't know.
- Somebody can be in one team only, because an email address finds one person. So it
  has to be confirmed first (ADR-022).
- The ID in front of the files is still shared by the whole server. Requests and memory have a
  share for each person (ADR-021).
