# Sample files for Docker Compose

Each file works on its own. Save it as `compose.yaml` in an empty folder, change what the
comment at its top asks for, and run `docker compose up -d` there.

| File | What it runs |
| --- | --- |
| [sqlite](sqlite/compose.yaml) | Boardie with SQLite, in one container. Take this one if you have no preference |
| [postgres](postgres/compose.yaml) | Boardie with PostgreSQL |
| [https](https/compose.yaml) | Boardie with SQLite on a public address, behind Caddy, which gets the HTTPS certificate |

The [install guide](../docs/install.md) has the other settings, backups, and updates, and explains
how to open Boardie from other devices or behind a reverse proxy.
