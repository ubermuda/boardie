# PDR-021: Several people, and boards that are private until they are shared

- Status: Accepted. Replaces [PDR-001](archive/pdr-001-one-person.md).
- Date: 2026-12-26
- Decided by: the owner, including the list of features and the designs. The details were
  chosen while building.

## Why it came up

The owner wants to share an install with somebody at home. A second install works, but then
they can't share a board.

## Decision

- An install has people. The one who sets it up is its owner, who invites and removes the
  others and decides about sign-in.
- **Without signing in**, a visitor on the local network picks who they are, or adds
  themselves, and the device remembers it. That is trust, not protection. Somebody who sets
  a password has to enter it on each new device, also there, so nobody else can pick them.
  Who may set that first password: [PDR-025](pdr-025-first-password.md).
- **A new board is private.** Its maker shares it with one person at a time, as read-only,
  read and write, or admin. Only an admin shares, renames, archives, or deletes a board.
  A board always has an admin.
- **The owner doesn't see everything.** They only see their own boards and those shared with
  them, as everybody else.
- **Agents and scripts belong to a person.** On each board they can do what that person can
  do there, except sharing. Names are unique for each person, and others read "Codex for
  Linda".
- **A board can have a limit on its people** (`BOARDIE_BOARD_PEOPLE`, off by default, added
  2026-12-28). Somebody who is invited and on the board counts. Whoever is on a full board can
  still share their other ones.
- People edit only their own comments. An admin of the board can delete any.
- An invite is a link that works once, for 7 days, and is sent by hand, so that it also
  works without a mail server. It asks for an email and password, except where people pick
  who they are: there a name is enough, as for those who add themselves.

## Turned down

- A new board that everybody sees: sharing should be a choice.
- A list of everybody in the sharing window, with a switch for each: with more people it
  gets long, and it suggests that everybody should be on the board.
- Comments with read-only access: read-only means changing nothing, as for agents.
- Agent names that are unique for the whole install: somebody would be told that a name is
  taken by an agent they can't see.

## What follows

- Codes of boards are unique for the whole install, since they are the address. A taken one
  is an error, which doesn't say whose board it is.
- What somebody wrote stays when they are removed, with their name. Boards that only they
  managed go to the owner, so that none is lost.
- When a board is no longer shared with somebody, it disappears from their open pages and
  their agents stop hearing about it, at once.
- After an update, everything belongs to the owner, and nothing is shared.
