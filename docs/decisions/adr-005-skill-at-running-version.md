# ADR-005: The skill is a file in the repository, linked at the running version

- Status: Accepted
- Date: 2026-12-24
- Decided by: the owner

## Why it came up

A small skill teaches agents the command line. At first every install served it, at
`/skill.md`. The repository is public, so agents can read it there.

## Decision

The skill is a file in the repository, and the app doesn't serve it. `/agents.md` and
Settings link to it as it was in the running version: the tag of the release, or the
commit for a build from source.

## Turned down

- Serving it from every install: not needed with a public repository.
- Linking to the newest one: an older install would teach agents commands it doesn't have.

## What follows

Agents need internet access to read the skill. `/agents.md` itself is still served by the
install, without signing in, so it never says anything about the boards or the account.
