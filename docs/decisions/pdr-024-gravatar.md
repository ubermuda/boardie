# PDR-024: The server gets a Gravatar once, when its owner asks

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner, who asked for it. How it works was chosen while building.

## Why it came up

People can upload a picture. Many already have one at Gravatar, which other apps show.

## Decision

- Somebody chooses "Use your Gravatar" for themselves. Nobody is looked up otherwise.
- The server asks, with a hash of the email address, and keeps a small copy as for an
  uploaded picture. Browsers never contact Gravatar.
- The address can be another one than for signing in. Boardie doesn't keep it.
- It isn't kept in sync. Doing it again gets the newer picture.

## Turned down

- Showing the picture from Gravatar directly, as most apps do: Gravatar would learn when
  and from where each person looks at a board, and the page would load from another server.
- Looking everyone up on their own: that sends a hash of their address without asking, and
  a hash of an email address can be guessed.

## What follows

- Without a connection to the internet, uploading still works.
- `BOARDIE_GRAVATAR_URL` can point to another service that works the same way.
