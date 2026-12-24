# Boardie

A small, fast kanban board that you host yourself, for one person and their
agents.

- Boards, lists and cards with descriptions, checklists, comments, files and history
- Changes show at once and reach every open window without reloading
- Agents work through MCP, scripts through a documented API
- One server program and a PostgreSQL database. No usage data is sent

## Start it

You need Docker. There is no release yet, so this builds Boardie on your computer.

```sh
git clone https://github.com/ubermuda/boardie && cd boardie
cp .env.example .env    # then set a database password in it
docker compose up -d --build
```

Open http://localhost:8080 and set it up. There is one account: after
that, nobody else can sign up. On your local network you can go without one.

[docs/install.md](docs/install.md) has the rest: your own address, reverse
proxies, all settings, updates, backups and how to restore them.
[docs/agents.md](docs/agents.md) explains how to connect agents and scripts, and
[docs/cli.md](docs/cli.md) the command line.

## Work on it

You need Docker, Node 26 and [just](https://just.systems).

```sh
just dev      # http://localhost:8090, with a database of its own
just check    # everything that must pass before a merge
```

[CLAUDE.md](CLAUDE.md) explains how the code is organized.

## License

[AGPL 3.0](LICENSE), or any later version. The app links to its own source
under Settings. If you change the app and let others use it, that link has to
lead to your version, which it does when you build it with the Dockerfile.
