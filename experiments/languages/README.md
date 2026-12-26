# The server in Go, Rust, and Zig

An experiment, not part of the app: the core of the server written again in Rust and in Zig, to
see how much faster and smaller it gets. The core is opening boards and cards, changing them, and
live updates, for the same database, API, and web app. Signing in, MCP, email, attachments, and
the settings only exist in the Go server. The Zig version goes further: see below.

- `rust/`: axum, tokio, and rusqlite.
- `zig/`: only the standard library, SQLite, and PostgreSQL's own C library, with a thread for each
  connection.
- `patches/`: other versions of the Go server. `go-c` uses the C version of SQLite in place of the one
  translated to Go. `go-tuned` keeps prepared statements, and makes the text of an event once instead
  of once for everybody who follows.
- `load/`: asks for things and measures.
- `check.mjs`: makes the same 148 calls to the Go server and another one, and compares every answer, the
  live stream, and what is in the database afterwards.
- `bench.mjs` and `report.mjs`: the measurements.

## Running it

Build the web app first (`npm run build` in `web/`). Programs go in `out/bin/<name>`.

    go build -trimpath -ldflags "-s -w" -o experiments/languages/out/bin/go ./cmd/boardie   # in the repository
    cargo build --release                                                                    # in rust/ and load/
    zig build -Doptimize=fast -Dsqlite=<folder with sqlite3.c> -Dweb=<path to internal/web/dist>   # in zig/, Zig 0.17.1
    node seed.mjs
    node check.mjs rust
    node bench.mjs 5 go rust zig && node report.mjs

`load` goes in `out/load`. The folder with `sqlite3.c` can be that of the libsqlite3-sys package that Cargo
downloaded.

Go's own tests can run against another server. It starts on a database that the Go app made, so the
tests that reach into the Go app itself (its clock, its log, or its network) fail:

    BOARDIE_TEST_SERVER=<program> BOARDIE_TEST_DATABASE=sqlite go test ./internal/app

`BOARDIE_TEST_POSTGRES_URL` uses a PostgreSQL that already runs, instead of starting one in Docker.

## How far the Zig version goes

It also has the parts most likely to be a problem: signing in with a password, sessions, keys for
agents, the local network setting, limits on requests, OpenID Connect, agents that are approved in the
browser (OAuth), MCP in both versions, and PostgreSQL. It uses no Zig library but the standard one.
What a library does in Go had to be written here:

- `postgres.zig`: talks to PostgreSQL through libpq, which it loads when it starts.
- `oidc.zig`: OpenID Connect, with the check of signatures. The cryptography is the standard library's.
- `oauth.zig`: gives agents their codes and tokens.
- `mcp.zig`: the protocol, and the descriptions of the tools, made from the types of their functions.
- `fetch.zig`: requests to other servers, with a time limit and no way into the private network.
- `access.zig`, `limits.zig`, and `network.zig`: sessions, limits, and who is on the local network.

It leaves out attachments with their previews and MCP tools, email, the check for updates, the reference
at `/api`, `/agents.md`, and migrations: the Go app has to make the database. Sessions from the Go
server don't work, so people sign in once more. It has to be the only server on its database. Nobody
has reviewed its security.

### Another version of Zig

Zig has no 1.0 yet, and a new version can change the language and the standard library. With 0.17.0 and
0.17.1 the same code builds. To build with 0.16.0 it takes other code in about 25 of 7,100 lines:

- Reading the fields of a type (`@typeInfo`): `boards`, `main`, `mcp`, `postgres`, and `sqlite`.
- Numbers to enums (`@fromBackingInt`): `fetch`, `main`, and `model`.
- The standard library: the name in an address (`fetch`), checking RSA signatures (`oidc`), and waiting
  with a time limit (`live`). Only the last has no direct replacement in 0.16.
- Names in `build.zig`.

What will break next is most likely the same: `std.Io` for the network, threads, and time, which 0.16
added and 12 of the 19 files use, then `std.http`, `std.crypto`, and `@typeInfo`. The rules for boards, the SQL, and
the calls to SQLite and libpq hardly depend on the version.

## What the Rust version leaves out

Besides the parts named above: the limit on requests, signing in without a password on a local network, the
notice about updates, and reading what is in a session. The Zig version notices only at the next
heartbeat, after at most 15 seconds, that somebody who follows is gone.
