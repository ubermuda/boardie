# PDR-025: Picking a name isn't proof, so a first password can need the owner's yes

- Status: Accepted. Adds to [PDR-021](pdr-021-several-people.md).
- Date: 2026-12-26
- Decided by: the owner, who wants a remembered browser to be enough to get an account, and
  nobody able to take over somebody else's. The details were chosen while building.

## Why it came up

Where nobody signs in, a browser remembers who it is. When everyone has to sign in later,
that person should be able to add an email and password from there. But anyone on the network
can pick any name, and whoever adds the first password keeps that person for good.

## Decision

- The server remembers how each browser became somebody. One that added them, came in with
  their invite, or signed in is **trusted**. One that only picked the name isn't.
- Only a trusted browser can add the first email and password, or connect OpenID Connect.
  Any other asks the owner, who sees the name, the browser, and when, and allows or refuses.
- The owner is no exception. Allowing a browser and making a sign-in link only work in a
  trusted browser of the owner. When there is none left, `boardie reset-password` on the
  server is the way back.
- Once everyone has to sign in, a browser still remembers somebody without a password. A
  trusted one asks for an email and password, and another one can ask the owner. Nothing
  else works there until then.
- Before the owner asks everyone to sign in, they see how many have a password, who will add
  one at their next visit, and who will need their yes. The link for somebody whose browser
  doesn't remember them is next to their name afterwards, because most people never need it.
- A browser stays trusted for 180 days after somebody last picked who they are there. Adding a
  password, or a link from the owner, ends that for all browsers of that person.

## Turned down

- A code from the server's log for the owner's first password: too much trouble.
- Trusting whoever comes from the same address: devices at home change and share those.

## What follows

- After an update from a version without people, no browser is trusted. The first one that says
  what the owner's name is becomes trusted, as during setup.
- Agents and scripts that were connected in a browser that only picked the name are paused
  when the first password is there, until that person resumes them. The others go on.
- What the browser says it is can be made up, so the owner should ask the person.
- Without sign-in, picking a name still gives everything else that person can do. That is the
  trust that PDR-021 describes, and a password ends it.
