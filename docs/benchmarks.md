# Boardie next to other board apps

How much memory Boardie uses and how fast it is, compared with four other board apps that
you can host yourself: [Planka](https://github.com/plankanban/planka),
[WeKan](https://github.com/wekan/wekan), [Kanboard](https://github.com/kanboard/kanboard),
and [Vikunja](https://github.com/go-vikunja/vikunja). Measured on December 25, 2026.

These tests were written by the makers of Boardie. The scripts are in
[benchmark](../benchmark), so you can check them and run them yourself.

## In short

- **Large boards:** Boardie opens a board of 1,000 cards in 254 ms. Vikunja takes about
  0.7 s, Kanboard about 2 s, WeKan 2.5 s, and Planka 2.9 s. Vikunja loads only the first 25
  cards of each list, and WeKan also loads a board this large in parts.
- **Small boards:** with 50 cards, Kanboard with SQLite is the fastest: 115 ms, and 141 ms
  for Boardie.
- **Download:** a first visit to Boardie downloads 114 KB. The others send between 454 KB
  and 2.9 MB.
- **Memory:** a new Boardie 0.3.0 with PostgreSQL uses 80 MB. Kanboard uses less, both
  with SQLite (42 MB) and with PostgreSQL (77 MB). So does Vikunja with SQLite (73 MB). The
  next release of Boardie can use SQLite too, and then needs 37 MB.
- **Images:** Kanboard with SQLite is the smallest install of the released versions, with
  33 MB to download. Boardie with PostgreSQL is 140 MB, of which 123 MB is PostgreSQL.

The other apps do much more than Boardie, and some of the difference pays for that:

- **Planka:** members, due dates, a stopwatch, custom fields, and notifications.
- **WeKan:** members, swimlanes, calendars, Gantt charts, and rules.
- **Kanboard:** members, swimlanes, time estimates, recurring tasks, and plugins.
- **Vikunja:** teams, sharing, list, table, and Gantt views, and CalDAV.

Boardie has none of these. It is made for one person. If you need them, a faster board is
no use to you.

## Results

Times are the median, with the 95th percentile in brackets. Everything else is the median
of three runs. "Next release" is Boardie built from its main branch at `4a67411`,
because SQLite isn't in 0.3.0.

### Memory

| | New install | App | Database | In use | `docker stats`, new install | `docker stats`, in use |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 80 MB | 34 MB | 46 MB | 99 MB | 80 MB | 64 MB |
| Boardie, SQLite (next release) | 37 MB | 37 MB | in the app | 51 MB | 10 MB | 24 MB |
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
the files that Linux keeps there to read them faster. That part changes from run to run,
so an app can show less in use than when new. By that measure, a new Boardie 0.3.0 also
uses slightly more than Vikunja with PostgreSQL.

### Install and start

| | Images | First start | Start with data | First visit, 50 cards | First visit, 1,000 cards |
| --- | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 140 MB | 433 ms | 231 ms | 114 KB | 142 KB |
| Boardie, SQLite (next release) | 19 MB | 241 ms | 224 ms | 114 KB | 142 KB |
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

| | First visit, 50 cards | Again, 50 cards | First visit, 1,000 cards | Again, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 159 ms (185 ms) | 141 ms (166 ms) | 254 ms (315 ms) | 254 ms (316 ms) |
| Boardie, SQLite (next release) | 153 ms (202 ms) | 153 ms (192 ms) | 246 ms (333 ms) | 238 ms (334 ms) |
| Planka, PostgreSQL | 1.1 s (1.3 s) | 534 ms (706 ms) | 3.7 s (4.7 s) | 2.9 s (3.4 s) |
| WeKan, FerretDB | 2.4 s (3.2 s) | 1.8 s (2.6 s) | 3.3 s (3.9 s) | 2.5 s (3.1 s) |
| Kanboard, SQLite | 142 ms (182 ms) | 115 ms (173 ms) | 1.8 s (2.4 s) | 1.8 s (1.9 s) |
| Kanboard, PostgreSQL | 213 ms (260 ms) | 175 ms (210 ms) | 2.0 s (2.4 s) | 2.0 s (2.3 s) |
| Vikunja, SQLite | 431 ms (724 ms) | 576 ms (990 ms) | 541 ms (703 ms) | 710 ms (820 ms) |
| Vikunja, PostgreSQL | 454 ms (587 ms) | 592 ms (699 ms) | 550 ms (666 ms) | 684 ms (870 ms) |

From going to the address until the first five cards of all five lists are drawn in Chrome.
"First visit" is with an empty cache, and "again" with the files already there. Browser and
server are on the same computer. Over a slower network, the size of the download adds to
the first visit.

Vikunja is slower the second time because its service worker is running by then. Without the
service worker, opening the small board again took 536 ms instead of 713 ms in a separate test.

### Changing a board in the browser

| | Add, 50 cards | Add, 1,000 cards | Move, 50 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 40 ms (47 ms) | 42 ms (46 ms) | 11 ms (15 ms) | 22 ms (29 ms) |
| Boardie, SQLite (next release) | 41 ms (47 ms) | 41 ms (49 ms) | 9 ms (13 ms) | 19 ms (30 ms) |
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

| | Add, 50 cards | Move, 50 cards | Add, 1,000 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 6 ms (7 ms) | 7 ms (8 ms) | 6 ms (7 ms) | 6 ms (7 ms) |
| Boardie, SQLite (next release) | 4 ms (6 ms) | 4 ms (5 ms) | 4 ms (6 ms) | 4 ms (5 ms) |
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
- **Browser:** Chrome 159, with a window of 1600 by 1000 pixels.
- **Boards:** the same two in every app, with 50 and 1,000 cards in five lists. Every card has
  a title of 41 characters and a description of two sentences.
- **Runs:** three for each app, one app at a time, each starting with another app. Every run
  starts from the same copy of the data. That gives 15 first visits, 30 repeat visits, 60
  changes in the browser, and 120 API requests for each number.
- **Settings:** the defaults of each project's own Docker Compose file or documentation,
  apart from addresses, passwords, and the limits above. Kanboard and Vikunja work with
  SQLite and with PostgreSQL, so both were measured.
- **Differences between runs:** the median time to open a board differed by less than 50%
  between the runs of most apps, and by up to 72% for Vikunja with SQLite. Other work on the
  same host is the likely reason. Don't read much into small differences.

| App | Version | Database |
| --- | --- | --- |
| Boardie | 0.3.0, and `4a67411` with SQLite | PostgreSQL 18 |
| Planka | 2.3.1, Community | PostgreSQL 16 |
| WeKan | 13.90 | FerretDB 1.143.0 with SQLite |
| Kanboard | 1.2.60 | SQLite, or PostgreSQL 18 |
| Vikunja | 2.9.1 | SQLite, or PostgreSQL 18 |

[Focalboard](https://github.com/mattermost-community/focalboard) is left out because it says
that it isn't maintained. Hosted apps such as Trello are left out because their
servers and the network can't be made the same.

Not measured: many people at the same time, attachments, search, phones, and how fast a
change shows in another window.

The memory in the [README](../README.md) is lower because it is measured in another way, on
another computer.

## Repeat it

You need Linux on Intel, Docker, Node 22 or later, and Chrome. It runs as root, because it
reads the memory of the containers' processes. The seven released setups take about two
hours.

```sh
cd benchmark && npm ci && mkdir -p out
curl -fLo out/ferretdb https://github.com/wekan/FerretDB/releases/download/v1.143.0/ferretdb-amd64
chmod +x out/ferretdb
docker build -t boardie:main ..       # only for Boardie with SQLite
taskset -c 2,3 node run.mjs           # or name the apps: node run.mjs boardie planka
node report.mjs                       # the tables on this page
```

Each app has two files in `benchmark/apps`: its Docker Compose file, and how to sign in, make
a board, and add and move cards. `BOARDIE_VERSION=0.3.0` picks the version of Boardie, and
`CHROME` the path to Chrome. The test uses ports 8098 and 8099, and leaves Docker volumes
behind whose names start with `kept-`, so that a second run doesn't have to fill the boards again.
