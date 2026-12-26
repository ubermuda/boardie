# PDR-016: An agent can do everything on boards, or only read them

- Status: Accepted. Replaces [PDR-003](archive/pdr-003-agents-can-do-everything.md).
- Date: 2026-12-25
- Decided by: the owner. The details were chosen while building.

## Why it came up

Every agent could do everything on boards. A program that only listens for changes, with
`boardie watch`, still had access to change and delete every board.

## Decision

An agent or script has one of two kinds of access: full, or read-only. Full access is
everything the person can do on each board, including deleting it, except sharing it
([PDR-021](pdr-021-several-people.md)). With read-only access it
sees the same, and changes nothing.

- The owner chooses when approving an agent or creating a key, and can change it later in
  Settings. That holds from the next request, without connecting again.
- An agent can ask for read-only access when it connects, with `boardie login --read-only`
  or the OAuth scope `read`. The page then starts with that choice. What it gets is what
  the owner picks there.
- An agent can't change its own access. It is kept with the agent and not in its tokens,
  so renewing them changes nothing.
- Agents that connected before keep full access.

What PDR-003 said about the rest still holds:

- Each agent has its own name and key, so the history tells who did what, and one can be
  cut off without the others. A key works for both the API and MCP.
- Only the person manages agents, scripts, and sign-in.
- An agent approved in the browser for MCP can't use the API with that approval. The
  command line asks for all of the app.

## Turned down

- Access for each board, or to cards only: nobody asked for it, and it makes the approval
  harder to understand.
- Read-only as the first choice for everyone: most agents are connected to change things.
- Hiding the tools that change something from an agent that can only read: agents keep the
  list from when they connected, so another access would need a new connection. A refusal
  also says what to do about it.

## What follows

Refusing is the default. Over the API only a GET passes, and over MCP only a tool marked as
reading, so a GET must never change anything. The modules refuse as well, and nothing that
publishes an event gets past `core.Publish`. A test goes through every call and tool there is.

The access belongs to a key or an approval, not to a program. Where sign-in is off on the
local network ([PDR-013](pdr-013-no-sign-in-is-a-choice.md)), a program there can leave out
its key and get in as the owner. The guide says so.
