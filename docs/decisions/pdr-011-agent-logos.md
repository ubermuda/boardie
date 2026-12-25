# PDR-011: Agents show the logo of their app

- Status: Accepted
- Date: 2026-12-24
- Decided by: the owner. The rules for using them were chosen while building.

## Why it came up

The owner wanted Claude Code to show the Claude icon without any setup. Some companies want
to be asked before their logo is used, and this repository is public.

## Decision

Include the logos of Claude, Codex, Gemini, and Copilot, next to those of Cursor, OpenCode,
and Pi. They are unchanged, and Boardie only gives one to the app it belongs to. Many open
source apps do the same, and taking one out later is a small change.

An icon is picked once, from what the app calls itself when it connects. After that the app
never changes it, so a choice made in Settings stays.

## Turned down

- A letter or a plain icon for those four: no risk, but not what was asked for.

## What follows

- A company could ask us to take its logo out.
- Grok shows its letter, because we couldn't read the rules for its logo.
- Look up a company's rules before adding its logo, and ask the owner when they are unclear.
