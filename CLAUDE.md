# CLAUDE.md

Boardie: a small, fast, self-hosted kanban board for a few people and their agents.
Zig server, TypeScript web app, PostgreSQL or SQLite, AGPL. After 0.24.0, new server
features go only in Zig. The server runs in Docker on every system. The CLI, demo, beta admin program, and their tests are in Zig. See `docs/server.md`.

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

Use `just check web` or `just check code` for web or static checks.
Run `just check` before opening the pull request. For server changes select
parts with `just test own sqlite postgres`. Run `just test-cli`, `just test-admin`, or `just test-demo` for the other programs.

Only Docker, Node, and `just` are needed.
`just` lists every command.

After changing the Dockerfile, a compose file, a migration, or the backup
scripts, also run `just check-install`.

`just load` puts a server under load (`load/README.md`). Run `just load short
--against last` after a change to how requests, live updates, or files are handled.

`just fuzz` sends random and broken input to a server, and `just fuzz-code` to
the functions that read text (`fuzz/README.md`). Run them after a change to what the server
accepts: they read the API and the MCP tools themselves, so new ones are included.

## Server and tests

- The server is in `server/src/`. Keep both migration trees in `internal/`.
  Include new tables in `server/src/copy.zig` where appropriate (ADR-012).
- Put integration tests in `server/integration/`. Export a function named
  `Test...` and add its name to `cases`. The runner discovers public tests
  automatically and fails when a listed test disappears.
- The beta admin program is separate (ADR-026), as is the demo (ADR-009).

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
- **Command line** (`cli/`): the command, its help, and `--json`.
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
  `server/integration` for shared behavior and the command line, `web/src/*.test.ts`, and `server/integration/speed.zig` for
  anything that runs when a board or card opens or changes.

## Rules

- Don't keep code only to support how an earlier version behaved: no redirects, no
  fallbacks, no second way to do the same. Two things are not that and stay: database
  migrations, because an update never loses data, and what keeps connected agents
  working through an update.
- Never poll. The server pushes, the web app listens.
- Optimistic UI: a change shows at once, and is undone with a message if saving fails.
- The first download of the web app stays as small as possible: under 70 KB compressed.
  What it loads after that stays under 75 KB, without the settings, which load when they are needed (ADR-027). Lower the first limit when that download
  shrinks. Only the owner raises these limits.
- Nothing loads from other servers unless the owner of an install sets one up, such as a
  CDN for the files (ADR-015), and no usage data is sent. The server can make three other
  kinds of requests. The check for updates (`server/src/updates.zig`) runs only
  when asked for or turned on, or when somebody wants to see what is new after an update, and
  says nothing about the install. Getting somebody's Gravatar (`server/src/gravatar.zig`) runs only when that person asks, each time (PDR-024).
  Getting the title of a page (`server/src/outside/titles.zig`) runs when somebody adds a link to it, and
  never reaches a private network unless the owner of the install allows that (PDR-027).
- The interface says "agents and scripts" and "key", never identity, token, or account
  for them.
- Board and card titles never appear in pages served without signing in.
- No end-to-end browser tests for now.
- `server/integration/speed.zig` fails when a median takes over 50 ms with 1,000
  cards, or the server uses over 100 MB. `web/size.mjs` guards the download size.
