# Install, settings and backups

## Install with Docker Compose

1. `cp .env.example .env`, and fill in:
   - `BOARDIE_URL`: the exact address you will open, such as
     `https://boardie.example.com`. It can't have a path.
   - `POSTGRES_PASSWORD`: any letters and digits, such as the output of
     `openssl rand -hex 24`. It is set the first time the database starts.
2. `docker compose up -d`. It takes the latest published image, for Intel or ARM.
3. Open the address and set it up straight away. Until you do, anyone who can
   reach the app can. On your local network you can go without an account.

It runs fine on a server with one core and 1 GB of memory.

### Your own PostgreSQL

Remove the `db` service from `compose.yaml` and point `BOARDIE_DATABASE_URL` at
your server. Versions 15 to 19 work. The user must own its database, because
the app creates and updates its own tables when it starts.

### Without Docker

`just build` makes one program for this computer's system in `./bin/boardie`,
with the web app inside. It needs `BOARDIE_URL`, `BOARDIE_DATABASE_URL` and
`BOARDIE_FILES`, and PostgreSQL.

## Behind a reverse proxy

Use HTTPS for anything beyond your own network. Send the proxy's traffic to
port 8080, pass on the `Host` header, and add the visitor's address to
`X-Forwarded-For`. Traefik and Caddy do this by themselves. Don't buffer
answers, or live updates arrive late: in nginx, that is `proxy_buffering off`.
nginx also needs `client_max_body_size 26m` for attachments.

Then list the proxy's address in `BOARDIE_TRUSTED_PROXIES`, as IPs or ranges:

```sh
BOARDIE_TRUSTED_PROXIES=172.26.0.0/16
```

Only list proxies that you run. The app believes what they say about where a
visitor is, and that decides who can skip signing in.

## Skipping sign-in at home

Under Settings, you can let everyone on your local network in without a
password. Anything the app isn't sure about has to sign in. Settings tells you
when that applies to your own connection:

- **"A reverse proxy the app doesn't know"**: list it in `BOARDIE_TRUSTED_PROXIES`.
- **"Docker hides where this connection comes from"**: Docker Desktop makes all
  visitors look the same, and so does Docker on Linux for visits from the server
  itself. Run the app behind a reverse proxy that sees the real addresses, or
  keep signing in. On Linux, visits from other devices normally work as they are.
- **"address"**: open the app at the address in `BOARDIE_URL`, at an IP address
  or at `localhost`.

  If nobody outside your network can reach the app at all, you can set
  `BOARDIE_ONLY_LOCAL=true` instead. Every visit that Docker hides then counts as
  local, so never do this when the port is open to the internet.

Agents and scripts always need a key or your approval, also at home.

**Without an account:** on a new install, setup offers this when it is sure that
you are on the local network. Everyone on that network can then change anything,
settings included, and nobody gets in from outside. You can add an email and
password later under Settings. If the app stops recognising your network, the
command under "Forgotten password" below lets you add them too.

## Settings

| Name | Default | |
| --- | --- | --- |
| `BOARDIE_URL` | required | The address you open |
| `BOARDIE_DATABASE_URL` | required | `postgres://user:password@host/name` |
| `BOARDIE_LISTEN` | `:8080` | Where the server listens |
| `BOARDIE_TRUSTED_PROXIES` | | Your reverse proxies, separated by commas |
| `BOARDIE_ONLY_LOCAL` | `false` | Count visits that Docker hides as local, see above |
| `BOARDIE_FILES` | `/data/files` | Folder for attachments, or an S3 bucket |
| `BOARDIE_MAX_UPLOAD_MB` | `25` | Largest attachment |
| `BOARDIE_REQUESTS_PER_MINUTE` | `600` | Limit for each agent, script or browser |
| `BOARDIE_SMTP_HOST`, `_PORT`, `_USERNAME`, `_PASSWORD`, `_FROM` | port `587` | To email a link when you forget your password |
| `BOARDIE_RELEASES_URL` | this project on GitHub | Where to ask for the latest release, such as for a fork |
| `BOARDIE_OIDC_ISSUER`, `_CLIENT_ID`, `_CLIENT_SECRET`, `_NAME` | | To also sign in with OpenID Connect |

**S3:** `s3://bucket?region=us-east-1`, with `AWS_ACCESS_KEY_ID` and
`AWS_SECRET_ACCESS_KEY`. For other S3 services, add
`&endpoint=https://s3.example.com&use_path_style=true`. Add these three to
`environment` in `compose.yaml`.

**OpenID Connect:** use `BOARDIE_URL` followed by `/auth/oidc/callback` as the
redirect address at your provider. Sign in with your password once and link the
provider under Settings. Only the linked person gets in.

**Forgotten password:** without email, run
`docker compose exec app boardie reset-password` for a link that works once.

## Update

```sh
scripts/backup
git pull    # the compose file can change too
docker compose pull && docker compose up -d
```

To run the code you have instead of a published version, use `docker compose up -d --build`.

`BOARDIE_VERSION` in `.env` keeps you on one version, such as `0.1.0`. Without it
you get the latest release each time you pull.

Settings, under Updates, shows the version you run and has a button to look for a newer
one. It can also look once a day, which is off until you turn it on. The server asks
GitHub for the latest release and sends nothing about your install. Nothing is ever
updated by itself. "0.1.1 + 3 changes" is a copy that `just`
built from code that is newer than that release. A Docker image you build yourself doesn't
know which release it is based on, so there you only see what the latest one is.

The database is brought up to date when the app starts. To go back to an older
version, restore the backup you made before updating.

A new major version of PostgreSQL can't read the old one's files. Make a
backup, change the version in `compose.yaml`, remove the old database volume,
and restore.

## Back up and restore

```sh
scripts/backup                    # saves in backups/<date and time>
scripts/restore backups/<folder>
```

A backup is two files: the database, and the attachments. The app keeps running
meanwhile. Keep copies on another machine, together with your `.env`. Copying
the database's volume while it runs doesn't make a usable backup.

Restoring replaces everything in the install. To move to a new server, copy
this folder with your `.env` and the backup there, then run `scripts/restore`.
Backups contain everything on your boards, so keep them private.

These scripts cover the setup in `compose.yaml`. With your own PostgreSQL, use
its `pg_dump` and `pg_restore`; with S3, use your provider's copies.

`scripts/check-install` tries all this on a copy that it removes afterwards.
