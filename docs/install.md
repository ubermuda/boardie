# Install, settings, and backups

The server runs in Docker on Linux, Mac, and Windows.

## Install with Docker Compose

1. `cp .env.example .env`, and fill in:
   - `BOARDIE_URL`: the exact address you will open, such as
     `https://boardie.example.com`. It can't have a path.
   - `POSTGRES_PASSWORD`: any letters and digits, such as the output of
     `openssl rand -hex 24`. It is set the first time the database starts.
2. `docker compose up -d`. It takes the latest published image, for Intel or ARM.
3. Open the address and set it up straight away. Until you do, anyone who can
   reach the app can. You can create an account, or go
   [without sign-in on your local network](#no-sign-in-on-your-local-network).

A new install uses 36 MB of memory with PostgreSQL, or 5.5 MB with SQLite, and
runs fine on one core.

### PostgreSQL or SQLite

Boardie does the same with both. `compose.yaml` runs PostgreSQL in a second container.
SQLite keeps everything in one file and needs no second container and no password, so it
suits a small server. To use it, add this to `.env` before the first start:

```sh
COMPOSE_FILE=compose.sqlite.yaml
```

Keep the SQLite file on a disk of the server itself, not on a network share, and run only
one Boardie server with it. A second one waits 20 seconds for the first to stop, and then
gives up. You can [move your boards](#move-to-the-other-database) from
one database to the other later.

### On a Mac, or only for one computer

Docker Desktop hides where visits come from, so Boardie can't tell your local network from
a public one. You can still go without sign-in: setup and Settings let you count every
visit that Docker hides as local. Everyone who can reach the app then gets in. If your
router passes the port on from the internet, that is everyone there too.

To keep the app to this computer, set this in `.env`:

```sh
BOARDIE_URL=http://localhost:8080
BOARDIE_PORT=127.0.0.1:8080
```

With the first number in `BOARDIE_PORT`, nothing else on your network can open the app. To
use it from your phone too, leave that line out and put this computer's address in
`BOARDIE_URL`.

### Your own PostgreSQL

Remove the `db` service from `compose.yaml` and point `BOARDIE_DATABASE_URL` at
your server, with the password in `.env` as `POSTGRES_PASSWORD`. Versions 15 to 19 work.
The user must own its database, because the app creates and updates its own tables when it
starts.

### What the containers may do

In both compose files of the repository, the containers can only write to their volumes, and run without the
special rights that Docker gives by default. If you change `BOARDIE_FILES` to another folder,
mount a volume there.

## Behind a reverse proxy

[This compose file](../examples/https/compose.yaml) runs Boardie behind Caddy, which gets the
HTTPS certificate by itself. Put your host name in it. To use a proxy that you already have,
read on.

Use HTTPS for anything beyond your own network. Send the proxy's traffic to
port 8080, pass on the `Host` header, and add the visitor's address to
`X-Forwarded-For`. Traefik and Caddy do this by themselves. Don't buffer
answers, or live updates arrive late: in nginx, that is `proxy_buffering off`.
nginx also needs `client_max_body_size 26m` for attachments.

Then list the proxy's address in `BOARDIE_TRUSTED_PROXIES`, as IPs or ranges:

```sh
BOARDIE_TRUSTED_PROXIES=172.26.0.0/16
```

Without it, everyone behind the proxy counts as one visitor. The log and Settings, People say
so when that happens. The limit on wrong passwords is then shared too, except by browsers that
have signed in before: each of those has its own.

Only list proxies that you run. The app believes what they say about where a
visitor is, and that decides which visits count as local.

When `BOARDIE_URL` starts with `https://` and has no port, Boardie tells browsers to only use
HTTPS for that host name, until 30 days after the last visit. That goes for every port, so
give Boardie a host name of its own if something else there uses plain HTTP.

## Give it its own icon and window

There is no native app. Your browser can give the web page its own icon, and open it in
its own window without the browser's bars. It still needs a connection to your server.
Some browsers call this installing an app.

- **iPhone and iPad:** in Safari, tap Share, then "Add to Home Screen".
- **Android:** in Chrome, open the menu, then "Add to Home screen", and choose "Install".
- **Mac:** in Safari, choose "Add to Dock" in the File menu.
- **Chrome and Edge on a computer:** click the install icon in the address bar.

After two days, Boardie suggests this once in each browser. It is also under Settings,
Appearance.

Chrome and Edge only do this from an HTTPS address, or from `localhost`. Boardie may ask
you to sign in once more, because it can keep its own sign-in.

## Several people

Whoever sets up Boardie is its owner, and decides who else uses it, under Settings, People:

- **Invite somebody**, here or with *Share* on a board. You get a link to send them, which works
  once, for 7 days. With a mail server (`BOARDIE_SMTP_HOST`), you can give their email address
  instead, and Boardie sends it. They choose a password with it, except on your local network when
  [nobody signs in there](#no-sign-in-on-your-local-network). They can add one later.
- **On your local network** people can also add themselves, when
  [nobody signs in there](#no-sign-in-on-your-local-network).
- **Remove somebody** to end their access at once, and that of their agents. What they wrote
  stays. Boards that only they managed become yours.

A board is private until the one who made it shares it, with *Share* in the menu on its
name. Even the owner of the install doesn't see the others' boards. On each board, a person
can be:

| | |
| --- | --- |
| Read-only | See everything, change nothing |
| Read and write | Add, change, and delete cards and lists, and comment |
| Admin | Also share, rename, archive, and delete the board |

After an update from a version for one person, all boards, agents, and scripts are the
owner's, and nothing is shared. Boardie asks for your name on the first visit.

## No sign-in on your local network

You can turn sign-in off for your local network, during setup or later under Settings,
People. Anyone on that network can then open the app and pick who they are, or add
themselves. The device remembers it. Boardie doesn't know who else is on the network, so
whether that suits you is your call. Visits from a public network always need sign-in,
unless you count [visits that Docker hides](#on-a-mac-or-only-for-one-computer) as local.

- **Somebody with a password** has to enter it on each new device, also on your local
  network. Without one, anyone there can say that they are them.
- **Somebody without a password** doesn't get in from a public network. They can add an
  email and password under Settings, You. If the app stops recognising your network, the
  command under "Forgotten password" below lets the owner add them too.
- **A first password** can only be added in a browser where that person added themselves or
  came in with their invite. Where somebody only picked the name, Boardie asks the owner
  first, under Settings, People. For the owner's own password that is a browser where they set
  up Boardie, or the command under "Forgotten password". Agents and scripts that were
  connected where somebody only picked the name are paused then.
- **When you turn sign-in on again**, those browsers still remember who they are, and ask for
  an email and password at the next visit. Settings shows who that is, and who needs a link.

Agents and scripts always need a key or your approval, on every network.

A visit counts as local when it comes from a private address, such as `192.168.1.20`, or
from the server itself. When the app can't tell, it doesn't count. Settings and setup say
why:

- "A reverse proxy the app doesn't know": list it in `BOARDIE_TRUSTED_PROXIES`.
- "Docker hides where this connection comes from": Docker Desktop makes all visitors
  look the same, and so does Docker on Linux for visits from the server itself. Run
  the app behind a reverse proxy that sees the real addresses, keep signing in, or turn on
  "Count visits that Docker hides as local". That includes visits from a public network if
  the port can be reached from there. On Linux, visits from other devices normally work as
  they are. `BOARDIE_ONLY_LOCAL=true` in `.env` does the same without asking in the app.
  Docker can hide them from a reverse proxy in a container too, and Boardie notices that on
  Docker's usual networks (`172.17.0.0` to `172.31.255.255`). If the proxy is on a network with
  addresses that you chose yourself, check that it logs the real address of a visit from outside
  before you turn sign-in off.
- "This isn't the app's own address": open the app at the address in `BOARDIE_URL`, at an IP address, or at
  `localhost`.

## Settings

| Name | Default | |
| --- | --- | --- |
| `BOARDIE_URL` | required | The address you open |
| `BOARDIE_DATABASE_URL` | required | `postgres://user:password@host/name`, or `sqlite:/path/to/boardie.db`. The compose files set it |
| `BOARDIE_LISTEN` | `:8080` | Where the server listens |
| `BOARDIE_TRUSTED_PROXIES` | | Your reverse proxies, separated by commas |
| `BOARDIE_ONLY_LOCAL` | `false` | Count visits that Docker hides as local, see above |
| `BOARDIE_TEAMS` | `false` | Several teams share this server, see below |
| `BOARDIE_BOARD_PEOPLE` | `0` | How many people can be on one board, with whoever made it. `0` is no limit. Nobody is taken off when you lower it |
| `BOARDIE_FILES` | `/data/files` | Folder for attachments, or an S3 bucket |
| `BOARDIE_MAX_UPLOAD_MB` | `25` | Largest attachment |
| `BOARDIE_REQUESTS_PER_MINUTE` | `3000` | Limit for each agent, script, or browser, counting everything it asks for. Browsers that never signed in are counted by address, so without an account all browsers behind one proxy share it. One person with all their browsers, agents, and scripts can ask for four times as much |
| `BOARDIE_TEAM_FILES_MB`, `BOARDIE_TEAM_TEXT_MB` | `0` | The most that a team can store, see below. `0` is no limit |
| `BOARDIE_SMTP_HOST`, `_PORT`, `_USERNAME`, `_PASSWORD`, `_FROM` | port `587` | To send email: invites, and a link when you forget your password. Needed with several teams |
| `BOARDIE_TERMS_URL`, `_PRIVACY_URL`, `_VERSION` | | What people agree to before they come in, with several teams, see below |
| `BOARDIE_ASSETS_URL` | | Another address with the files of the web app, see below |
| `BOARDIE_RELEASES_URL` | this project on GitHub | Where to ask for the latest release, such as for a fork |
| `BOARDIE_GRAVATAR_URL` | `https://gravatar.com/avatar/` | Where to get somebody's picture by the hash of their email address, when they ask for it |
| `BOARDIE_LINK_TITLES` | `public` | Which pages the server asks for their title when somebody adds a link to a card. `public` is pages on the internet, on the usual ports. `all` adds those on your private network, so whoever can change a card can read the titles of pages there. `off` asks none, and links are named after their site. Not `all` with several teams |
| `BOARDIE_OIDC_ISSUER`, `_CLIENT_ID`, `_CLIENT_SECRET`, `_NAME` | | To also sign in with OpenID Connect |

### Several teams

Everyone on an install can normally see who else uses it, and one person owns it. With
`BOARDIE_TEAMS=true`, a server holds several teams instead. Each has its own owner, people,
boards, and codes, and sees nothing of the others.

- It has to be on from the start, with an empty database. Boardie doesn't start when an
  install was set up the other way.
- Nobody can sign up. Add a team on the server, and send the link to its first person, who
  becomes its owner. It works once, for 7 days:

  ```sh
  docker compose exec app boardie add-team Linda
  ```
- Everybody signs in, on every network. Teams don't see what is about the server: the setup, the
  sign-in settings, and new versions. To hear of those, watch the releases on GitHub.
- It needs a mail server, see `BOARDIE_SMTP_HOST` above. Whoever adds an email address gets a
  link and a code there to confirm it, so nobody can take the address of somebody else.
- An email address, or an account of an OpenID Connect provider, can be in one team.
- `boardie reset-password` needs an email address.
- To delete a team for good, with all of its people, boards, and files, give the email address of
  anybody on it. The first command only shows who is on the team:

  ```sh
  docker compose exec app boardie delete-team linda@example.com
  docker compose exec app boardie delete-team linda@example.com --yes
  ```

  It stays in the backups you made before. When the last person on a team deletes their account
  in the settings, the team is deleted by itself.

To keep a team out for a while, pause it with the email address of anybody on it. Its people can
sign in, and see only that the team is paused, with your message. Its agents and scripts are
refused. Nothing is deleted, and everything goes on when you resume it:

```sh
docker compose exec app boardie pause-team linda@example.com "Write to help@example.com, and we'll sort it out."
docker compose exec app boardie resume-team linda@example.com
```

With SQLite, live updates that are already open can go on for 30 seconds.

### Terms of use

A server with several teams can ask people to agree to your terms before they come in. Set all
three:

```sh
BOARDIE_TERMS_URL=https://example.com/terms
BOARDIE_TERMS_PRIVACY_URL=https://example.com/privacy
BOARDIE_TERMS_VERSION=2027-01-01
```

Boardie saves who agreed to which version, and when, in the table `accepted_terms`. The version is
any text. When you change it, everybody is asked again the next time they open Boardie, and their
agents keep working meanwhile. What somebody agreed to is deleted when they are removed.

### Limits on what a team stores

With `BOARDIE_TEAM_FILES_MB` and `BOARDIE_TEAM_TEXT_MB`, no team can fill the disk for the
others. Without teams, they are for everybody on the install together. There is no limit
unless you set one, and you can change them at any time.

- A file that doesn't fit is refused. Each file counts for 4 KB more than its size, and an
  image with a small version for 36 KB more.
- Text is everything on the boards, with the history of the cards and their earlier
  descriptions. Each card, comment, and line of history counts for 200 bytes more than its
  text. Once it is full, a team can read, archive, delete, and take people off a board, but
  not add or change anything.
- Removed files stay in the trash for 30 days, and events for 7. Those don't count, but the
  oldest go earlier when they take as much as the limit. So plan for a disk with at least
  twice both limits for each team, and room for backups.

### A hosted beta

This is only for a server that opens to a limited number of people, as Boardie's own beta. With
one team, or several that you know, you don't need it. All of it needs `BOARDIE_TEAMS=true`,
and is off until you use it.

**Seats** limit how many people can be on the server, in all teams together. The command works
while Boardie runs:

```sh
docker compose exec app boardie seats 100   # 100 people can be on the server
docker compose exec app boardie seats +50   # 50 more than before
docker compose exec app boardie seats       # how many are in, are invited, and are left
docker compose exec app boardie seats none  # no limit again
```

- An invite takes a seat when it is made, so whoever gets one can always come in with it. The
  seat is free again when the invite runs out after 7 days, or when the person is removed.
  Without a seat left, nobody can be invited.
- Nobody has to leave when you set fewer seats than people, and invites still work.
- Anybody can ask how many are left, such as for a page where people sign up:
  `/api/v1/seats` answers `{"seats":100,"left":37}`, and `/api/v1/seats/live` tells each
  change as it happens. Both work from pages on other sites.

**The waiting list** is there while there is a limit on seats. A page on any site can put
somebody on it: send their address as JSON, `{"email":"noor@example.com"}`, with `POST` to
`/api/v1/waiting`. They get an email with a link, and are on the list once they have used it. It
takes no seat. The answer is the same for every address, so nobody can find out who uses
Boardie. Every email about the list has a link to leave it, and an address is deleted after a
year.

**Invites for everybody:** with `BOARDIE_BETA_INVITES_EACH=1`, everybody on a team can invite one
person to it, also those who were invited. With `0`, only its owner can invite people, as many as
they like.

### Files on S3

Put the address of your bucket and its key in `.env`:

```sh
BOARDIE_FILES=s3://bucket?region=us-east-1
AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
```

Then add these lines to `environment` in your Compose file, as they are:

```yaml
      BOARDIE_FILES: ${BOARDIE_FILES}
      AWS_ACCESS_KEY_ID: ${AWS_ACCESS_KEY_ID}
      AWS_SECRET_ACCESS_KEY: ${AWS_SECRET_ACCESS_KEY}
```

For S3 services other than Amazon's, add
`&endpoint=https://s3.example.com&use_path_style=true` to the address.

### Files on a CDN

Boardie serves everything itself, and that is enough for a few people and their agents. For
an install that many people visit from far away, its scripts, styles, and fonts can come
from a CDN. They are most of a first visit. Write them to a folder, and put that on a host
for static files, such as Cloudflare Pages:

```sh
mkdir files && docker run --rm ghcr.io/ubermuda/boardie:latest assets | tar x -C files
```

Use the same version as your server. Then set `BOARDIE_ASSETS_URL` to the address of that
folder. The host has to send `Access-Control-Allow-Origin: *`, which the `_headers` file in
the folder asks for on Cloudflare Pages and Netlify.

Before an update, put the files of the new version there. Boardie checks the address when it
starts, and every minute. While the files are missing or different, it serves its own. The
browser also refuses a changed script or style, and opens the page again with the files of
the server when it can't get the others. The CDN sees the addresses of your visitors, but
nothing of your boards.

### OpenID Connect

Use `BOARDIE_URL` followed by `/auth/oidc/callback` as the redirect address at your
provider. `BOARDIE_OIDC_ISSUER` has to be exactly the address that the provider gives
for itself, down to a slash at the end. It is the `issuer` on the page at that address
followed by `/.well-known/openid-configuration`.

Then each person connects the provider under Settings, You. Somebody who is invited can
also come in with it right away. Nobody else gets in. After a change to another provider,
connect the new one there.

You can also connect it without having a password. From then on you need the provider on
each new device, also on your local network. If you disconnect it again, you only get in on
your local network.

### Forgotten password

Without email, run `docker compose exec app boardie reset-password` for a link that
works once. It is for the owner. For somebody else, add their email address.

Agents and scripts keep their access when the password changes, unless you
[pause them](agents.md#pausing-one) with it.

## Update

Version 0.24.0 migrates the database. After that, 0.23.0 cannot start on it.
Keep the backup made before updating; going back requires restoring it.

```sh
scripts/backup
git pull    # the compose file can change too
docker compose pull && docker compose up -d
```

**Updating to 0.25.0 or later without an account?** Since 0.25.0, Boardie asks for a sign-in
when [Docker hides where a visit comes from](#no-sign-in-on-your-local-network), as Docker
Desktop always does. Without an account, you have nothing to sign in with. Before you update:

- If only your local network can reach Boardie, add `BOARDIE_ONLY_LOCAL=true` to `.env`. Don't
  do this if Boardie can be reached from the internet, because then anybody can get in.
- Otherwise, add an email and a password in the settings.

Already locked out? `docker compose exec app boardie reset-password` prints a link where you
choose a password.

To run the code you have instead of a published version, use `docker compose up -d --build`.
The image then offers that code for download at `/source.tar.gz`, as the license asks, with
your changes but without your settings: `.dockerignore` lists what goes in.

`BOARDIE_VERSION` in `.env` keeps you on one version, such as `0.1.0`. Without it
you get the latest release each time you pull.

Settings, under Updates, shows the version you run and has a button to look for a
newer one. It can also look once a day, which is off until you turn it on. The server
asks GitHub for the latest release and sends nothing about your install. Boardie never
installs an update by itself. "0.1.1 + 3 changes" is a copy that `just` built from
code that is newer than that release. A Docker image you build yourself doesn't know
which release it is based on, so there you only see what the latest one is.

### Check the signature

Images of versions after 0.13.0 are signed by GitHub. The signature shows that an image was
built from this repository's code and not changed since. To check one, use the
[GitHub command line](https://cli.github.com), signed in with any account:

```sh
gh attestation verify oci://ghcr.io/ubermuda/boardie:latest --repo ubermuda/boardie
```

It fails when there is no valid signature. This is optional, and Boardie runs without it.

### Go back

The database is brought up to date when the app starts, and an older version refuses to
start on it. In particular, 0.23.0 cannot use a database migrated by 0.24.0.
To go back, select the old image version and restore the pre-update backup with
`scripts/restore` before starting the old server. Changing the image alone is not enough.

A new major version of PostgreSQL can't read the old one's files. Make a
backup, change the version in `compose.yaml`, remove the old database volume,
and restore.

## Back up and restore

```sh
scripts/backup                    # saves in backups/<date and time>
scripts/restore backups/<folder>
```

A backup is two files, the database and the attachments, including
[what was removed](#removed-attachments) in the last 30 days. The app keeps running while
it is made. The script fails if the end of one of them is missing. Keep copies on another
machine, together with your `.env`. Copying the database's volume or the SQLite file while
the app runs doesn't make a usable backup.

Restoring replaces everything in the install. Files that were attached after the backup was
made go in the trash. It reads the whole backup first, and replaces
nothing if a part is missing. `scripts/check-backup backups/<folder>` only does that check.
To move to a new server, copy this folder with your `.env` and the backup there, then run
`scripts/restore`. Backups contain everything on your boards, so keep them private. A backup
goes back into the kind of database it came from.

These scripts cover the setups in `compose.yaml` and `compose.sqlite.yaml`. With your own
PostgreSQL, use its `pg_dump` and `pg_restore`; with S3, use your provider's copies.
When you restore only the database, attachments that were removed in the last 30 days come
back with it.

If you write your own backup command, use `docker compose exec -T`, as `scripts/backup` does:

```sh
docker compose exec -T app boardie backup >boardie.db
```

**Don't back up through `docker run` or `docker compose run`.** Some versions of Docker can
lose the end of the output when the container stops, without an error, and the backup is
then incomplete.

`scripts/check-install` tries all this on a copy that it removes afterwards.

### Removed attachments

Removing an attachment, or deleting its card, puts the file in the folder `trash` next to
`attachments`. Boardie deletes it after 30 days. The app doesn't show the trash. To delete
something for good right away, also delete it there.

Every database has its own ID, and Boardie only cleans up files that were attached with the
database it runs on. So starting it with an empty or an old database by mistake doesn't
remove any attachments. **This is new in 0.13.** Version 0.12.1 and older remove all files
that their database doesn't know, so never start them with another database and the files
of this one.

A restored backup has the same ID as the original. If you run both, for example to try
something, give the second one its own folder or S3 bucket.

## Move to the other database

This copies everything: boards, history, the account, agents, and their keys. The
attachments stay where they are. The old database keeps everything, so you can go back,
but it doesn't know what you added since.
If it is from an older version, its tables are brought up to date first, as when you
update the app.

From PostgreSQL to SQLite:

1. Update to the latest version, and run `scripts/backup`.
2. `docker compose stop app`
3. Add `COMPOSE_FILE=compose.sqlite.yaml` to `.env`.
4. Copy, with the database password from `.env`:

   ```sh
   docker compose run --rm app copy 'postgres://boardie:PASSWORD@db/boardie?sslmode=disable'
   ```

5. `docker compose up -d --remove-orphans`. This also removes the PostgreSQL container.
6. Look at your boards. When all is well, delete the old data with
   `docker volume rm boardie_db`.

From SQLite to PostgreSQL, do the same with these differences: in step 3, remove that line
and set `POSTGRES_PASSWORD`. In step 4, run:

```sh
docker compose run --rm -v boardie_data:/data/db app copy sqlite:/data/db/boardie.db
```

The old data is then in the volume `boardie_data`.

`copy` works between any two databases. It reads the one you name, writes to the one in
`BOARDIE_DATABASE_URL`, and refuses if that one already has boards or an account.

To run both afterwards, for example to try something out, give the new one its own copy of the
attachments too. Two servers with different databases must never share a folder or bucket
for them: each one removes the files that its own database doesn't know.
