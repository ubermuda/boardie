# ADR-017: Large answers share a fixed part of the memory

- Status: Replaced by [ADR-021](../adr-021-a-share-for-each-person.md)
- Date: 2026-12-26
- Decided by: chosen while building

## Why it came up

An answer is in memory as a whole while it is made, in several copies: about 18 bytes for
each byte of text over MCP. A board or card can have any amount of text, so what answers
take together needs a limit.

## Decision

Whoever is about to read much text or a file first asks the database how much it is, and
takes that much room from 192 MB that all requests share. When there isn't enough, it waits
for up to 15 seconds, and then the answer is to try again. The room is free when the answer
is sent, which can take 2 minutes at most.

The texts on a board can be read 5 MB at a time. For more, the answer says to choose fewer
lists. One card with more than fits is read alone.

Under 16 KB, nothing is counted. People are never counted either: they open one card at a
time, and must not wait because an agent reads slowly.

An upload goes to the disk while it arrives, and other fields of its form are cut off.

## Turned down

- Sending these answers in pieces: MCP can't, and the API would need a second way to write
  the same answer.
- Counting requests instead of bytes: one large answer can take as much as a thousand
  others, so the limit would be too low for one or too high for the other.

## What follows

Something new that can read any amount of text has to call `room.Take` first, before its
transaction and once for each request.
