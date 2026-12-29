# CLAUDE.md

Boardie: a small, fast, self-hosted kanban board for a few people and their agents.
Zig server, TypeScript web app, PostgreSQL or SQLite, AGPL. After 0.24.0, new server
features go only in Zig. The server runs in Docker on every system. The Go server
remains to record saved answers, and `scripts/check` still tests it. The CLI, demo,
and beta admin program stay in Go. See `docs/server.md`.

- `docs/decisions` has a short record for each choice that the code can't explain. Look
  through the list in its `README.md` before changing how something works. What the owner
  decided needs their yes to change.
- Write a new record, in the same pull request, when another option was seriously
  considered, something is left out on purpose, or the reason isn't visible in the code.
  Most features don't need one. The `README.md` there says how.
- Read `DESIGN.md` before changing anything people see, and add new design decisions
  there. What a feature does isn't design.

## Git

Work on a branch and open a pull request to `main`. Run `just check` first. The
GitHub workflow (`.github/workflows/check.yml`) adds Zig checks and tests every
supported PostgreSQL version and SQLite. All must pass before a merge. The title of a pull request
becomes a line in the release notes, so write it for the people who use the app.

`docs/releasing.md` explains how a version is published. Only the owner decides
when, and with which number: never create a version tag on your own.

## Commands

While working, select parts with `just check web code` (includes the demo), `just check server` (PostgreSQL),
`just check sqlite`, or `just check speed`. Go embeds the web app, so each
selection builds it once. Run `just check` before opening the pull request.

Only Docker, Node, and `just` are needed. Go runs in a container through `scripts/go`.
`just` lists every command.

After changing the Dockerfile, a compose file, a migration, or the backup
scripts, also run `just check-install`. To try another PostgreSQL version:
`BOARDIE_TEST_POSTGRES=postgres:15-alpine just test`. The oldest and newest
supported versions are 15 and 19. Tests that start a whole server use PostgreSQL, or
SQLite with `BOARDIE_TEST_DATABASE=sqlite just test ./internal/app`.

`just load` puts a server under load, Go or Zig (`load/README.md`). Run `just load short
--against last` after a change to how requests, live updates, or files are handled.

`just fuzz` sends random and broken input to a server, Go or Zig, and `just fuzz-code` to
the functions that read text (`fuzz/README.md`). Run them after a change to what the server
accepts: they read the API and the MCP tools themselves, so new ones are included.

## How the retained Go programs are built

- `internal/core`: IDs, errors, actors, events, and the interfaces modules share.
- `internal/boards`, `attachments`, `access`, `live`, `updates`: the modules. Each
  holds its own rules and defines the store it needs. They don't import the database,
  the API, or MCP, and use each other only through public functions and events.
- `internal/postgres` and `internal/sqlite`: the only places with SQL. Every migration
  and query exists in both. Edit `migrations/` and `queries/`, then run `just generate`.
- `internal/database`: picks one of them, and copies everything from one to the other. A
  new table goes in the list in `copy.go`, except `install` (ADR-012). Its test fails when the two differ in tables
  or columns.
- `internal/beta`: what only a hosted beta needs (ADR-023). Its parts elsewhere are in files
  called `beta`, and nothing of it goes in the rest.
- `internal/admin`, `cmd/admin`: the page for whoever runs the hosted beta, a program of its own
  that isn't in the image (ADR-026).
- `internal/limits`: how much a team may store (ADR-020).
- `internal/storetest`: what any database must pass.
- `internal/api`, `internal/mcpserver`: thin layers over the modules. A new
  feature goes in the module first, then gets one API operation and one MCP tool. The
  other places are listed below.
- `internal/web`: serves the built web app from `web/`.
- `demo`: a separate program for the public demo, not part of the app (ADR-009).

Every change goes through a module's `write`: the change, its card history, and one
event are saved in one transaction. Live updates are those events.

## Where a new feature has to go

Go through this list for every feature. Not everything belongs everywhere, but leaving
a place out is a choice: say which and why in the pull request.

- **Web** (`web/src`): computer and phone, where there is no hover or right click. Also
  the keyboard and its list of shortcuts (`shortcuts.tsx`), light and dark, and the loading,
  success, and offline states in `DESIGN.md`.
- **API**: add the operation to Zig's route table and edit `web/openapi.json` by hand.
  Run `scripts/servers scripts/check-zig.mjs own` for route coverage and `npm run types` in `web/`.
- **MCP** (the Zig server's `mcp.zig`): the tool, what it answers, and the descriptions that
  agents read.
- **Command line** (`internal/cli`): the command, its help, and `--json`.
- **Guides for agents**: `/agents.md` (`internal/api/agents.md`), the skill
  (`skills/boardie/SKILL.md`), and `docs/agents.md`.
- **Live updates and what is told**: the event, the card history, and the message about
  what changed while someone was away (`tell` in `server/src/boards.zig`). What agents
  do is told until a device of the person has seen it (`activity.seen`, PDR-018).
- **Archive, restore, and delete**: what happens to it there.
- **Existing installs**: a migration that keeps all data in both databases
  (`internal/postgres/migrations` and `internal/sqlite/migrations`), tried on an install
  of the last release that has data in it. `scripts/backup` and `scripts/restore` have to
  include anything kept outside the database.
- **What it replaces**: the old way goes, also in the API, MCP, and command line (see
  Rules). List what stops working in the pull request, for the release notes. An agent
  that connected over MCP before the update keeps working.
- **Settings**: a new one goes in `server/src/config.zig`, both compose files, `.env.example`, and
  the table in `docs/install.md`.
- **Docs**: a record in `docs/decisions` if the reason isn't obvious, `DESIGN.md` for how
  it looks, and `README.md`, `docs/install.md`, and `docs/cli.md` where they mention it.
- **Tests and speed**: Zig module tests and `server/tests/` for the server,
  `internal/app` for shared behavior and the command line, `web/src/*.test.ts`, and `cmd/boardie/speed_test.go` for
  anything that runs when a board or card opens or changes.

## Rules

- Don't keep code only to support how an earlier version behaved: no redirects, no
  fallbacks, no second way to do the same. Two things are not that and stay: database
  migrations, because an update never loses data, and what keeps connected agents
  working through an update.
- Never poll. The server pushes, the web app listens.
- Optimistic UI: a change shows at once, and is undone with a message if saving fails.
- The first download of the web app stays as small as possible: under 70 KB compressed.
  What it loads after that stays under 60 KB (ADR-027). Lower the first limit when that download
  shrinks. Only the owner raises these limits.
- Nothing loads from other servers unless the owner of an install sets one up, such as a
  CDN for the files (ADR-015), and no usage data is sent. The server can make three other
  kinds of requests. The check for updates (`server/src/updates.zig`) runs only
  when asked for or turned on, and says nothing about the install. Getting somebody's
  Gravatar (`server/src/gravatar.zig`) runs only when that person asks, each time (PDR-024).
  Getting the title of a page (`server/src/outside/titles.zig`) runs when somebody adds a link to it, and
  never reaches a private network unless the owner of the install allows that (PDR-027).
- The interface says "agents and scripts" and "key", never identity, token, or account
  for them.
- Board and card titles never appear in pages served without signing in.
- No end-to-end browser tests for now.
- `cmd/boardie/speed_test.go` fails when an answer takes over 50 ms with 1,000
  cards, or the server uses over 100 MB. `web/size.mjs` guards the download size.
