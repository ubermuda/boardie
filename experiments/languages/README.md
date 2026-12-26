# The server in Go, Rust, and Zig

An experiment, not part of the app: the core of the server written again in Rust and in Zig, to
see how much faster and smaller it gets. The core is opening boards and cards, changing them, and
live updates, for the same database, API, and web app. The Rust version stops there. The Zig version
does all that the Go server does, for a comparison of two complete servers: see below.

- `rust/`: axum, tokio, and rusqlite.
- `zig/`: the standard library and a few C libraries (SQLite, libpq, and three for pictures), with a
  thread for each connection, and one thread for all live updates.
- `patches/`: other versions of the Go server. `go-c` uses the C version of SQLite in place of the one
  translated to Go. `go-tuned` keeps prepared statements, and makes the text of an event once instead
  of once for everybody who follows.
- `load/`: asks for things and measures.
- `check.mjs`: makes the same 194 calls to the Go server and another one, and compares every answer, the
  live stream, and what is in the database afterwards.
- `bench.mjs` and `report.mjs`: the measurements.
- `hosted.mjs`: what it takes to run Boardie for many others: 1,000 people on one server with
  PostgreSQL, or a small server for each.

## Running it

Build the web app first (`npm run build` in `web/`). Programs go in `out/bin/<name>`.

    go build -trimpath -ldflags "-s -w" -o experiments/languages/out/bin/go ./cmd/boardie   # in the repository
    cargo build --release                                                                    # in rust/ and load/
    ./libraries && zig build -Doptimize=fast -Dweb=<path to internal/web/dist>                # in zig/, Zig 0.17.1
    node seed.mjs zig
    node check.mjs zig
    node bench.mjs 5 go zig && node report.mjs
    POSTGRES=postgres://postgres@127.0.0.1:5432 node hosted.mjs many 2 go@200 zig
    node hosted.mjs small go zig

`load` goes in `out/load`. `zig/libraries` downloads the C libraries. `-Dversion` and `-Dcommit` say which
version it is: `check.mjs` only finds no difference when they are those of the Go program. The top of
`zig/Dockerfile` says how to make an image, and `-Dtesting` listens to what Go's tests set.

Go's own tests can run against another server. It starts on a database that the Go app made, so the
tests that reach into the Go app itself (its clock, its log, or its network) fail:

    BOARDIE_TEST_SERVER=<program> BOARDIE_TEST_DATABASE=sqlite go test ./internal/app

`BOARDIE_TEST_POSTGRES_URL` uses a PostgreSQL that already runs, instead of starting one in Docker.

## How far the Zig version goes

It does what the Go server does, several people included: signing in, OpenID Connect, agents that are
approved in the browser, MCP, attachments in a folder or S3 with previews, email, the check for
updates, the reference at `/api`, `/agents.md`, both databases with their migrations, and the server's
own commands. It takes over a database that the Go server made. It uses no Zig library but the standard
one, so what a library does in Go had to be written here:

- `stream.zig`: live updates for everybody with one thread, through epoll, so it only runs on Linux.
- `postgres.zig`: talks to PostgreSQL through libpq, which it loads when it starts.
- `oidc.zig`: OpenID Connect, with the check of signatures. The cryptography is the standard library's.
- `oauth.zig`: gives agents their codes and tokens.
- `mcp.zig`: the protocol, and the descriptions of the tools, made from the types of their functions.
- `fetch.zig`: requests to other servers, with a time limit and no way into the private network.
- `files.zig`: attachments in a folder or S3. `image.zig`: previews.
- `mail.zig`: email over SMTP.
- `reference.zig`: the description of the API, made from the same types.
- `migrate.zig`: runs the Go server's migrations.

What is not the same:

- People sign in once more, and agents that were approved in the browser are approved once more: Go
  libraries keep sessions and those tokens in their own way. Keys go on working.
- The program for the command line (`boardie list` and so on), and `boardie openapi`, only exist in Go.
- Codes for boards from names in other than Western and Central European letters.
- Email: only the usual ways to sign in to a mail server.
- `licenses.txt` lists what is in the Go server, not the C libraries.
- **Nobody has reviewed its security.** In Go, reading memory that was given back is impossible. Here it
  happened twice during the work, both times in the live updates.

Of Go's tests of the app, 74 of 76 pass on it with SQLite, and 75 with PostgreSQL. The others read the log
of the Go program, or need a second server on one SQLite file.

### Measured

On December 26, 2026, both servers complete, on the same machine. Go has a memory limit of 32 MB, as in its
image, and in brackets one of 200 MB where that makes a difference.

| | Go | Zig |
| --- | --- | --- |
| Memory, just started | 37 MB | 6 MB |
| Memory, after opening large boards | 66 MB | 18 MB |
| Memory, 500 people following | 86 MB (94) | 20 MB |
| Opening a board with 1,000 cards | 7.5 ms | 4.9 ms |
| Changing a card, SQLite on disk | 0.94 ms | 0.30 ms |
| A change reaches all of 500 people | 57 ms (9) | 4 ms |
| 1,000 people with 1,000 boards on PostgreSQL, 300 requests a second | can't keep up (4.5 to 5.2 ms, 123 MB) | 3 ms, 26 MB |
| Each of 20 small servers, after some use | 18 MB | 2 MB |
| Smallest container that opens 1,000 cards | 32 MB | 12 MB |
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
