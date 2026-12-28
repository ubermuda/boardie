# ADR-021: Each person has a share of the server, and large answers take room from it

- Status: Accepted
- Date: 2026-12-28
- Decided by: chosen while building

It replaces [ADR-017](archive/adr-017-room-for-large-answers.md), where people were never
counted.

## Why it came up

An answer is in memory as a whole while it is made, in several copies: about 18 bytes for
each byte of text over MCP. A board or card can have any amount of text, so what answers
take together needs a limit.

ADR-017 counted agents only, because people open one card at a time. That holds for a few
people who know each other. With several teams on one server (ADR-019), nobody should be able
to slow it down for the others, by accident or on purpose. What a team can store is in
[ADR-020](adr-020-limits-per-team.md).

## Decision

**A share belongs to a person, and not to a browser or an agent**, because one person can have
any number of those. Their agents have a second share of the same size, so people still never
wait for agents. When a share is used up, only that person or their agents wait, and then the
answer is to try again.

- **Memory:** whoever is about to read much text or a file first asks the database how much it
  is, and takes that much room from 192 MB. The room is free when the answer is sent, which can
  take 2 minutes at most. Under 16 KB, nothing is counted.
- **Requests under way:** 32 at a time that only read, 32 MB of changes that are being sent,
  17 MB of messages over MCP, and 200 live updates.
- **Searches:** 2 at a time, because each reads all cards that somebody can see.
- **Pictures:** 1 waits for its preview at a time. The server opens one after the other, so
  somebody else waits for one picture, and not for all that one person adds.
- **Requests a minute:** four times `BOARDIE_REQUESTS_PER_MINUTE` for a person with all their
  browsers and agents. Each browser and agent still has its own limit.

The texts on a board can be read 5 MB at a time. For more, the answer says to choose fewer
lists. One card with more than fits is read alone.

An upload goes to the disk while it arrives, and other fields of its form are cut off.

**Wrong passwords are counted for each email address too**, 100 in an hour, wherever they come
from. A browser where that person signed in before isn't counted, so nobody can lock them out
of it.

## Turned down

- Sending large answers in pieces: MCP can't, and the API would need a second way to write
  the same answer.
- Counting requests instead of bytes: one large answer can take as much as a thousand
  others, so the limit would be too low for one or too high for the other.
- One limit on memory for everybody, or for all agents: whoever fills it keeps everybody else
  waiting.
- Settings for each of these: they are far above what normal use needs.

## What follows

- Something new that can read any amount of text has to call `room.Take` first, before its
  transaction and once for each request.
- Something new that is slow for the database needs `room.Lanes`, as the search has.
- Without an account, everybody on the local network is the same person and shares one share.
