# PDR-029: Everybody can download their data and delete their account

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner, who wants people to be able to get their data out and to delete it. The
  rest was chosen while building.

## Why it came up

People on a server that somebody else runs should be able to leave with everything they have,
without having to ask. Until now, only the owner of a team could remove somebody, and nobody
could get their boards out in one go.

## Decision

- **The download has everything that the person can see**: each board as JSON for programs and as
  text for people, with the files, archived cards, and history. It also has what is saved
  about the person, but no password or key. It is made while it is sent, so nothing is stored
  on the server and it can be larger than the memory. One person gets one at a time.
- **Deleting an account is at once and for good**: the email address, password, picture, agents,
  and when the person was last there. Boards that nobody else is on are deleted. Where the
  person was the only admin, somebody else on the board becomes one. Those who can write come
  first, then who has been there longest, and the person can choose somebody else.
- **What the person wrote on the boards of others stays**, because it is part of the work of
  those people. The person can have their name replaced there with "Someone who left".
- **The form is about boards and never about teams.** People share boards. A team, where a server
  has several ([ADR-019](adr-019-several-teams.md)), is only what keeps those who invited each
  other apart from the rest, and nobody has to know that it exists to leave.
- **A team goes on without its owner.** Nobody takes their place, so nobody can remove people
  after that. When nobody else ever came in, the team is deleted with the last account.
- **Only whoever runs the server can delete a team with people in it**, with
  `boardie delete-team`. People on a team may not know its owner, and each has boards that the
  owner can't even see.
- The owner of an install without teams can't delete their account, because nobody could manage
  it afterwards. They can delete the install.
- Only people can do this, in a browser that is trusted ([PDR-025](pdr-025-first-password.md)).
  There is no MCP tool and no command for agents and scripts, which only get what is needed for
  work on boards.

## Turned down

- A time to change one's mind, with the account hidden until then: whoever wants to be gone would
  still be there, and the form already says what will happen.
- Deleting what the person wrote on the boards of others: it tears holes in what they talk about.
- Making the next person the owner of the team: they didn't ask for it, and may not know the
  others.

## What follows

- Backups still have what was deleted, until whoever runs the server deletes those.
- An owner who removes somebody can't replace their name. Only the person can, when they
  delete their account.
- A download has the boards one after the other, so a change during it can be in one and not in
  another. It ends when the person loses their access.
- There is no way to read a download back in.
