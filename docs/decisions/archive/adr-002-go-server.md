# ADR-002: The server is written in Go

- Status: Replaced by [ADR-028](../adr-028-zig-server.md)
- Date: 2026-12-23
- Decided by: the owner

## Why it came up

Low use of resources and an easy install are main goals of Boardie.

## Decision

Go. It gives a small container and low memory use, and is quicker to develop in than Rust.
Good existing libraries are used before writing our own.

## Turned down

- TypeScript: one language for the server and the web app, but it uses more memory.
- Rust: uses the least, but is slower to build with and harder for others to contribute to.

## What follows

The server and the web app are in different languages. The command line tool is part of the
same Go code.
