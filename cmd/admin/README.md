# Admin page for a hosted beta

Seats, the waiting list, invitations, teams, and whether everything works, for whoever runs a
Boardie with several teams and a limited number of people. It isn't in the image. With an install of your own, you don't need it.

It never shows what is on a board. The reasons for how it works are in
[ADR-026](../../docs/decisions/adr-026-admin-page.md).

```sh
just admin                # bin/admin for this computer
just admin linux amd64    # Linux with glibc, on Intel or AMD
just admin alpine arm64   # Linux with musl, on ARM
just admin darwin arm64   # Mac with Apple silicon
scripts/servers scripts/admin.mjs test  # SQLite and PostgreSQL, in a container
```

The build uses the same Zig compiler and database modules as the server. For
PostgreSQL, the computer running `bin/admin` also needs libpq 5 (`libpq5` on
Debian, `libpq` on Alpine or Homebrew). SQLite is built in.

Run it on the server, with the same version and the same settings (`BOARDIE_...`) as Boardie. It
opens at http://localhost:8099, only on the server itself. **It has no sign-in**, so don't give
it a public address. Open it through SSH instead:

```sh
ssh -L 8099:localhost:8099 you@your-server
```

| Setting | Default | |
| --- | --- | --- |
| `BOARDIE_ADMIN_LISTEN` | `127.0.0.1:8099` | Another IP address to listen on, in a private network. Everybody in that network can then use the page |
| `BOARDIE_ADMIN_HOSTS` | | Other names it can be opened with, separated by commas |

To update, start the new version of Boardie first, and then the new version of this page. The
other way around, the older Boardie doesn't start again.
