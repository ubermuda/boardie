# ADR-022: With several teams, an email address is confirmed with a link or a code

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner wanted a link in the email. The rest was chosen while building. The
  hosted version needs it, see [ADR-019](adr-019-several-teams.md).

## Why it came up

An email address finds one person on the whole server. Anybody with an invite could type the
address of somebody else, who then couldn't use it in their own team.

## Decision

- With `BOARDIE_TEAMS=true`, an address counts once whoever adds it has opened the link that
  was sent there, or typed the code under it. That is when somebody comes in with an invite,
  and when somebody who only signs in with OpenID Connect adds a password. Nothing is saved
  before that, so the address stays free.
- The server doesn't start with teams and without a mail server.
- **Without teams nothing changes.** Many of those installs can't send email, and everybody on
  them was invited by the same owner.
- **Opening the link confirms nothing by itself.** Whoever gets an email they didn't ask for may
  still click on it, and that would confirm an account whose password somebody else knows. So
  the link opens the page again, with the code after the `#`. The tab where the form was filled
  in, in the same browser, goes on at once with what was typed there. Without that tab, the
  person chooses their password again. Either way, it comes from whoever got the email.
- The typed password never leaves its tab, except to the server when it is used.
- **The code isn't stored.** It is made from a secret in the database, the person, the address,
  and the time. Every server on the same database knows it, also after a restart, and "Send it
  again" sends the same one. It works for 30 minutes at least, and for an hour at most.
- **An address that is already used gets the same answer.** Only the email that is sent there
  says so.
- The same call is sent twice, the second time with the code. So a name that is taken or a short
  password is said before an email is sent.
- Wrong codes and emails are counted for each team, 10 and 5 a day for one address. Nobody can
  stop another team from using an address.
- Nothing that somebody typed is in these emails, or they could be used to write to strangers.

## Turned down

- A link that confirms with one click anywhere: see above.
- Only a code: safe too, but more work in the usual case, where the email is read on the same
  device.
- Confirming later, from inside the app: the address would be taken until then.
- A setting of its own: with several teams it is always needed, and without it never was.

## What follows

- These counts are in memory, so each server has its own, and a restart starts them again.
- An OpenID Connect provider says nothing about an address, and Boardie keeps none from it.
