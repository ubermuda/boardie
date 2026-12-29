# ADR-028: New server features are written only in Zig

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner

## Why it came up

After release 0.24.0, the owner chose the complete Zig server as the server on `main`.
Keeping two implementations for every new server feature would duplicate the work.
This replaces [ADR-002](archive/adr-002-go-server.md).

## Decision

Put the Zig server in `server/` and its integration tests in `server/tests/`. Build
release images from `main`, with safety checks enabled. New server features go only
in Zig. The server runs in Docker on every system, including Mac and Windows.
The owner dropped server installs without Docker on 2026-12-29.
Keep the Go server to record saved answers.
On 2026-12-29 the owner retired automated tests of Go programs. Keep the
integration harness written in Go to test Zig, including PostgreSQL 15–19.
The beta admin program and its tests are in Zig. The CLI and demo remain in Go. The CLI remains available
for Mac, Windows, and Linux.

Edit `web/openapi.json` by hand and test its methods and paths against the actual
Zig route table, in both directions. Save the current Go answers once, with a
synthetic seed, so compatibility checks do not need a running Go reference server.

## Turned down

- Continuing to implement server features in both languages: the owner requested
  a single implementation after 0.24.0.
- Keeping server installs without Docker: the owner chose Docker on every system.
- Deleting the Go server in this step: saved answers are recorded from it, and
  `scripts/check` still tests it.

## What follows

Keep every release check, including malformed input, isolation, safe builds, and
updating both kinds of database. The manual real-MCP-client update check stays.
Memory safety still needs special care in Zig; the server guide records the limits
and known differences. The original comparison code remains on the remote branches.

The reserved Go check still compares its generated OpenAPI with the hand-edited
file. A separate branch owns that gate change. Until then, it must stay passing;
do not hide a new operation to satisfy it.
