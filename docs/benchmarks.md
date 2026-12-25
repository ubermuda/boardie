# Boardie next to other board apps

How much memory Boardie uses and how fast it is, compared with four other board apps that
you can host yourself: [Planka](https://github.com/plankanban/planka),
[WeKan](https://github.com/wekan/wekan), [Kanboard](https://github.com/kanboard/kanboard),
and [Vikunja](https://github.com/go-vikunja/vikunja). Measured on December 25, 2026.

These tests were written by the makers of Boardie. The scripts are in
[benchmark](../benchmark), so you can check them and run them yourself.

## In short

- **Large boards:** Boardie opens a board of 1,000 cards in 201 ms. Vikunja takes about
  0.5 s, Kanboard 1.5 s, WeKan 2.2 s, and Planka 2.5 s. Vikunja loads only the first 25
  cards of each list, and WeKan also loads a board this large in parts.
- **Small boards:** Boardie opens a board of 50 cards in 89 ms. Kanboard with SQLite is
  next, with 141 ms.
- **Download:** a first visit to Boardie downloads 125 KB. The others send between 454 KB
  and 2.9 MB.
- **Memory:** a new Boardie with SQLite uses 39 MB, and Kanboard with SQLite 42 MB. With
  PostgreSQL, Boardie uses 71 MB and Kanboard 77 MB. Vikunja uses 73 MB with SQLite.
- **Images:** Boardie with SQLite is the smallest install, with 19 MB to download. Kanboard
  with SQLite is 33 MB. Boardie with PostgreSQL is 142 MB, of which 123 MB is PostgreSQL.

The other apps do much more than Boardie, and some of the difference pays for that:

- **Planka:** members, due dates, a stopwatch, custom fields, and notifications.
- **WeKan:** members, swimlanes, calendars, Gantt charts, and rules.
- **Kanboard:** members, swimlanes, time estimates, recurring tasks, and plugins.
- **Vikunja:** teams, sharing, list, table, and Gantt views, and CalDAV.

Boardie has none of these. It is made for one person. If you need them, a faster board is
no use to you.

## Results

Times are the median, with the 95th percentile in brackets. Everything else is the median
of three runs. In the graphs, shorter is better.

### Memory

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/memory-dark.svg"><img src="images/benchmarks/memory-light.svg" alt="Memory of a new install, by app. The numbers are in the table below." width="600"></picture>

| | New install | App | Database | In use | `docker stats`, new install | `docker stats`, in use |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 71 MB | 35 MB | 36 MB | 88 MB | 35 MB | 54 MB |
| Boardie, SQLite | 39 MB | 39 MB | in the app | 53 MB | 9.9 MB | 24 MB |
| Planka, PostgreSQL | 221 MB | 192 MB | 29 MB | 256 MB | 237 MB | 262 MB |
| WeKan, FerretDB | 286 MB | 219 MB | 67 MB | 498 MB | 262 MB | 431 MB |
| Kanboard, SQLite | 42 MB | 42 MB | in the app | 56 MB | 23 MB | 41 MB |
| Kanboard, PostgreSQL | 77 MB | 41 MB | 35 MB | 91 MB | 71 MB | 123 MB |
| Vikunja, SQLite | 73 MB | 73 MB | in the app | 96 MB | 28 MB | 47 MB |
| Vikunja, PostgreSQL | 122 MB | 73 MB | 49 MB | 176 MB | 75 MB | 121 MB |

The first four columns are the memory of all processes of the app and its database, with
shared memory counted once (PSS). "New install" is 30 seconds after the first start. "In
use" is after opening both boards 30 times, and moving and adding 80 cards.

`docker stats` leaves out most of the program files that are in memory, and counts some of
the files that Linux keeps there to read them faster. That part changes from run to run.

### Install and start

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/download-dark.svg"><img src="images/benchmarks/download-light.svg" alt="Download of a first visit to a board of 50 cards, by app. The numbers are in the table below." width="600"></picture>

| | Images | First start | Start with data | First visit, 50 cards | First visit, 1,000 cards |
| --- | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 142 MB | 345 ms | 235 ms | 125 KB | 153 KB |
| Boardie, SQLite | 19 MB | 210 ms | 203 ms | 125 KB | 153 KB |
| Planka, PostgreSQL | 252 MB | 3.7 s | 3.4 s | 2.7 MB | 3.3 MB |
| WeKan, FerretDB | 365 MB | 4.8 s | 3.7 s | 2.9 MB | 2.8 MB |
| Kanboard, SQLite | 33 MB | 756 ms | 363 ms | 454 KB | 670 KB |
| Kanboard, PostgreSQL | 202 MB | 1.1 s | 437 ms | 454 KB | 670 KB |
| Vikunja, SQLite | 61 MB | 309 ms | 309 ms | 987 KB | 1.0 MB |
| Vikunja, PostgreSQL | 230 MB | 647 ms | 339 ms | 986 KB | 1.0 MB |

- **Images** are the compressed downloads for the app and its database, for Intel. WeKan's
  includes FerretDB, which its setup downloads when it first starts.
- **Start** is the time from starting the app's container until it answers, with its database
  already running. "First start" is a new install, which also creates the tables.
- **First visit** is everything the server sends in the first five seconds after the board shows,
  with an empty browser cache. For Vikunja, that includes files that its service worker
  saves for later.

### Opening a board

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/open-dark.svg"><img src="images/benchmarks/open-light.svg" alt="Time to open boards of 50 and 1,000 cards again, by app. The numbers are in the table below." width="600"></picture>

| | First visit, 50 cards | Again, 50 cards | First visit, 1,000 cards | Again, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 108 ms (136 ms) | 89 ms (110 ms) | 219 ms (285 ms) | 201 ms (251 ms) |
| Boardie, SQLite | 101 ms (123 ms) | 89 ms (106 ms) | 215 ms (282 ms) | 199 ms (238 ms) |
| Planka, PostgreSQL | 852 ms (1.0 s) | 477 ms (962 ms) | 2.8 s (3.0 s) | 2.5 s (2.9 s) |
| WeKan, FerretDB | 2.2 s (2.7 s) | 1.8 s (2.4 s) | 2.4 s (2.7 s) | 2.2 s (2.8 s) |
| Kanboard, SQLite | 152 ms (180 ms) | 141 ms (177 ms) | 1.5 s (1.7 s) | 1.5 s (1.6 s) |
| Kanboard, PostgreSQL | 138 ms (201 ms) | 159 ms (215 ms) | 1.6 s (1.7 s) | 1.6 s (1.7 s) |
| Vikunja, SQLite | 351 ms (384 ms) | 456 ms (560 ms) | 415 ms (467 ms) | 495 ms (544 ms) |
| Vikunja, PostgreSQL | 354 ms (410 ms) | 460 ms (591 ms) | 630 ms (679 ms) | 511 ms (560 ms) |

From going to the address until the first five cards of all five lists are drawn in Chrome.
"First visit" is with an empty cache, and "again" with the files already there. Browser and
server are on the same computer. Over a slower network, the size of the download adds to
the first visit.

Vikunja is slower the second time because its service worker is running by then. In a separate
test, opening the small board again without it took a quarter less time.

An earlier version of this page had Kanboard ahead on small boards, with 115 ms and 141 ms for
Boardie. That was the test. Boardie sends a header (`Cross-Origin-Opener-Policy`) that keeps
other sites from holding on to its window, and because of it Chrome started a new process for
each visit. Kanboard got to use the same process again. Playwright, which drove Chrome, also
makes the first page in a new process slower. Now a visit to any app starts at another site, as
from a new tab, and Playwright isn't used to measure it. All apps were measured again.

### Changing a board in the browser

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/change-dark.svg"><img src="images/benchmarks/change-light.svg" alt="Time to add and to move a card on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Add, 1,000 cards | Move, 50 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 43 ms (48 ms) | 43 ms (51 ms) | 12 ms (21 ms) | 18 ms (26 ms) |
| Boardie, SQLite | 42 ms (48 ms) | 43 ms (56 ms) | 8 ms (12 ms) | 17 ms (25 ms) |
| Planka, PostgreSQL | 44 ms (48 ms) | 116 ms (162 ms) | 406 ms (434 ms) | 773 ms (887 ms) |
| WeKan, FerretDB | 269 ms (315 ms) | 527 ms (675 ms) | 387 ms (466 ms) | 669 ms (861 ms) |
| Kanboard, SQLite | 163 ms (195 ms) | 570 ms (1.4 s) | 29 ms (33 ms) | 166 ms (234 ms) |
| Kanboard, PostgreSQL | 251 ms (292 ms) | 861 ms (2.3 s) | 78 ms (98 ms) | 367 ms (454 ms) |
| Vikunja, SQLite | 60 ms (65 ms) | 59 ms (67 ms) | 30 ms (47 ms) | 34 ms (49 ms) |
| Vikunja, PostgreSQL | 64 ms (79 ms) | 62 ms (71 ms) | 43 ms (54 ms) | 40 ms (53 ms) |

- **Add** is from pressing Enter until the new card is drawn. Boardie, Planka, and Vikunja
  add it to the page. Kanboard loads the board again, which takes longer the more cards it has.
- **Move** is from letting go of a card until the server has answered that it is saved. All
  apps show the card in its new place before that. Planka saves only after the card has
  finished sliding into place, which is most of its 406 ms.

### API

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/api-dark.svg"><img src="images/benchmarks/api-light.svg" alt="Time to add and to move a card through the API on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Move, 50 cards | Add, 1,000 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 7 ms (9 ms) | 7 ms (9 ms) | 7 ms (9 ms) | 7 ms (9 ms) |
| Boardie, SQLite | 4 ms (5 ms) | 4 ms (5 ms) | 4 ms (5 ms) | 4 ms (5 ms) |
| Planka, PostgreSQL | 23 ms (31 ms) | 32 ms (44 ms) | 32 ms (39 ms) | 39 ms (51 ms) |
| WeKan, FerretDB | 140 ms (212 ms) | 424 ms (751 ms) | 191 ms (266 ms) | 383 ms (452 ms) |
| Kanboard, SQLite | 12 ms (13 ms) | 12 ms (15 ms) | 13 ms (16 ms) | 29 ms (32 ms) |
| Kanboard, PostgreSQL | 41 ms (49 ms) | 48 ms (58 ms) | 45 ms (50 ms) | 139 ms (157 ms) |
| Vikunja, SQLite | 5 ms (8 ms) | 10 ms (15 ms) | 5 ms (11 ms) | 10 ms (16 ms) |
| Vikunja, PostgreSQL | 11 ms (23 ms) | 17 ms (24 ms) | 11 ms (15 ms) | 16 ms (21 ms) |

One request at a time, through each app's public API, no faster than eight a second. Moving
a card takes two requests in Vikunja, for the list and for the place in it, and in WeKan,
which wants the card's current revision first. Both are counted.

## How it was measured

- **Computer:** a virtual machine in the cloud with 4 cores of an Intel Xeon at 2.1 GHz,
  15 GB of memory, Linux 6.18, and Docker 29.10.
- **Limits:** the app and its database share two cores, and each container can use 1 GB of
  memory. The browser and the test use the other two cores.
- **Browser:** Chrome 159, with a window of 1600 by 1000 pixels and no graphics card. Playwright
  moves and adds the cards. The boards are opened in a separate Chrome without it.
- **Boards:** the same two in every app, with 50 and 1,000 cards in five lists. Every card has
  a title of 41 characters and a description of two sentences.
- **Runs:** three for each app, one app at a time, each starting with another app.
  Boardie was measured on its own, after the others on the same day. Every run
  starts from the same copy of the data. That gives 15 first visits, 30 repeat visits, 60
  changes in the browser, and 120 API requests for each number.
- **Settings:** the defaults of each project's own Docker Compose file or documentation,
  apart from addresses, passwords, and the limits above. Boardie, Kanboard, and Vikunja
  work with SQLite and with PostgreSQL, so both were measured.
- **Differences between runs:** the median time to open a board differed by up to 27%
  between the runs of most apps, and by up to 42% for the first visit to Kanboard's small
  board. Other work on the same host is the likely reason. Don't read much into small
  differences.

| App | Version | Database |
| --- | --- | --- |
| Boardie | 0.7.1 | SQLite, or PostgreSQL 18 |
| Planka | 2.3.1, Community | PostgreSQL 16 |
| WeKan | 13.90 | FerretDB 1.143.0 with SQLite |
| Kanboard | 1.2.60 | SQLite, or PostgreSQL 18 |
| Vikunja | 2.9.1 | SQLite, or PostgreSQL 18 |

[Focalboard](https://github.com/mattermost-community/focalboard) is left out because it says
that it isn't maintained. Hosted apps such as Trello are left out because their
servers and the network can't be made the same.

Not measured: many people at the same time, attachments, search, phones, and how fast a
change shows in another window.

## Repeat it

You need Linux on Intel, Docker, Node 22 or later, and Chrome. It runs as root, because it
reads the memory of the containers' processes. The eight setups take about two
hours.

```sh
cd benchmark && npm ci && mkdir -p out
curl -fLo out/ferretdb https://github.com/wekan/FerretDB/releases/download/v1.143.0/ferretdb-amd64
chmod +x out/ferretdb
taskset -c 2,3 node run.mjs           # or name the apps: node run.mjs boardie planka
node report.mjs                       # the tables and graphs on this page
```

Each app has two files in `benchmark/apps`: its Docker Compose file, and how to sign in, make
a board, and add and move cards. `BOARDIE_VERSION=0.7.1` picks the version of Boardie, and
`CHROME` the path to Chrome. The test uses ports 8097 to 8099, and leaves Docker volumes
behind whose names start with `kept-`, so that a second run doesn't have to fill the boards again.
