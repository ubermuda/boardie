# ADR-003: Each feature is written once, in a module

- Status: Accepted
- Date: 2026-12-23
- Decided by: the owner. The modules themselves were chosen while building.

## Why it came up

The same things can be done in the web app, through the API, and through MCP. Later there
may be plugins, more people on one install, and a hosted version.

## Decision

The server is modular and follows domain-driven design. A module holds the rules, and the
API and MCP are thin layers over it. The web app uses the public API and has no private
one, so the two can't drift apart. The command line tool is a client of that API too.

Modules use each other only through public functions and events. Plugins are meant to
start from those events, and get an interface only for what events can't do.

## What follows

- A rule never goes in the API, MCP, or the command line tool.
- Every change publishes an event, also when nothing in Boardie needs it yet.
- `CLAUDE.md` lists the modules, and the places a new feature has to reach.
