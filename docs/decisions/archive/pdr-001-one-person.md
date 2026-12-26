# PDR-001: One person and their agents

- Status: Replaced by [PDR-021](../pdr-021-several-people.md)
- Date: 2026-12-23
- Decided by: the owner

## Why it came up

The first plan was for small teams, with invitations, and boards shared with members. While
reviewing it, the owner changed it to "single user + agents". No reason was written down.

## Decision

An install has one account, the first one. After that nobody can sign up. There are no
invitations, members, roles, or shared boards. Agents and scripts work under that account,
each with its own name and key.

The app doesn't ask for the person's name, because there is only one: their changes say
"You", and agents see "Owner".

## Turned down

- An account for each agent: every agent would be a separate user, and boards would have to
  be shared with it.
- Signing in with Google, GitHub, Microsoft, or Apple: more to set up and test, for little
  benefit with one person. A password and OpenID Connect cover it.

## What follows

Boards still record who owns them, and codes are unique for each owner, so that more people
or a hosted version stay possible. Nothing in the app shows this.
