# PDR-027: The server gets the title of a page that somebody links to

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner, for links on cards, their titles, and the redirects. The limits were
  chosen while building.

## Why it came up

Agents should leave a link to their discussion on a card. Pull requests and other pages need
the same, so a card has links of its own instead of only text in a comment. A bare address
says little, so a link needs a name.

## Decision

- A link is an address and a name. What it leads to comes from the address alone.
- When somebody pastes a link, the server asks the page, follows redirects, and takes the
  title, unless the answer is an error (4xx or 5xx). A name that somebody gave always wins.
- Whoever can change a card chooses where the server goes, so it only goes to public
  addresses, on ports 80 and 443. The address is checked again after each redirect, and right
  before connecting, so that a name can't change where it leads in between.
- With IPv6, a device at home has an address that looks public. So the networks that the
  server itself is on are closed too.
- It never goes to itself. A request from the server could count as local, and see more.
- It sends no cookies, no key, and not where it came from. It waits 5 seconds and reads 1 MB
  at most, and never says why there is no title.
- `BOARDIE_LINK_TITLES` can add the private network or turn it off. The public demo has it off.
- Only `https`, `http`, and discussions of the ChatGPT app (`codex://threads/ID`) can be
  saved. Other links to apps can install something or fill in a prompt.

## Turned down

- Asking from the browser, with the person's cookies: browsers don't let a page read other sites.
- Links only in comments: they get lost between the text, and a plugin couldn't add the
  status of a pull request to them later.

## What follows

- Pages that need a sign-in, such as discussions in Claude and ChatGPT, give no title. Agents
  are told to name those.
- A server that reaches the internet only through a proxy gets no titles, because the proxy
  would connect in place of the check.
- The server only knows the networks it is on. In Docker that is Docker's own, so it can't tell
  that an IPv6 address belongs to a device at home, and neither for another subnet. Such a
  device is only reached if the network lets Docker's containers get to it. `off` closes that.
- Finding cards doesn't look in links, and the front of a card doesn't show them.
