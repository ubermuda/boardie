# The Zig server

After 0.24.0, new server features are written only in Zig. Releases come from `main`.
The server runs in Docker on Linux, Mac, and Windows.
The Go server remains to record saved answers, and `scripts/check` still tests it.
The command line tool, demo program, and beta admin program remain in Go.

The source is in `server/`, with integration tests in `server/tests/`.

## Build and check

The server runs only on Linux, so build and check it in Docker. `scripts/servers` starts a
container with a network of its own and publishes no ports, so several can run side by side
once the first has built the server:

```sh
scripts/servers scripts/check-zig.mjs
scripts/servers scripts/prove-zig-openapi.mjs
scripts/servers scripts/check-zig.mjs same-proof
scripts/servers scripts/check-go.mjs
node scripts/check-update.mjs go
node scripts/check-update.mjs latest
scripts/check-install
```

The default Zig gate runs its unit and fuzz-seed tests, saved Go answers, first-password
races (`moment`), broken external answers, broken HTTP, asset URLs, resource isolation
(`shares`), Go integration tests on SQLite and PostgreSQL, and two-server event delivery.
The existing Go-only exclusions remain: the log-reading test on both databases, and
the second-server-on-one-SQLite-file test on SQLite.

`planted.mjs` checks the fuzzers by changing a copy of the code. `hosted.mjs` only fills
the PostgreSQL seed for `churn.mjs`; it no longer runs the Rust load program or measures
speed. Use these on an otherwise idle machine. The initial Rust server, Rust load driver,
patches, and comparison reports remain available on the remote comparison branches.

Inside the container, from `server/`, `zig build -Doptimize=safe -Dweb=<absolute web build directory> -Dlibraries=<absolute library directory>`
builds the server on Linux; `zig build test` with the same paths runs its tests.
The `server/libraries` script downloads the pinned C sources. `-Dversion` and `-Dcommit`
identify a release; `-Dtesting` enables the settings used by Go integration tests.
Keep production safety checks enabled. The standalone server Dockerfile also rejects
an executable built without them.

## API description

Edit `web/openapi.json` by hand, then regenerate TypeScript types with `npm run types`
in `web/`. `just generate` only regenerates SQL. The OpenAPI test compares every
method and path with `Route`, the same enum used to dispatch buffered and streaming
requests. It rejects missing, unknown, and duplicate calls. Placeholders are matched
by position; their documentation names need not match an implementation variable.
The scope is the public `/api/v1` API, including uploads and event streams, as before.
MCP, OAuth, health checks, and web pages are separate protocols or resources.

The reserved `scripts/check` still compares Go's generated description byte for byte
with this file. Its contents have not changed in this step, and the byte-for-byte comparison
also runs in `scripts/check-go.mjs`. Another branch must retire that
comparison before a new Zig-only operation can be documented. Do not regenerate the
hand-edited file to work around that gate.

## Record Go answers once

The committed fixture records the Go server from this checkout at the commit
named in the file. To record it again from a fresh synthetic install:

```sh
scripts/servers scripts/record-zig-answers.mjs
```

It builds the current checkout's Go server and creates a fresh synthetic install with
the original seed workload. It records all calls in `check.mjs`, all three live streams,
and all database rows checked previously, including the integrity check. It writes
`server/tests/go-answers.json.br` (JSON compressed with Brotli). Review and commit that file; never construct it
by hand. The recording command is never part of a release check.

The file contains a compressed SQLite seed, seed IDs and timestamps, the source commit,
and expected answers. Recording removes sessions, signing secrets, and trusted browser
records, replaces the API key with a fixed test value, and vacuums the database before
saving it. The only password hash belongs to the disposable example.com test account.
No production data or credentials are read. Both recording and replay start from that
sanitized seed and sign in freshly.

Replay starts only Zig. Seed times are shifted by the elapsed time since recording to keep their ages,
ordering, retention, and `showDays` meaningful, then mapped back exactly for comparison. New IDs, times, picture
keys, and tokens use the existing normalization. Response status, selected headers,
JSON, page content, ordering, stream contents, row values, and counts stay strict.
The pre-existing treatment of library-worded validation errors and picture encodings
is unchanged. A web build change can legitimately change saved page content; review
that difference instead of hiding asset names or arbitrary response fields.

`same-proof` first replays the genuine fixture, then changes one saved status in a
temporary copy and requires exactly one difference. `prove-zig-openapi.mjs` first runs
the positive test, temporarily removes a call from the actual JSON file, then adds an
unknown call, requiring the corresponding failure each time. It restores the file
and reruns the positive test. Run both proofs after changing the comparison tests.

The historical Go/Zig measurements are kept in [the benchmark guide](benchmarks.md#go-and-zig-comparison-december-2026).

## How the server works

The architecture and compatibility notes below were retained from the earlier Zig
implementation guide. These notes describe the implementation and historical differences; use the
checks above to validate a change.

It does what the Go server does, several people and several teams (`BOARDIE_TEAMS`) with their limits and confirmed email addresses (ADR-022), and the seats and invites of a hosted beta (ADR-023), links, "For you", and pausing a team included: signing in, OpenID Connect, agents that are
approved in the browser, MCP, attachments in a folder or S3 with previews, email, the check for
updates, pictures from Gravatar, the reference at `/api`, `/agents.md`, both databases with their migrations, and the server's
own commands. It takes over a database that the Go server made. It uses no Zig library but the standard
one, so what a library does in Go had to be written here.

What reads something from outside is in modules of its own, which don't know the rest of the server. Each
has fuzz tests in its `fuzz.zig`:

- `text/`: words, trimming, and lengths, as Go counts them.
- `address/`: `url.zig` reads addresses the way Go does. `network.zig` says which are private.
- `body/`: reads what a request sends along, or an answer. The standard library's reader can be made to crash.
- `request/`: the headers, address, and form of a request, where it ends, and how long it may take to come.
- `pictures/`: makes small versions of pictures. PNG and GIF are read in Zig, and JPEG, WebP, and the colors in photos with
  C libraries, whose paths the fuzzer can't see, so it damages the small pictures in `seeds/`.
- `passes/`: what says who somebody is. `token.zig` checks the tokens of a sign-in provider, `gob.zig` reads sessions
  from the Go server, `description.zig` what a program says about itself at its web address, and `url.zig` where a
  browser may be sent.
- `outside/`: asks other servers. `apart.zig` does that in a small process of its own for each question,
  so the server doesn't depend on what they answer. In it, `fetch.zig` has a time limit and no way into
  the private network, `titles.zig` asks a page that a card links to for its title, with the same rules as
  Go, `s3.zig` keeps files in S3, and `smtp.zig` gives emails to a mail server. `page.zig` finds the title in a
  page, whatever letters it is written in. `entities.txt` has the names of characters in HTML, from Go's library.
- `odd/`: numbers and pieces of text at the edges, for the fuzz tests.

The rest is in the server's `src` directory:

- `stream.zig`: live updates for everybody with one thread, through epoll, so it only runs on Linux. An
  event only goes through those who are on its board. What another server saved is read from the database
  once for everybody. Each team has its own events, with their own numbers.
- `signs.zig`: who is writing or thinking on a card right now, only in memory.
- `browsers.zig`: which browsers are really somebody's, and who has to ask the owner.
- `lobby.zig`: keeps all connections that wait with one thread, and gives a request to a thread once all
  of it is there. An answer that isn't taken at once goes back there too.
- `spares.zig`: threads that wait for the next request, and give back their memory when none comes.
- `lanes.zig`: what each person can have under way at a time, and whose picture is next.
- `room.zig`: the memory of a request, which gives back large pieces early.
- `cdn.zig`: lets pages load their files from another address.
- `old.zig` and `stat.c`: what Linux before 4.11 needs, which the standard library doesn't run on.
- `postgres.zig`: talks to PostgreSQL through libpq, which it loads when it starts.
- `oidc.zig`: OpenID Connect. The cryptography is the standard library's.
- `oauth.zig`: gives agents their codes and tokens.
- `mcp.zig`: the protocol, and the descriptions of the tools, made from the types of their functions.
- `files.zig`: attachments in a folder or S3.
- `storage.zig`: how much a team may store, added up in memory.
- `beta.zig`: everything that only a hosted beta needs. The rest only knows it as a `Door`, as in Go.
- `gravatar.zig`: the picture that somebody keeps at Gravatar.
- `mail.zig`: writes the emails.
- `reference.zig`: serves the hand-edited API description and checks its calls against the route enum.
- `migrate.zig`: runs the Go server's migrations.

What is not the same:

- It takes over the sessions of people and the access of approved agents from Go, but Go doesn't take them back:
  a rollback requires the pre-update backup, which also restores their old access. An agent that was
  just being approved during the update has to ask again.
- The program for the command line (`boardie list` and so on), and `boardie openapi`, only exist in Go.
- It only takes keys written as in the description of the API. Go also takes `Name` for `name`.
- Codes for boards from names in other than Western and Central European letters.
- With several servers on one PostgreSQL, a comment that comes in through another server doesn't end the sign
  that its author is writing. It goes away by itself.
- A file under 64 KB is read before it is checked whether somebody may add it.
- Titles of pages: none for an address with letters outside ASCII in its host, for a page that only speaks
  HTTP/2, or for one in UTF-16 or ISO-2022-JP. The link is then named after its site. When the address
  of this install has such letters, no page with an `xn--` address is asked. Broken text in Chinese,
  Japanese, or Korean encodings can look different. At most 4 pages are asked at a time for each person, and 32 for everybody.
- Email: only the usual ways to sign in to a mail server.
- `licenses.txt` lists what is in the Go server, followed by what is only in this one.
- It has limits that Go doesn't have, to keep its memory small: 10,000 connections that wait, 10,000 that
  follow, 256 requests at a time, and 192 MB for all of them together. Too large for that moment means
  waiting up to 15 seconds, and then the answer to try again. When too many wait, the oldest have to go.
  News that waits for those who follow takes 64 MB at most, and whoever reads none of it is let go.
  Without signing in, 64 KB is the most a request can send. Only 16 requests of strangers, 32 others, and 64
  for S3 wait for another server at a time, and 25 strangers for a password to be
  checked, as in Go.
- What one person can have under way (ADR-021) is 32 changes at a time here instead of 32 MB of them, and
  the same 32 for messages over MCP. An answer that takes more than 64 MB while it is made waits for others
  like that.
- At most 64 people can download their data at the same time, and the connection ends after a download. The
  small picture in it isn't the same file as Go's.
- `list_archive` over MCP takes an empty `before` for none.
- Whoever takes an answer slowly can do so for as long as it takes, but at least 32 KB each minute. Go has
  no such limit for files.
- The address of an agent's description can't have a dot at the end of its host, and its name no zero byte.
- **It is less safe than Go.** In Go, reading memory that was given back is impossible. Here it happened
  twice during the work, both times in the live updates. A first review found four ways to stop the server
  from outside, three of them without signing in, and looking further found a few more. A second one, about
  memory, found eight, of which three could use up all of it. A third one found a crash and two ways to make
  everybody wait. They are fixed, and `broken.mjs` tests what came from outside. `shares.mjs` tests that nobody can slow down somebody else. The program is built with safety checks (`safe`): a wrong index or a number that
  gets too large stops it, instead of going on with the wrong memory. That doesn't catch everything. The
  image can't be built from a program without them.

The fuzz tests (`just fuzz both`, `fuzz/README.md`) send the same random and broken input to
both servers and compare the answers. They found about 15 small differences, all fixed but the ones above.

The earlier guide reported that all but two Go app tests passed with SQLite, and
all but one with PostgreSQL. The excluded cases read the Go log or need a second
server on one SQLite file. Those results have not been revalidated after this move.

### Another version of Zig

Zig has no 1.0 yet, and a new version can change the language and the standard library. The earlier guide reported builds with 0.17.0 and
0.17.1; those builds have not been rerun for this transition. To build with 0.16.0 it takes other code in about 25 of what were then 7,100 lines:

- Reading the fields of a type (`@typeInfo`): `boards`, `main`, `mcp`, `postgres`, and `sqlite`.
- Numbers to enums (`@fromBackingInt`): `fetch`, `main`, and `model`.
- The standard library: the name in an address (`fetch`), checking RSA signatures (`oidc`), and waiting
  with a time limit (`live`). Only the last has no direct replacement in 0.16.
- Names in `build.zig`.

What will break next is most likely the same: `std.Io` for the network, threads, and time, which 0.16
added and most files use, then `std.http`, `std.crypto`, and `@typeInfo`. The rules for boards, the SQL, and
the calls to SQLite and libpq hardly depend on the version.
