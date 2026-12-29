# Fuzz tests

They send random and broken input to a running server, and check that it copes.

```sh
just fuzz                            # the Zig server, for a minute
just fuzz zig --seconds 600          # the Zig server, for 10 minutes
just fuzz both                       # the same to both, and compares their answers
just fuzz go uploads links           # only some parts
just fuzz-code                       # the functions that read text, without a server
```

`just fuzz-code` runs the web text tests and the Zig fuzzers for board codes,
excerpts, and edits. Pass a duration in seconds, for example `just fuzz-code 30`.
Zig finishes the current batch of inputs before stopping.

Only Docker, Node, and `just` are needed. The Zig server comes from this checkout,
and building it takes a few minutes the first time.
`BOARDIE_ZIG_SOURCE` takes a folder with another version of it. That has to be without the
container, on Linux: `node fuzz/run.mjs zig`.

| Part | What it does |
| --- | --- |
| `api` | Calls everything in the API and all MCP tools, with values made from their descriptions, and some that don't fit |
| `text` | Saves odd text in titles, descriptions, and comments, and reads it back |
| `links` | Opens damaged addresses, and tries to get in or to send people to another site |
| `uploads` | Uploads damaged pictures, odd names, and broken forms |
| `http` | Damages the requests themselves |

It is wrong when a server stops, answers 500, takes too long, uses over 300 MB, logs an error,
leaves a damaged database, lets somebody in, or gives an answer that the API doesn't
describe. With `both`, also when the answers differ. "Looser" is only shown: Zig's JSON
library takes a few things that Go refuses, such as a list of numbers for a text.

## When something is wrong

Each run is different, and starts with the seed it uses. Everything wrong is shown with the
command that repeats that round, and all its requests are saved in `fuzz/out`. Fix it, and
add a normal test for it.

This repository is public. If what you found lets somebody see, change, or break what they
shouldn't, don't put it in an issue or a pull request: see [SECURITY.md](../SECURITY.md).

`--database` takes the address of an empty PostgreSQL database. It refuses more than SQLite,
so run it on both.

## Adding to it

New parts of the API and new MCP tools are included by themselves. For something that takes
input in another way, add a part: a file with a `round` function, and its name in `run.mjs`.
