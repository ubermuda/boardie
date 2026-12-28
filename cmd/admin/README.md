# Admin page for a hosted beta

Seats, the waiting list, invitations, teams, and whether everything works, for whoever runs a
Boardie with several teams and a limited number of people. It isn't in the image. With an install of your own, you don't need it.

It never shows what is on a board. The reasons for how it works are in
[ADR-025](../../docs/decisions/adr-025-admin-page.md).

```sh
just admin   # makes bin/admin for this computer, or for another one: just admin linux amd64
```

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
