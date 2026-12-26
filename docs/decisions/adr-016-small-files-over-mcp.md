# ADR-016: A file can be 3 MB at most over MCP

- Status: Accepted
- Date: 2026-12-26
- Decided by: chosen while building

## Why it came up

MCP has no way to send a file in pieces. The server needs all of it in memory, then again
as base64, and again as JSON. Large attachments took far more memory than Boardie should
ever need.

## Decision

- Over MCP a file can be 3 MB at most, in both directions. For a larger one,
  `get_attachment` answers with the command and the address to download it, and with the
  small version if it is an image. The API and the command line send files in pieces, so
  there `BOARDIE_MAX_UPLOAD_MB` is the only limit.
- All files that are read over MCP at the same time can be 12 MB together, and large
  messages from agents about 17 MB. The others wait up to 15 seconds, and are then told to
  try again. A file counts until its answer is sent, because a slow reader keeps it in
  memory. That can take 2 minutes at most.
- Several calls in one message are refused. No supported version of the protocol has that.

With these limits the server stayed under 250 MB in every test, on both databases.

## Turned down

- Only limiting how many are read at once: one text file of 25 MB can still take most of the
  memory, and an agent can't do anything with that much text anyway.
- A setting: nobody needs to choose this, because there is another way for large files.

## What follows

An agent that keeps several large answers open without reading them makes others wait for
files over MCP, though not for anything else.
