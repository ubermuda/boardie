# ADR-029: Run integration tests and tooling without a Go toolchain

- Status: Accepted
- Date: 2026-12-29
- Decided by: the owner

## Why it came up

[ADR-028](adr-028-zig-server.md) kept a second server to record answers and
compare web assets. Its source and build dependencies were still needed for
checks, even after every shipping program moved to Zig.

## Decision

Remove the Go programs, generated query bindings, and modules. Write the
integration suite and remaining compiled tools in Zig. Keep the migrations,
saved answers, and tests of upgrades from published versions. Compare the
exported assets with the web build that went into the server.

## Turned down

Building the historical server from source on each runner would retain a
second toolchain. Use published images pinned by digest for the two update
baselines. Existing historical data formats still have to work.

## What follows

Exercise the same scenarios on SQLite and PostgreSQL 15 through 19. Keep
private helper tests with their Zig modules. Test fixtures are available only
in testing builds. Update the latest release tag, commit, and digest together.
