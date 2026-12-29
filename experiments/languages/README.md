# The server in Go, Rust, and Zig

An experiment, not part of the app: the core of the server written again in Rust and in Zig, to
see how much faster and smaller it gets. The core is opening boards and cards, changing them, and
live updates, for the same database, API, and web app. The Rust version stops there. The Zig version
does all that the Go server does, for a comparison of two complete servers: see below.

- `rust/`: axum, tokio, and rusqlite.
- `zig/`: the standard library and a few C libraries (SQLite, libpq, and three for pictures),
  with threads for requests, one for all connections that wait, and one for all live updates.
- `patches/`: other versions of the Go server. `go-c` uses the C version of SQLite in place of the one
  translated to Go. `go-tuned` keeps prepared statements, and makes the text of an event once instead
  of once for everybody who follows.
- `load/`: asks for things and measures.
- `check.mjs`: makes the same 450 calls to the Go server and another one, and compares every answer, the
  live stream, and what is in the database afterwards.
- `moment.mjs`: connects agents under a picked name while that person adds their first password,
  and changes a password twice at once.
- `broken.mjs`: sends the server what no program would send, over a raw socket: 103 requests with
  the answer each should get, the same ones cut off early, thousands with random damage, and crowds of
  connections that stop halfway. The server has to go on, also for others, without using too much
  memory. `DATABASE` makes it use a copy of the data in PostgreSQL.
- `answers.mjs`: broken answers of another server that the server asks, over HTTP and with broken
  certificates, and hundreds with random damage. The server has to go on.
- `planted.mjs`: puts one mistake at a time in a copy of the Zig server, and checks that its fuzz test
  finds it. A new fuzz test needs a mistake here.
- `assets.mjs`: pages that load their files from another address (`BOARDIE_ASSETS_URL`).
- `bench.mjs` and `report.mjs`: the measurements.
- `two.mjs`: two servers on one PostgreSQL. Whoever follows one hears what happens on the other.
- `churn.mjs`: whether everybody gets each event once while thousands come and go, and while people are
  put on a board and taken off it.
- `update.mjs`: an update from a release with the Go server, with its compose files, and going back to a backup.
- `hosted.mjs`: what it takes to run Boardie for many others: 1,000 people on one server with
  PostgreSQL, or a small server for each.

## Running it

Build the web app first (`npm run build` in `web/`). Programs go in `out/bin/<name>`.

    go build -trimpath -ldflags "-s -w" -o experiments/languages/out/bin/go ./cmd/boardie   # in the repository
    cargo build --release                                                                    # in rust/ and load/
    ./libraries && zig build -Doptimize=safe -Dweb=<path to internal/web/dist>                # in zig/, Zig 0.17.1
    zig build test -Dweb=<the same>                                                          # all tests
    zig build test-outside                                                                   # those of one module
    zig build test-outside --fuzz=1M                                                         # with a million odd inputs. For passes, 10K
    node planted.mjs
    node seed.mjs zig
    node check.mjs zig
    node broken.mjs zig 20000
    node answers.mjs zig
    node assets.mjs zig
    node bench.mjs 5 go zig && node report.mjs
    POSTGRES=postgres://postgres@127.0.0.1:5432 node hosted.mjs many 2 go@200 zig
    node hosted.mjs small go zig
    POSTGRES=postgres://postgres@127.0.0.1:5432 node two.mjs zig
    POSTGRES=postgres://postgres@127.0.0.1:5432 node churn.mjs zig 20

`load` goes in `out/load`. `zig/libraries` downloads the C libraries. `-Dversion` and `-Dcommit` say which
version it is: `check.mjs` only finds no difference when they are those of the Go program. The top of
`zig/Dockerfile` says how to make an image, and `-Dtesting` listens to what Go's tests set.

Go's own tests can run against another server. It starts on a database that the Go app made, so the
tests that reach into the Go app itself (its clock, its log, or its network) fail:

    BOARDIE_TEST_SERVER=<program> BOARDIE_TEST_DATABASE=sqlite go test ./internal/app

`BOARDIE_TEST_POSTGRES_URL` uses a PostgreSQL that already runs, instead of starting one in Docker.

## How far the Zig version goes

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

The rest is in `src`:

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
- `reference.zig`: the description of the API, made from the same types.
- `migrate.zig`: runs the Go server's migrations.

What is not the same:

- It takes over the sessions of people and the access of approved agents from Go, but Go doesn't take them back:
  after going back without a backup, people sign in and approve agents once more. An agent that was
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

Of Go's tests of the app, all but two pass on it with SQLite, and all but one with PostgreSQL. The others read the log
of the Go program, or need a second server on one SQLite file.

### Measured

On December 26, 2026, both servers complete, on the same machine. Go has a memory limit of 32 MB, as in its
image, and in brackets one of 200 MB where that makes a difference. Zig has its safety checks on, except in
the rows with a *, which were measured without them. They cost up to 15% of the speed.

| | Go | Zig |
| --- | --- | --- |
| Memory, just started | 37 MB | 7 MB |
| Memory, after opening large boards | 66 MB | 19 MB |
| Memory, 500 people following | 86 MB (94) | 21 MB |
| Opening a board with 1,000 cards | 7.7 ms | 5.9 ms |
| Changing a card, SQLite on disk * | 0.94 ms | 0.30 ms |
| A change reaches all of 500 people | 57 ms (9) | 5 ms |
| 1,000 people with 1,000 boards on PostgreSQL, 300 requests a second * | can't keep up (4.5 to 5.2 ms, 123 MB) | 3 ms, 26 MB |
| Each of 20 small servers, after some use | 18 MB | 2 MB |
| Smallest container that opens 1,000 cards * | 32 MB | 12 MB |
| Program | 50 MB | 9 MB |
| Image to download | 20 MB | 12 MB |

Two things to know when comparing. Go gives everybody who follows a goroutine of their own, and the Zig
server first had a thread for each: then it used about as much memory as Go with 1,000 people. Most of the gain
there is from following with one thread, which could be done in Go too. And Zig sends pages that are 7 to
19% larger, because it compresses them less.

### Another version of Zig

Zig has no 1.0 yet, and a new version can change the language and the standard library. With 0.17.0 and
0.17.1 the same code builds. To build with 0.16.0 it takes other code in about 25 of what were then 7,100 lines:

- Reading the fields of a type (`@typeInfo`): `boards`, `main`, `mcp`, `postgres`, and `sqlite`.
- Numbers to enums (`@fromBackingInt`): `fetch`, `main`, and `model`.
- The standard library: the name in an address (`fetch`), checking RSA signatures (`oidc`), and waiting
  with a time limit (`live`). Only the last has no direct replacement in 0.16.
- Names in `build.zig`.

What will break next is most likely the same: `std.Io` for the network, threads, and time, which 0.16
added and most files use, then `std.http`, `std.crypto`, and `@typeInfo`. The rules for boards, the SQL, and
the calls to SQLite and libpq hardly depend on the version.

## What the Rust version leaves out

Besides the parts named above: the limit on requests, signing in without a password on a local network, the
notice about updates, reading what is in a session, and all that came with several people.
