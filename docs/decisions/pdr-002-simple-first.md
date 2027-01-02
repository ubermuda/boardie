# PDR-002: Simple first, and what is left out

- Status: Accepted
- Date: 2026-12-23
- Decided by: the owner

## Why it came up

Other board apps are too complex and hard to use, hard to host, and use too many resources.
The reference is the original Trello.

## Decision

Boards have lists, and lists have cards. A card has a title, a description, checklists,
comments, and files. The defaults are sensible, and options are there for those who look
for them. A new card asks only for its title, and the rest is added in the card.

These were left out on purpose:

- Workspaces: boards don't need a level above them, not even for several people.
- Automation and webhooks. Agents and scripts can do that through the API and MCP.
- Mentions, notifications, and public links.

So were assignees ([PDR-022](pdr-022-one-assignee.md)), due dates
([PDR-031](pdr-031-due-dates.md)), labels ([PDR-033](pdr-033-labels.md)), filters
([PDR-034](pdr-034-filters.md)), and views ([PDR-035](pdr-035-views.md)), which came later.

These can come later: custom fields, plugins, link previews, and importing
from Trello.

## What follows

Something from the first list needs the owner's yes, also when it is easy to add.
