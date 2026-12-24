<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.svg"><img src="docs/images/icon.svg" alt="" width="88"></picture>

# Boardie

A small, fast kanban board that you host yourself, for one person and the AI agents
and scripts that work with them.

| Light | Dark |
| --- | --- |
| ![A board named Community garden with four lists of cards, in light colors](docs/images/board-light.png) | ![The same board in dark colors](docs/images/board-dark.png) |

## Why it exists

Most kanban tools do too much. Boardie goes back to boards, lists and cards, and
tries to do those well:

- **Simple:** a new card asks only for its title. The rest is there when you open it.
- **Fast:** a change shows at once, and the server saves it behind the scenes.
- **Light:** it runs fine on a server with one core and 1 GB of memory.
- **Easy to host:** one program and a PostgreSQL database, started with one command.

## What it does

- Boards with lists you can color, limit and collapse, and cards you can drag or move
  with the keyboard
- Descriptions in Markdown, checklists, comments, files, and a history of every change
- An archive, so that nothing is lost by accident
- Changes reach every open window at once, without reloading
- Agents and scripts can do what you can do on a board, each under its own name
- Works on a phone, in light and dark

What it deliberately doesn't do:

- **Teams.** An install has one account.
- **Labels, due dates and automation.** A script or an agent can work on your board
  instead.
- **Tracking.** No usage data is sent. The server only asks GitHub for new versions
  when you click the button, or once a day if you turn that on.

## Start it

You need Docker with Docker Compose, and git.

```sh
git clone https://github.com/ubermuda/boardie && cd boardie
cp .env.example .env    # then set a database password in it
docker compose up -d
```

There is no release yet, so for now this builds Boardie on your computer. That takes a
few minutes the first time.

Open http://localhost:8080 and set it up. There is one account: after that, nobody
else can sign up. On your local network you can go without one.

To open it from other devices, or behind a reverse proxy, read
[the install guide](docs/install.md).

## Agents and scripts

**Agents** connect through MCP, the protocol that Claude Code, Codex, Gemini CLI and
others use to work with other programs. Settings shows the commands for your agent, with
your own address filled in. For Claude Code:

```sh
claude mcp add --transport http --scope user boardie http://localhost:8080/mcp
claude mcp login boardie
```

Your browser opens to approve it, and you can disconnect it in Settings at any time.
[More about agents](docs/agents.md)

**The command line** does the same from a shell:

```sh
boardie login http://localhost:8080
boardie card add "Fix the gate" --list "To do" --board Garden
```

There is no download yet, so [build it first](docs/cli.md#install).

**The skill** teaches an agent to use the command line. Every install serves it at
`/skill.md`, and `/agents.md` tells any agent how to connect.

**Scripts** can also use the API directly. Every install has the reference at `/api`.

## Settings, backups and updates

Two settings are required: the address you open and a database password. Both are in
`.env`. The [install guide](docs/install.md#settings) lists the rest, such as email, sign-in
with OpenID Connect, and S3 for files.

```sh
scripts/backup                       # saves the database and the files
scripts/restore backups/<folder>     # puts them back, after asking
```

Read [how to back up and restore](docs/install.md#back-up-and-restore) before you need
it, and [how to update](docs/install.md#update). Settings, under Updates, shows whether
there is a new version. Boardie never updates itself.

## How fast and how small

Measured with a board of 1,000 cards on December 24, 2026:

| | |
| --- | --- |
| Opening the board | 10 ms |
| Opening a card | 4 ms |
| Moving a card | 5 ms |
| Memory of the server after that | 47 MB |
| Everything the browser downloads | 98 KB |
| Memory after a new install | 29 MB, and 54 MB for PostgreSQL |

Everything ran on a GitHub Actions machine with Ubuntu 24.04. The times are how long the
server takes to answer, without the network: the median of 40 requests, from
[this test](cmd/boardie/speed_test.go). The download is compressed, and includes the font.

The checks fail when an answer takes more than 50 ms, the server uses more than 100 MB,
or the download is more than 100 KB.

## Work on it

You need Docker, Node 26 and [just](https://just.systems). Go runs in a container.

```sh
just dev      # http://localhost:8090, with a database of its own
just check    # everything that must pass before a merge
```

The server is written in Go and the web app in TypeScript with Preact.
[CLAUDE.md](CLAUDE.md) explains how the code is organized, [DESIGN.md](DESIGN.md) how
things look and behave, and [docs/product.md](docs/product.md) what was decided and why.

Bug reports and pull requests are welcome. For anything big, open an
[issue](https://github.com/ubermuda/boardie/issues) first. GitHub runs the checks on every
pull request, with PostgreSQL 15 to 19.

## License

[AGPL 3.0](LICENSE), or any later version. The app links to its own source under
Settings. If you change the app and let others use it, that link has to lead to your
version, which it does when you build it with the Dockerfile.
