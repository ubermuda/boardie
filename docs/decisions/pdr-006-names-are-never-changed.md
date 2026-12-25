# PDR-006: A taken name is an error

- Status: Accepted
- Date: 2026-12-24
- Decided by: the owner

## Why it came up

A second connection from Claude Code was called "Claude Code 2", because the first name was
taken. The owner didn't know where that name came from.

## Decision

A name that is taken gives an error, and the app never changes a name on its own. This goes
for making a key, renaming, and approving in the browser, where another name can be typed
on the spot.

## Turned down

- Adding a number: the person sees a name that they didn't choose.

## What follows

The command line follows the same idea. It never guesses between things with the same name.
