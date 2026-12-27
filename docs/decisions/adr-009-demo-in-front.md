# ADR-009: The public demo is a separate program

- Status: Accepted
- Date: 2026-12-25
- Decided by: the owner chose one board that everybody shares, a reset every hour, and no
  uploads. The rest was chosen while building.

## Why it came up

A public demo lets strangers in without signing in, which Boardie never does. It also needs
limits and a reset that no other install has a use for.

## Decision

The demo is a small program in `demo/` that runs in front of the published image. It lets
visitors in, passes on only what they may do, and puts the database file back every hour.
Boardie has no demo mode and doesn't know about it.

Since 2026-12-27, each visitor is one of 1,000 people with a made-up name, which the owner
asked for. They are made together with the board, and the program knows who is who by a cookie.
Everybody still reads the same answers. Only the few bytes that say who somebody is are filled
in for each visitor, so names cost next to nothing.

## Turned down

- A demo setting in Boardie: code in every install that only one needs.
- Names that visitors type: strangers would read them, and nobody checks them.
- An agent for each visitor: they would show as somebody's agents and scripts, with a robot.
- A copy of the board for each visitor: no text from strangers to remove, but more to build,
  and visitors wouldn't see each other's changes arrive.

## What follows

The program has a list of allowed API calls and hides buttons by their CSS classes. When
those change, the demo has to change with them before it moves to that version.
