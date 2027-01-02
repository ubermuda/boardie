# Decisions

Why Boardie is the way it is, for choices that the code can't explain. Each has a short
record:

- An **ADR** (architecture decision record) is about how it is built.
- A **PDR** (product decision record) is about what it does, and what it leaves out.

How things look and respond is in [DESIGN.md](../../DESIGN.md). What a feature does is in
the guides and the code, and doesn't need a record.

Everything listed here holds today. What was replaced is in [the archive](archive/README.md).

## Architecture

| | Decision |
|---|---|
| [ADR-003](adr-003-one-implementation.md) | Each feature is written once, in a module |
| [ADR-004](adr-004-push-and-optimistic.md) | The server pushes, and changes show at once |
| [ADR-005](adr-005-skill-at-running-version.md) | The skill is a file in the repository, linked at the running version |
| [ADR-006](adr-006-sqlite-too.md) | SQLite next to PostgreSQL |
| [ADR-007](adr-007-loose-mcp-answers.md) | MCP tools don't promise which fields they answer |
| [ADR-008](adr-008-no-legacy-behavior.md) | No code for how earlier versions worked |
| [ADR-009](adr-009-demo-in-front.md) | The public demo is a separate program |
| [ADR-010](adr-010-batches.md) | A batch saves everything or nothing, and still is one event for each change |
| [ADR-011](adr-011-app-without-service-worker.md) | Installable as an app, without a service worker |
| [ADR-012](adr-012-files-know-their-install.md) | Each install only cleans up its own files |
| [ADR-013](adr-013-github-signs-releases.md) | GitHub signs the releases, without a key |
| [ADR-014](adr-014-first-cards-first.md) | A large board shows the cards on the screen first, then adds the rest |
| [ADR-015](adr-015-files-on-a-cdn.md) | The files of the web app can come from a CDN, off by default |
| [ADR-016](adr-016-small-files-over-mcp.md) | A file can be 3 MB at most over MCP |
| [ADR-018](adr-018-text-as-new-elements.md) | The page builds what a text says from its own elements |
| [ADR-019](adr-019-several-teams.md) | Several teams can share a server and its database, off by default |
| [ADR-020](adr-020-limits-per-team.md) | A team can be limited in what it stores, and only what is over the limit gets measured |
| [ADR-021](adr-021-a-share-for-each-person.md) | Each person has a share of the server, and large answers take room from it |
| [ADR-022](adr-022-confirmed-addresses.md) | With several teams, an email address is confirmed with a link or a code |
| [ADR-023](adr-023-seats.md) | Only a hosted beta has seats, and invites for everybody |
| [ADR-024](adr-024-paused-teams.md) | A paused team is nobody, until it is resumed |
| [ADR-025](adr-025-emailed-invites.md) | Boardie can email invites, ask people to agree to terms, and keep a waiting list |
| [ADR-026](adr-026-admin-page.md) | The admin page for the hosted beta is a separate program |
| [ADR-027](adr-027-first-download.md) | The first download has only what the first screen needs |
| [ADR-028](adr-028-zig-server.md) | New server features are written only in Zig after 0.24.0 |
| [ADR-029](adr-029-zig-tests.md) | Run integration tests and tooling without a Go toolchain |
| [ADR-030](adr-030-search-backends.md) | What searches the cards can be replaced |
| [ADR-031](adr-031-page-before-the-app.md) | The page shows the background and the bar before the app is there |

## Product

| | Decision |
|---|---|
| [PDR-002](pdr-002-simple-first.md) | Simple first, and what is left out |
| [PDR-004](pdr-004-agpl.md) | Open source under the AGPL |
| [PDR-006](pdr-006-names-are-never-changed.md) | A taken name is an error |
| [PDR-007](pdr-007-never-updates-itself.md) | Boardie never updates itself |
| [PDR-009](pdr-009-collapsed-per-device.md) | Each device remembers its collapsed lists |
| [PDR-010](pdr-010-short-codes.md) | Boards and cards have short codes |
| [PDR-011](pdr-011-agent-logos.md) | Agents show the logo of their app |
| [PDR-012](pdr-012-one-address.md) | A card's address is its board's address with the number added |
| [PDR-013](pdr-013-no-sign-in-is-a-choice.md) | No sign-in on the local network is the owner's choice |
| [PDR-015](pdr-015-hidden-visits.md) | The owner can count visits that Docker hides as local |
| [PDR-016](pdr-016-read-only-agents.md) | An agent can do everything on boards, or only read them |
| [PDR-017](pdr-017-seasonal-extras.md) | Extras for the seasons are visible, optional, and ask for nothing |
| [PDR-018](pdr-018-opened-is-read.md) | Opening the message about changes while away counts as reading it, and recent changes can be looked up |
| [PDR-019](pdr-019-password-and-agents.md) | A new password pauses only the agents that the owner picks |
| [PDR-020](pdr-020-last-100-descriptions.md) | A card keeps its last 100 earlier descriptions |
| [PDR-021](pdr-021-several-people.md) | Several people, and boards that are private until they are shared |
| [PDR-022](pdr-022-one-assignee.md) | A card is assigned to one person or agent |
| [PDR-023](pdr-023-older-cards.md) | A list can show only its last cards, and hides the older ones |
| [PDR-024](pdr-024-gravatar.md) | The server gets a Gravatar once, when its owner asks |
| [PDR-025](pdr-025-first-password.md) | Picking a name isn't proof, so a first password can need the owner's yes |
| [PDR-026](pdr-026-who-is-writing.md) | Who is writing shows in the open card, and is never saved |
| [PDR-027](pdr-027-links.md) | The server gets the title of a page that somebody links to |
| [PDR-028](pdr-028-for-you.md) | "For you" has every card assigned to you, except in lists that mean done |
| [PDR-029](pdr-029-leaving.md) | Everybody can download their data and delete their account |
| [PDR-030](pdr-030-own-order-of-boards.md) | Each person has their own order of boards |
| [PDR-031](pdr-031-due-dates.md) | A card can have a due date, and a board says what its cards show |
| [PDR-032](pdr-032-cards-to-another-board.md) | Cards can go to another board, over the API, MCP, and the command line |
| [PDR-033](pdr-033-labels.md) | Cards can have labels, with a value if needed, and each name has a color |
| [PDR-034](pdr-034-filters.md) | A board can be filtered, by each person for themselves, and its address has the filter |
| [PDR-035](pdr-035-views.md) | A view is a filter with a name, the same for everyone on the board |
| [PDR-036](pdr-036-search-and-filters.md) | Search and filters use the same words, and one can become the other |
| [PDR-037](pdr-037-who-is-working.md) | The face of an agent that works on its card has a ring |

## When to write one

Write a record when someone could later undo the choice without knowing why it was made:
another option was seriously considered, something was left out on purpose, or the reason
isn't visible in the code. Most features don't need one.

## How to write one

1. Copy [template.md](template.md) to `adr-` or `pdr-`, the next number, and a few words.
2. Keep it under a page. Give the real reason. If nobody gave one, say so instead of
   making one up.
3. Say who decided. "The owner" is for what the owner asked for or confirmed, and needs
   their yes to change. "Chosen while building" can change for a good reason.
4. Add it to the table above, in the same pull request as the change.

A record isn't rewritten when the decision changes. Correcting a mistake is fine. In the
pull request that changes the decision:

1. Write a new record, which says what it replaces and why.
2. Set the status of the old one to "Replaced by" with a link, or to "Dropped" with the
   reason when nothing replaces it.
3. Move the old one to `archive`, from the list above to the list there, and fix the links.

Numbers never change and aren't used again, so look in the archive too for the next one.
