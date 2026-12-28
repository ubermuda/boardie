# ADR-024: Boardie can email invites, ask people to agree to terms, and keep a waiting list

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner asked for the three, and decided that waiting takes no seat. The rest was
  chosen while building.

## Why it came up

The hosted version lets strangers in, a few at a time. Somebody who wants a spot leaves an
address, gets an invite when there is one, and agrees to the terms. Until now, every invite was a
link that somebody had to send by hand.

## What is for the beta, and what isn't

Invites by email are for every install that can send email. Terms are for every server with
several teams. Only the waiting list belongs to the beta ([ADR-023](adr-023-seats.md)).

## Decision

**Invites**

- **Whoever sends an invite by email never sees its link.** So somebody who opens it has shown that
  the address is theirs, and needs no code ([ADR-022](adr-022-confirmed-addresses.md)). With
  another address they do.
- When the email can't be sent, the answer has the link, and the address counts as unconfirmed
  again. The same happens when somebody makes a new link to send by hand.
- With several teams, the email says the confirmed address of whoever invites, and not their name.
  Anybody can call themselves anything, and could use that to write to strangers.
- A team can send 5 emails a day to one address, and 50 in all. What is after a `+` in an address
  doesn't count, or any number of them would reach one mailbox.
- With several teams, whoever gets an invite can say no. That deletes their address, and gives the
  seat back.

**Terms**

- Boardie saves the person, the version, and the time. The version is a setting, because the texts
  are on another site.
- When it changes, the web app asks before it shows the boards. The API doesn't refuse
  anything, so agents keep working until their person is back.
- What somebody agreed to is deleted with them.

**The waiting list**

- **Nothing is saved before the link in the email is used.** The link proves itself with a
  signature, as the codes do. So nobody can fill the list with addresses of others.
- The page of that link does it at once, without a button. A mail program that opens it by itself
  puts on the list somebody who, most likely, asked for that. Leaving needs a button.
- The answer is the same for every address. Only the email says that somebody is on the
  list, or uses Boardie already.
- Every email about the list has a link to leave it, which always works.
- Inviting somebody makes a team of their own. They leave the list once the email is sent. If it
  can't be, nothing changes. Somebody who comes in through a member's invite leaves the list too.
- There is no API to read the list or invite from it, because a server with several teams has no
  account that is above all of them. Whoever runs the server does that on the server.
- An address is deleted after a year on the list, and 30 days after an invite ran out. So is a team
  that nobody came into.

## Turned down

- Showing the link after sending it: easier when the email gets lost, but then the address isn't
  proven, and everybody needs a code.
- Refusing the API until somebody agrees again: agents would stop at a moment that nobody chose.
- Keeping unconfirmed addresses with a mark: they are addresses of people who may have asked
  for nothing.

## What follows

- An invite that never arrives holds its seat for up to 7 days, unless it is sent again or taken
  back.
- The counts of emails are in memory, so each server has its own, and a restart starts them again.
