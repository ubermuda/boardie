# PDR-003: Agents can do everything on boards

- Status: Replaced by [PDR-016](../pdr-016-read-only-agents.md)
- Date: 2026-12-23
- Decided by: the owner. The limits were chosen while building.

## Why it came up

Agents could get access to cards only, or a choice of access for each connection.

## Decision

An agent or script can do everything the person can do on boards, including deleting them.
Each has its own name and key, so the history tells who did what, and one can be cut off
without the others. A key works for both the API and MCP, because the app doesn't need to
know if an agent or a script is using it.

The limits:

- Only the person manages agents, scripts, and sign-in.
- An agent approved in the browser for MCP can't use the API with that approval. The
  command line asks for all of the app.

## Turned down

- Access to cards only: agents couldn't set up a board.
- Choosing the access for each connection: safer, but an extra step in the setup.

## What follows

The page where an agent is approved has to say so: it will be able to view, change, and
delete anything on the boards.
