# What Boardie and other board apps can do

Boardie next to Trello and nine board apps that you can host yourself. This page is about
features. Memory and speed are in the [benchmarks](benchmarks.md).

We checked Boardie 0.25.0 on December 30, 2026. The other entries are from December 28.
We used each app's documentation and code and didn't try every feature. If something is wrong or out of
date, please [open an issue](https://github.com/ubermuda/boardie/issues).

## In short

Boardie doesn't yet have these features in the web app. Choose another app if you need them.

- **Due dates, labels, filters, or search:** all the others have them.
- **Webhooks:** all the others have them too.
- **Public boards:** all but Planka and Deck.
- **Import from Trello:** all but Kanboard and OpenProject.
- **Time tracking:** Planka, WeKan, Kanboard, Kaneo, or OpenProject.
- **Swimlanes:** WeKan, Kanboard, or Taiga.

### What Boardie does well

- **Small install.** With SQLite, Boardie ran in one container, used 5.5 MB at idle,
  and reopened a board of 1,000 cards in 85 ms in our local test.
- **Agents and scripts that work with you:** it has an API, an MCP server, and a command line
  tool. Of the others, only Vikunja and Kaneo have all three.
- **Changes that show at once:** open boards update by themselves, and a summary shows what
  changed while you were away.

## Feature by feature

| Sign | Meaning |
| :---: | --- |
| ✓ | Has it |
| – | We didn't find it in the documentation or the code |
| ? | We couldn't confirm it either way |

A few words instead of a sign mean that it has a part of it, or has it in another way. The
apps are the free editions that you host yourself, apart from Trello. "Pro", "Enterprise",
"Standard", "Premium", and "paid extra" mean that you have to pay for it.

### On a card

| | Boardie | Trello | Planka | WeKan | Kanboard | Vikunja | Kaneo | Kan.bn | Taiga | OpenProject | Deck |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Due dates | – | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Start dates | – | ✓ | – | ✓ | ✓ | ✓ | ✓ | – | – | ✓ | ✓ |
| Labels | – | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Assigned people | One | Several | Several | Several | One | Several | One | Several | Several | One | Several |
| Checklists or subtasks | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | Checkboxes in the text |
| Links between cards | – | As attachments | A task can link to a card | ✓ | ✓ | ✓ | ✓ | – | Epics | ✓ | ✓ |
| Comments | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| File attachments | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | Needs S3 storage | Needs S3 storage | ✓ | ✓ | ✓ |
| Custom fields | – | From Standard | ✓ | ✓ | – | – | ✓ | – | ✓ | ✓ | – |
| Time tracking | – | Power-Up | ✓ | ✓ | ✓ | Pro | ✓ | – | – | ✓ | – |
| Recurring cards | – | ✓ | Pro | ✓ | ✓ | ✓ | ✓ | – | – | – | – |
| History of changes | ✓ | ✓ | ✓ | ✓ | ✓ | Audit log in Pro | ✓ | ✓ | ✓ | ✓ | ✓ |
| Short codes | ✓ | ? | – | Numbers | Numbers | ✓ | ✓ | ✓ | Numbers | Numbers | – |

### On a board

| | Boardie | Trello | Planka | WeKan | Kanboard | Vikunja | Kaneo | Kan.bn | Taiga | OpenProject | Deck |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Card limits per list | ✓ | Power-Up | – | ✓ | ✓ | ✓ | – | – | ✓ | – | – |
| Swimlanes | – | ? | – | ✓ | ✓ | – | – | – | ✓ | – | – |
| Filters | – | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Search | API, MCP, and CLI | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Calendar, table, or timeline | – | Premium | List, the rest in Pro | ✓ | List, the rest as plugins | ✓ | ✓ | Calendar | Backlog and sprints | ✓ | ✓ |
| Templates | – | ✓ | Pro | ✓ | Copy a project | Copy a project | – | ✓ | Copy a project | ✓ | Copy a board |
| Live updates | ✓ | ? | ✓ | ✓ | Checks every few seconds | Notifications only | ✓ | ✓ | ✓ | Open card only | With an extra app |
| Dark theme | ✓ | ✓ | Pro | ✓ | ✓ | ✓ | ✓ | ✓ | – | ✓ | In Nextcloud |

### People and signing in

| | Boardie | Trello | Planka | WeKan | Kanboard | Vikunja | Kaneo | Kan.bn | Taiga | OpenProject | Deck |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Rights per person | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Public boards | – | ✓ | – | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | – |
| Notifications | Summary when you return | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| OpenID Connect | ✓ | SAML, paid extra | Pro | ✓ | Plugin | ✓ | ✓ | ✓ | GitHub and GitLab | Enterprise | In Nextcloud |
| LDAP | – | – | – | ✓ | ✓ | ✓ | – | – | – | ✓ | In Nextcloud |
| Two-factor sign-in | – | ✓ | ✓ | ✓ | ✓ | ✓ | – | – | – | ✓ | In Nextcloud |

### Agents, scripts, and other tools

| | Boardie | Trello | Planka | WeKan | Kanboard | Vikunja | Kaneo | Kan.bn | Taiga | OpenProject | Deck |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| API | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| MCP server | ✓ | ✓ | – | – | – | ✓ | ✓ | ✓ | – | ✓ | – |
| Command line tool for cards | ✓ | – | – | – | – | ✓ | ✓ | – | – | – | – |
| Webhooks | – | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | In Nextcloud |
| Automation rules | – | ✓ | – | ✓ | ✓ | – | From Git events | – | – | Enterprise | – |
| Import from Trello | – | n/a | ✓ | ✓ | – | ✓ | ✓ | ✓ | ✓ | – | ✓ |

### Running it

| | Boardie | Trello | Planka | WeKan | Kanboard | Vikunja | Kaneo | Kan.bn | Taiga | OpenProject | Deck |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Phones | Web, installable | Own apps | Pro | Web, installable | Web | Web, installable | iPhone app | Web, own apps in the works | – | Own apps, beta | Community apps |
| Works with SQLite | ✓ | n/a | – | ✓ | ✓ | ✓ | – | – | – | – | ✓ |
| Running containers | 1 or 2 | n/a | 2 | 2 | 1 | 1 | 2 | 2 | 9 | 7 | 4 |
| License | AGPL 3.0 | Closed | Own, not open source | MIT | MIT | AGPL 3.0 | MIT | AGPL 3.0 | MPL 2.0 | GPL 3.0 | AGPL 3.0 |
| Hosted by the makers | – | ✓ | Pro | ✓ | – | ✓ | ✓ | ✓ | ✓ | ✓ | – |

## About the apps

| App | Version |
| --- | --- |
| Boardie | 0.25.0 |
| [Trello](https://trello.com) | hosted only |
| [Planka](https://github.com/plankanban/planka) | 2.3.1, Community |
| [WeKan](https://github.com/wekan/wekan) | 14.05 |
| [Kanboard](https://github.com/kanboard/kanboard) | 1.2.60 |
| [Vikunja](https://github.com/go-vikunja/vikunja) | 2.9.1 |
| [Kaneo](https://github.com/usekaneo/kaneo) | 2.53.0 |
| [Kan.bn](https://github.com/kanbn/kan) | 0.9.0 |
| [Taiga](https://github.com/taigaio) | 6.10.2 |
| [OpenProject](https://github.com/opf/openproject) | 18.0.3 |
| [Nextcloud Deck](https://github.com/nextcloud/deck) | 1.19.4, in Nextcloud 35.0.4 |

- **Kanboard** says that it is in maintenance mode: it gets fixes, and hardly any new features.
- **Planka** has its own license, which limits how you can use it commercially.
- **Deck** is an app inside Nextcloud, so you need a Nextcloud to use it.
- **Containers** counts those that keep running, with the database, in the setup that we
  [measured](benchmarks.md#how-it-was-measured).
