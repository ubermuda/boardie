# CLAUDE.md

Boardie: a small, fast, self-hosted kanban board for one person and their agents.
Go server, TypeScript web app, PostgreSQL, AGPL.

- **Product decisions:** `docs/product.md`.
- **Design:** read `DESIGN.md` before changing anything people see, and add new
  design decisions there. What a feature does isn't design: it goes in
  `docs/product.md`.

## Git

Work on a branch and open a pull request to `main`. Run `just check` first; the
same checks run on GitHub (`.github/workflows/check.yml`), also against every
supported PostgreSQL. All must pass before a merge. The title of a pull request
becomes a line in the release notes, so write it for the people who use the app.

`docs/releasing.md` explains how a version is published. Only the owner decides
when, and with which number: never create a version tag on your own.

## Commands

Only Docker, Node and `just` are needed. Go runs in a container through
`scripts/go`. `just` lists every command.

After changing the Dockerfile, `compose.yaml`, a migration, or the backup
scripts, also run `just check-install`. To try another PostgreSQL version:
`BOARDIE_TEST_POSTGRES=postgres:15-alpine just test`. The oldest and newest
supported versions are 15 and 19.

## How the server is built

- `internal/core`: IDs, errors, actors, events and the interfaces modules share.
- `internal/boards`, `attachments`, `access`, `live`, `updates`: the modules. Each holds
  its own rules and defines the store it needs. They don't import the database,
  the API or MCP, and use each other only through public functions and events.
- `internal/postgres`: the only place with SQL. Edit `migrations/` and
  `queries/`, then run `just generate`.
- `internal/storetest`: what any database must pass.
- `internal/api`, `internal/mcpserver`: thin layers over the modules. A new
  feature goes in the module first, then gets one API operation and one MCP tool.
- `internal/web`: serves the built web app from `web/`.

Every change goes through a module's `write`: the change, its card history and
one event are saved in one transaction. Live updates are those events.

## Rules

- Never poll. The server pushes, the web app listens.
- Optimistic UI: a change shows at once, and is undone with a message if saving fails.
- The first download of the web app stays under 100 KB compressed.
- Nothing loads from other servers, and no usage data is sent. The one request to the
  outside is the check for updates (`internal/updates`): only when asked for or turned
  on, and it says nothing about the install.
- The interface says "agents and scripts" and "key", never identity, token or
  account for them.
- Board and card titles never appear in pages served without signing in.
- No end-to-end browser tests for now.
- `cmd/boardie/speed_test.go` fails when an answer takes over 50 ms with 1,000
  cards, or the server uses over 100 MB. `web/size.mjs` guards the download size.
