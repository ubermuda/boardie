<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/bird-dark.svg"><img src="docs/images/bird.svg" alt="" width="167"></picture>
</p>

<h1 align="center">Boardie</h1>

<p align="center">
  A small, fast kanban board that you host yourself, for you, the people you share
  boards with, and your AI agents and scripts.
</p>

<p align="center">
  <a href="https://demo.boardie.net/DEMO"><strong>Try the demo</strong></a>: one board that everybody shares, reset every hour.
</p>

https://github.com/user-attachments/assets/48178882-6df8-4361-b731-28ed8cbfcc39

## Why it exists

Most kanban tools do too much. Boardie goes back to boards, lists, and cards, and tries
to do those well:

- It comes with a limited set of features. There is little to learn and nothing to
  switch off.
- The interface is simple and nice.
- The server sends a board of 1,000 cards in 13 ms (p95), and changes show at once.
- A new install uses 73 MB of memory with PostgreSQL, or 38 MB with SQLite, and
  runs fine on one core.
- All you host is a single binary and a database: PostgreSQL, or a SQLite file.

## Features

- Boards, lists, and cards, with drag and drop and keyboard shortcuts
- Several people on one install, each with their own boards. A board is private until
  you share it, and you choose what each person can do there
- Cards that you can assign to a person or an agent
- A page with every card that is assigned to you, from all your boards
- Short codes and links for boards and cards, such as `HOME-42`
- List colors, card limits, and collapsible lists
- Lists that show only their last cards, such as those of the last 7 days
- Markdown descriptions, links, checklists, comments, and file attachments
- A history of every change to a card
- An archive for cards, lists, and boards
- Live updates in every open window
- A summary of what others changed while you were away
- An API, an MCP server, and a command line tool for agents and scripts
- A phone layout, and light and dark themes
- [Its own icon and window](docs/install.md#give-it-its-own-icon-and-window) on phones and computers, without a native app

| Light | Dark |
| --- | --- |
| ![A board named Community garden with four lists of cards, some with the face of who has them, in light colors](docs/images/board-light.png) | ![The same board in dark colors](docs/images/board-dark.png) |
| ![An open card assigned to Sam, with a description, a checklist, and a comment from an agent, in light colors](docs/images/card-light.png) | ![The same card in dark colors](docs/images/card-dark.png) |

## Host it

You need Docker with Docker Compose. Pick a database, save its file as `compose.yaml` in
an empty folder, and run `docker compose up -d` there. The files are also in
[examples](examples).

Boardie does the same with both. Take SQLite if you have no preference: it needs one
container, no password, and less memory. Take PostgreSQL if you already use it and have
your own tools for it. You can
[move to the other one](docs/install.md#move-to-the-other-database) later.

<details open>
<summary><strong>SQLite</strong></summary>

```yaml
services:
  app:
    image: ghcr.io/ubermuda/boardie:latest
    restart: unless-stopped
    environment:
      BOARDIE_URL: http://localhost:8080
      BOARDIE_DATABASE_URL: sqlite:/data/db/boardie.db
    ports: ["8080:8080"]
    volumes: ["data:/data/db", "files:/data/files"]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
volumes:
  data:
  files:
```

</details>

<details>
<summary><strong>PostgreSQL</strong></summary>

Replace `change-me` in both places with the same password, using only letters and digits.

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
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
  db:
    image: postgres:18-alpine
    restart: unless-stopped
    # Less memory than by default, which is plenty for the boards of a few people.
    command: ["postgres", "-c", "shared_buffers=16MB", "-c", "max_connections=20", "-c", "io_method=sync"]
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

</details>

Open http://localhost:8080 and choose how you get in: with an account, or without sign-in
on your local network. You can invite others later. On a Mac, Docker hides where visits come
from, and setup says what that means for going without one. See also
[On a Mac, or only for one computer](docs/install.md#on-a-mac-or-only-for-one-computer).

To open it from other devices, or behind a reverse proxy, read
[the install guide](docs/install.md).

The backup scripts and a file with every setting are in the repository. To use them, clone
it and start from there instead:

```sh
git clone https://github.com/ubermuda/boardie && cd boardie
cp .env.example .env    # then set a database password in it
docker compose up -d
```

This runs PostgreSQL, from [compose.yaml](compose.yaml). For SQLite, from
[compose.sqlite.yaml](compose.sqlite.yaml), you need no password. Add this line to `.env`
before the first start:

```sh
COMPOSE_FILE=compose.sqlite.yaml
```

## Share it with others

Choose *Share* in the menu on a board's name to add somebody. For somebody new, you choose
what they can do on that board and get a link to send them. Each person on a board can be:

- **Read-only:** they see everything and change nothing.
- **Read and write:** they add, change, and delete cards and lists.
- **Admin:** they can also share, rename, archive, and delete the board.

Everybody connects their own agents and scripts, which never get to do more on a board
than their person. [More about several people](docs/install.md#several-people)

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

`boardie watch` shows changes as they happen. An agent can use it to wait for your next
comment and react to it:

```sh
boardie watch Garden --only comment.created --by people --once
```

Install the command line with `brew install ubermuda/tap/boardie`, or
[download it](docs/cli.md#install) for macOS, Linux, or Windows.

The skill teaches an agent to use the command line. Every install has a page at
`/agents.md` that tells any agent how to connect and links to the skill for its version.

Scripts can also use the API directly. Every install has the reference at `/api`.

## Settings, backups, and updates

Two settings are required: the address you open and, for PostgreSQL, a database password.
The [install guide](docs/install.md#settings) lists the rest, such as email, sign-in with
OpenID Connect, and S3 for files. In a clone of the repository, these scripts make and
restore backups:

```sh
scripts/backup                       # saves the database and the files
scripts/restore backups/<folder>     # puts them back, after asking
```

The install guide covers
[how to back up and restore](docs/install.md#back-up-and-restore), and
[how to update](docs/install.md#update). Settings, under Updates, shows whether there is
a new version, which you install yourself.

## Speed and size

Measured with version 0.7.1 and a board of 1,000 cards:

|  |  |
| --- | --- |
| Opening the board | 10 ms (p95: 13 ms) |
| Opening a card | 3 ms (p95: 4 ms) |
| Moving a card | 4 ms (p95: 6 ms) |
| What the browser downloads to show a board | 66 KB |
| Everything it can download | 116 KB |
| Memory of a new install | 73 MB with PostgreSQL, 38 MB with SQLite |
| Memory in use | 96 MB with PostgreSQL, 55 MB with SQLite |

The memory is of the server and its database together, and comes from the
[benchmarks](docs/benchmarks.md), which compare Boardie with nine other board apps. The
[feature comparison](docs/comparison.md) shows what each of them can do.

The rest ran on a GitHub Actions machine with Ubuntu 24.04. The times are how long the
server takes to answer, without the network: the median and the 95th percentile of 40
requests, from [this test](server/integration/speed.zig). The download is compressed, and
includes the font.

The times are with PostgreSQL. SQLite takes about as long or less. The checks fail when
an answer takes more than 50 ms, the server uses more than 100 MB, or the browser
downloads more than 70 KB to show a board.

## Work on it

You need Docker, Node 26, and [just](https://just.systems). To run Zig locally, follow
[the install guide](docs/install.md) with a fresh database and use `docker compose up --build`.

```sh
just dev      # Zig server on http://localhost:8090, with its own database
just check    # web and static checks
scripts/servers scripts/check-zig.mjs  # Zig checks
```

The server is written in Zig and the web app in TypeScript with Preact. See
[the server guide](docs/server.md). The server runs in Docker on every system.
The integration tests run against the Zig server.
The CLI, demo, beta admin program, and their tests are in Zig.
[CLAUDE.md](CLAUDE.md) explains how the code is organized, [DESIGN.md](DESIGN.md) how
things look and behave, and [docs/decisions](docs/decisions/README.md) what was decided
and why.

Bug reports are welcome: open an [issue](https://github.com/ubermuda/boardie/issues).
Boardie doesn't accept pull requests from others for now. GitHub runs the checks on every
change, with PostgreSQL 15 to 19 and SQLite.

## License

[AGPL 3.0](LICENSE), or any later version. The app links to its own source under
Settings. If you change the app and let others use it, that link has to lead to your
version, which it does when you build it with the Dockerfile.

The licenses of everything that Boardie is made of are at `/licenses.txt` in every install,
and in `NOTICE.txt` in the download of the command line.
