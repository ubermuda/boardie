# The server in Go, Rust, and Zig

An experiment, not part of the app: the core of the server written again in Rust and in Zig, to
see how much faster and smaller it gets. The core is opening boards and cards, changing them, and
live updates, for the same database, API, and web app. Signing in, MCP, email, attachments, and
the settings only exist in the Go server.

- `rust/`: axum, tokio, and rusqlite.
- `zig/`: only the standard library and SQLite, with a thread for each connection.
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

## What the Rust and Zig versions leave out

Besides the parts named above: the limit on requests, signing in without a password on a local network, the
notice about updates, and reading what is in a session. The Zig version notices only at the next
heartbeat, after at most 15 seconds, that somebody who follows is gone.
