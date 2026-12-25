<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.svg"><img src="docs/images/icon.svg" alt="" width="88"></picture>
</p>

<h1 align="center">Boardie</h1>

<p align="center">
  A small, fast kanban board that you host yourself, for one person and the AI agents
  and scripts that work with them.
</p>

<p align="center">
  <a href="https://demo.boardie.net/DEMO"><strong>Try the demo</strong></a>: one board that everybody shares, reset every hour.
</p>

| Light | Dark |
| --- | --- |
| ![A board named Community garden with four lists of cards, in light colors](docs/images/board-light.png) | ![The same board in dark colors](docs/images/board-dark.png) |
| ![An open card with a description, a checklist, and a comment from an agent, in light colors](docs/images/card-light.png) | ![The same card in dark colors](docs/images/card-dark.png) |

## Why it exists

Most kanban tools do too much. Boardie goes back to boards, lists, and cards, and tries
to do those well:

- It comes with a limited set of features. There is little to learn and nothing to
  switch off.
- The interface is simple and nice.
- The server sends a board of 1,000 cards in 14 ms (p95), and changes show at once.
- A new install uses about 70 MB of memory with PostgreSQL, or 30 MB with SQLite, and
  runs fine on one core.
- All you host is a single binary and a database: PostgreSQL, or a SQLite file.

## Features

- Boards, lists, and cards, with drag and drop and keyboard shortcuts
- Short codes and links for boards and cards, such as `HOME-42`
- List colors, card limits, and collapsible lists
- Markdown descriptions, checklists, comments, and file attachments
- A history of every change to a card
- An archive for cards, lists, and boards
- Live updates in every open window
- An API, an MCP server, and a command line tool for agents and scripts
- A phone layout, and light and dark themes

## Host it

You need Docker with Docker Compose, and git.

```sh
git clone https://github.com/ubermuda/boardie && cd boardie
cp .env.example .env    # then set a database password in it
docker compose up -d
```

This uses the repository's [compose.yaml](compose.yaml), which runs Boardie with its own
PostgreSQL. The settings are explained in [.env.example](.env.example).

To use SQLite instead, which needs no second container and no password, also add this
line to `.env`:

```sh
COMPOSE_FILE=compose.sqlite.yaml
```

To start without cloning the repository, save this as `compose.yaml` and run
`docker compose up -d`. Replace `change-me` in both places with the same password, using
only letters and digits.

```yaml
services:
  app:
    image: ghcr.io/ubermuda/boardie:latest
    restart: unless-stopped
    depends_on:
      db: { condition: service_healthy }
    environment:
      BOARDIE_URL: http://localhost:8080
      BOARDIE_DATABASE_URL: postgres://boardie:change-me@db/boardie?sslmode=disable
    ports: ["8080:8080"]
    volumes: ["files:/data/files"]
  db:
    image: postgres:18-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: boardie
      POSTGRES_PASSWORD: change-me
      POSTGRES_DB: boardie
    volumes: ["db:/var/lib/postgresql"]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U boardie"]
      interval: 5s
      retries: 20
volumes:
  db:
  files:
```

Open http://localhost:8080 and choose how you get in: with an account, or without sign-in
on your local network. There is only one account. On a Mac, Docker hides where visits come
from, and setup says what that means for going without one. See also
[On a Mac, or only for one computer](docs/install.md#on-a-mac-or-only-for-one-computer).

To open it from other devices, or behind a reverse proxy, read
[the install guide](docs/install.md).

## Agents and scripts

Agents connect through MCP, the protocol that Claude Code, Codex, Gemini CLI, and others
use to work with other programs. Settings shows the commands for your agent, with your
own address filled in. For Claude Code:

```sh
claude mcp add --transport http --scope user boardie http://localhost:8080/mcp
claude mcp login boardie
```

Your browser opens to approve it, and you can disconnect it in Settings at any time.
[More about agents](docs/agents.md)

The command line does the same from a shell:

```sh
boardie login http://localhost:8080
boardie card add "Fix the gate" --list "To do" --board Garden
```

Install it with `brew install ubermuda/tap/boardie`, or
[download it](docs/cli.md#install) for macOS, Linux, or Windows.

The skill teaches an agent to use the command line. Every install has a page at
`/agents.md` that tells any agent how to connect and links to the skill for its version.

Scripts can also use the API directly. Every install has the reference at `/api`.

## Settings, backups, and updates

Two settings are required: the address you open and, for PostgreSQL, a database password.
Both are in `.env`. The [install guide](docs/install.md#settings) lists the rest, such as email,
sign-in with OpenID Connect, and S3 for files.

```sh
scripts/backup                       # saves the database and the files
scripts/restore backups/<folder>     # puts them back, after asking
```

The install guide covers
[how to back up and restore](docs/install.md#back-up-and-restore), and
[how to update](docs/install.md#update). Settings, under Updates, shows whether there is
a new version, which you install yourself.

## Speed and size

Measured with a board of 1,000 cards on December 24, 2026:

|  |  |
| --- | --- |
| Opening the board | 10 ms (p95: 14 ms) |
| Opening a card | 4 ms (p95: 5 ms) |
| Moving a card | 5 ms (p95: 6 ms) |
| Memory of the server after that | 47 MB |
| What the browser downloads to show a board | 58 KB |
| Everything it can download | 103 KB |
| Memory after a new install | 29 MB, and 41 MB for PostgreSQL. With SQLite, 30 MB in total |

Everything ran on a GitHub Actions machine with Ubuntu 24.04. The times are how long the
server takes to answer, without the network: the median and the 95th percentile of 40
requests, from [this test](cmd/boardie/speed_test.go). The download is compressed, and
includes the font.

The times are with PostgreSQL. SQLite takes about as long or less. The checks fail when an answer takes more than 50 ms, the server uses more than 100 MB,
or the browser downloads more than 100 KB to show a board.

## Work on it

You need Docker, Node 26, and [just](https://just.systems). Go runs in a container.

```sh
just dev      # http://localhost:8090, with a database of its own
just check    # everything that must pass before a merge
```

The server is written in Go and the web app in TypeScript with Preact.
[CLAUDE.md](CLAUDE.md) explains how the code is organized, [DESIGN.md](DESIGN.md) how
things look and behave, and [docs/decisions](docs/decisions/README.md) what was decided
and why.

Bug reports and pull requests are welcome. For anything big, open an
[issue](https://github.com/ubermuda/boardie/issues) first. GitHub runs the checks on
every pull request, with PostgreSQL 15 to 19 and SQLite.

## License

[AGPL 3.0](LICENSE), or any later version. The app links to its own source under
Settings. If you change the app and let others use it, that link has to lead to your
version, which it does when you build it with the Dockerfile.
