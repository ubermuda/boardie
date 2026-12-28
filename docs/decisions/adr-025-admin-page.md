# ADR-025: The admin page for the hosted beta is a separate program

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner chose a separate program without a public address, and saw its pages.
  The rest was chosen while building.

## Why it came up

Whoever runs the hosted beta ([ADR-023](adr-023-seats.md)) needs to see the seats, the waiting list, the teams, and
whether everything works, and to pause a team ([ADR-024](adr-024-paused-teams.md)).

## Decision

- **It is a program of its own**, in `cmd/admin` and `internal/admin`. It isn't in the image, so
  nobody who installs Boardie gets it.
- **It has no public address.** It only listens on the computer it runs on, and is opened over a
  private connection. There is no sign-in, because whoever can reach it could also run commands
  on the server.
- **It answers only to its own names**, and takes no forms from other pages. Otherwise another
  website could use it through the browser of whoever has it open.
- **It never shows a board or a card**, only who is on a team and how much they store.
- It opens the same database as the server and uses the same modules, as `boardie seats` does.
- The pages are made on the server, with hardly any script. A few people use them now and then.
- There is no button to delete a team. That can't be undone, so it stays a command.

- Inviting several people from the waiting list goes on when one address doesn't work, so that one
  can't hold up everybody behind it. After three that fail it stops, because then the mail server
  is likely the problem, and the next time it starts with the others.

## Turned down

- Pages in Boardie, for one account: a stolen password would open every team, and each install
  would have code that only one needs.
- A sign-in of its own: one more password to lose, for a page that nobody can reach.

## What follows

- It has to be the same version as the server, and the server is updated first. A newer one
  brings the database up to date, and an older server then refuses to start.
- On an address in a private network, everybody in that network gets in. It doesn't start on a
  public address, or on all of them.
- With SQLite, the server doesn't hear at once about what is changed here, because this is
  another program. It takes 30 seconds at most.
