# Boardie next to other board apps

How much memory Boardie uses and how fast it is, compared with nine other board apps that
you can host yourself: [Planka](https://github.com/plankanban/planka),
[WeKan](https://github.com/wekan/wekan), [Kanboard](https://github.com/kanboard/kanboard),
[Vikunja](https://github.com/go-vikunja/vikunja), [Kaneo](https://github.com/usekaneo/kaneo),
[Kan.bn](https://github.com/kanbn/kan), [Taiga](https://github.com/taigaio),
[Nextcloud Deck](https://github.com/nextcloud/deck), and
[OpenProject](https://github.com/opf/openproject). Measured on December 28, 2026. For what
each of them can do, see the [feature comparison](comparison.md).

These tests were written by the makers of Boardie. The scripts are in
[benchmark](../benchmark), so you can check them and run them yourself.

## In short

- **Large boards:** Boardie opens a board of 1,000 cards in 127 ms. Vikunja takes 0.6 s,
  Kaneo 0.7 s, and Kan.bn and Taiga about 1 s. Kanboard takes 1.7 s, WeKan 2.4 s, Planka
  3.1 s, OpenProject 6.2 s, and Deck 7.6 s. Vikunja, WeKan, Kaneo, and Taiga load or draw
  only part of a board this large at first.
- **Small boards:** Boardie opens a board of 50 cards in 86 ms. Kanboard is next, with
  156 ms.
- **Download:** a first visit to Boardie downloads 132 KB. The others send between 454 KB
  and 6.1 MB.
- **Memory:** a new Boardie with SQLite uses 38 MB, Kanboard 42 MB, and Vikunja 69 MB. With
  PostgreSQL, Boardie uses 73 MB. The others start at 222 MB, and OpenProject uses 1.7 GB.
- **Images:** Boardie with SQLite is the smallest install, with 20 MB to download. Kanboard
  is 33 MB. Boardie with PostgreSQL is 143 MB, of which 123 MB is PostgreSQL.

All the other apps do more than Boardie, and some of the difference pays for that. Each has
due dates, labels, filters, and search, for example, and Boardie has none of these.
OpenProject and Taiga are made for whole projects, and Deck is a part of Nextcloud. If you
need what they do, a faster board is no use to you. The
[feature comparison](comparison.md) lists the differences.

## Results

Times are the median, with the 95th percentile in brackets. Everything else is the median
of three runs. In the graphs, shorter is better.

### Memory

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/memory-dark.svg"><img src="images/benchmarks/memory-light.svg" alt="Memory of a new install, by app. The numbers are in the table below." width="600"></picture>

| | New install | App | Database | In use | `docker stats`, new install | `docker stats`, in use |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 73 MB | 37 MB | 36 MB | 96 MB | 69 MB | 63 MB |
| Boardie, SQLite | 38 MB | 38 MB | in the app | 55 MB | 34 MB | 26 MB |
| Planka, PostgreSQL | 222 MB | 193 MB | 29 MB | 257 MB | 242 MB | 267 MB |
| WeKan, FerretDB | 282 MB | 217 MB | 65 MB | 505 MB | 251 MB | 378 MB |
| Kanboard, SQLite | 42 MB | 42 MB | in the app | 56 MB | 24 MB | 41 MB |
| Vikunja, SQLite | 69 MB | 69 MB | in the app | 95 MB | 25 MB | 46 MB |
| Kaneo, PostgreSQL | 272 MB | 223 MB | 49 MB | 363 MB | 291 MB | 314 MB |
| Kan.bn, PostgreSQL | 281 MB | 251 MB | 30 MB | 425 MB | 242 MB | 374 MB |
| Taiga, PostgreSQL | 995 MB | 967 MB | 28 MB | 1,102 MB | 977 MB | 1,145 MB |
| Nextcloud Deck, MariaDB | 250 MB | 95 MB | 156 MB | 355 MB | 452 MB | 374 MB |
| OpenProject, PostgreSQL | 1,731 MB | 1,657 MB | 63 MB | 3,257 MB | 1,884 MB | 3,255 MB |

The first four columns are the memory of all processes of the app and its database, with
shared memory counted once (PSS). "New install" is 30 seconds after the first start. "In
use" is after opening both boards 30 times, and moving and adding 80 cards.

`docker stats` leaves out most of the program files that are in memory, and counts some of
the files that Linux keeps there to read them faster. That part changes from run to run.

### Install and start

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/download-dark.svg"><img src="images/benchmarks/download-light.svg" alt="Download of a first visit to a board of 50 cards, by app. The numbers are in the table below." width="600"></picture>

| | Images | First start | Start with data | First visit, 50 cards | First visit, 1,000 cards |
| --- | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 143 MB | 396 ms | 233 ms | 132 KB | 162 KB |
| Boardie, SQLite | 20 MB | 340 ms | 213 ms | 132 KB | 162 KB |
| Planka, PostgreSQL | 252 MB | 3.7 s | 3.5 s | 2.7 MB | 3.3 MB |
| WeKan, FerretDB | 382 MB | 4.5 s | 3.5 s | 2.9 MB | 2.9 MB |
| Kanboard, SQLite | 33 MB | 697 ms | 337 ms | 454 KB | 671 KB |
| Vikunja, SQLite | 61 MB | 330 ms | 293 ms | 985 KB | 1.0 MB |
| Kaneo, PostgreSQL | 241 MB | 9.1 s | 7.9 s | 1.3 MB | 1.4 MB |
| Kan.bn, PostgreSQL | 375 MB | 5.3 s | 5.4 s | 1.2 MB | 1.2 MB |
| Taiga, PostgreSQL | 560 MB | 23 s | 8.4 s | 5.7 MB | 7.2 MB |
| Nextcloud Deck, MariaDB | 687 MB | 20 s | 742 ms | 6.1 MB | 6.1 MB |
| OpenProject, PostgreSQL | 747 MB | 84 s | 58 s | 1.9 MB | 2.1 MB |

- **Images** are the compressed downloads for the app and its database, for Intel. WeKan's
  includes FerretDB, which its setup downloads when it first starts, and Deck's includes
  Nextcloud.
- **Start** is the time from starting the app's container until it answers, with its database
  already running. "First start" is a new install, which also creates the tables.
- **First visit** is everything the server sends in the first five seconds after the board shows,
  with an empty browser cache. For Vikunja, that includes files that its service worker
  saves for later.

### Opening a board

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/open-dark.svg"><img src="images/benchmarks/open-light.svg" alt="Time to open boards of 50 and 1,000 cards again, by app. The numbers are in the table below." width="600"></picture>

| | First visit, 50 cards | Again, 50 cards | First visit, 1,000 cards | Again, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 99 ms (118 ms) | 85 ms (107 ms) | 142 ms (171 ms) | 128 ms (153 ms) |
| Boardie, SQLite | 114 ms (158 ms) | 86 ms (118 ms) | 143 ms (278 ms) | 127 ms (227 ms) |
| Planka, PostgreSQL | 1.1 s (1.3 s) | 617 ms (1.1 s) | 3.5 s (3.8 s) | 3.1 s (3.3 s) |
| WeKan, FerretDB | 2.6 s (3.5 s) | 2.2 s (2.7 s) | 2.8 s (3.9 s) | 2.4 s (3.0 s) |
| Kanboard, SQLite | 165 ms (211 ms) | 156 ms (228 ms) | 1.7 s (1.8 s) | 1.7 s (2.0 s) |
| Vikunja, SQLite | 418 ms (493 ms) | 520 ms (662 ms) | 487 ms (559 ms) | 598 ms (775 ms) |
| Kaneo, PostgreSQL | 769 ms (925 ms) | 691 ms (899 ms) | 896 ms (1.0 s) | 672 ms (900 ms) |
| Kan.bn, PostgreSQL | 542 ms (636 ms) | 471 ms (722 ms) | 1.0 s (1.2 s) | 958 ms (1.3 s) |
| Taiga, PostgreSQL | 619 ms (880 ms) | 557 ms (784 ms) | 1.0 s (2.1 s) | 1.0 s (1.6 s) |
| Nextcloud Deck, MariaDB | 3.2 s (4.0 s) | 1.8 s (3.1 s) | 9.7 s (12 s) | 7.6 s (10 s) |
| OpenProject, PostgreSQL | 2.0 s (2.6 s) | 1.7 s (2.1 s) | 7.8 s (13 s) | 6.2 s (17 s) |

From going to the address until the first five cards of all five lists are drawn in Chrome.
"First visit" is with an empty cache, and "again" with the files already there. Browser and
server are on the same computer. Over a slower network, the size of the download adds to
the first visit.

Vikunja is slower the second time because its service worker is running by then. In a separate
test, opening the small board again without it took a quarter less time.

Every visit starts at another site, as from a new tab, in a Chrome that Playwright doesn't
control. Playwright makes the first page in a new process slower, and Chrome starts one for
each visit to Boardie, because Boardie sends a header (`Cross-Origin-Opener-Policy`) that
keeps other sites from holding on to its window.

### Changing a board in the browser

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/change-dark.svg"><img src="images/benchmarks/change-light.svg" alt="Time to add and to move a card on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Add, 1,000 cards | Move, 50 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 40 ms (47 ms) | 42 ms (50 ms) | 11 ms (17 ms) | 17 ms (23 ms) |
| Boardie, SQLite | 40 ms (48 ms) | 44 ms (55 ms) | 7 ms (12 ms) | 14 ms (24 ms) |
| Planka, PostgreSQL | 42 ms (55 ms) | 111 ms (153 ms) | 402 ms (434 ms) | 713 ms (802 ms) |
| WeKan, FerretDB | 233 ms (313 ms) | 485 ms (614 ms) | 359 ms (588 ms) | 735 ms (1.0 s) |
| Kanboard, SQLite | 154 ms (191 ms) | 764 ms (1.5 s) | 22 ms (30 ms) | 173 ms (245 ms) |
| Vikunja, SQLite | 58 ms (66 ms) | 59 ms (67 ms) | 28 ms (40 ms) | 29 ms (40 ms) |
| Kaneo, PostgreSQL | 238 ms (315 ms) | 233 ms (301 ms) | 46 ms (65 ms) | 47 ms (66 ms) |
| Kan.bn, PostgreSQL | 67 ms (96 ms) | 250 ms (347 ms) | 49 ms (72 ms) | 178 ms (207 ms) |
| Taiga, PostgreSQL | 315 ms (444 ms) | 396 ms (557 ms) | 47 ms (79 ms) | 86 ms (134 ms) |
| Nextcloud Deck, MariaDB | 317 ms (368 ms) | 890 ms (1.1 s) | 327 ms (413 ms) | 2.5 s (2.7 s) |
| OpenProject, PostgreSQL | 217 ms (398 ms) | 559 ms (890 ms) | 466 ms (738 ms) | 1.3 s (2.5 s) |

- **Add** is from pressing Enter, or the button in apps where Enter doesn't add a card,
  until the new card is drawn. Boardie, Planka, and Vikunja
  add it to the page. Kanboard loads the board again, which takes longer the more cards it has.
- **Move** is from letting go of a card until the server has answered that it is saved. All
  apps show the card in its new place before that. Planka saves only after the card has
  finished sliding into place, which is most of its 402 ms.

### API

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/api-dark.svg"><img src="images/benchmarks/api-light.svg" alt="Time to add and to move a card through the API on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Move, 50 cards | Add, 1,000 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 5 ms (7 ms) | 6 ms (7 ms) | 5 ms (8 ms) | 6 ms (8 ms) |
| Boardie, SQLite | 3 ms (5 ms) | 4 ms (5 ms) | 3 ms (4 ms) | 3 ms (4 ms) |
| Planka, PostgreSQL | 17 ms (22 ms) | 23 ms (29 ms) | 24 ms (30 ms) | 30 ms (38 ms) |
| WeKan, FerretDB | 129 ms (155 ms) | 341 ms (619 ms) | 154 ms (200 ms) | 330 ms (380 ms) |
| Kanboard, SQLite | 9 ms (11 ms) | 10 ms (13 ms) | 10 ms (12 ms) | 24 ms (32 ms) |
| Vikunja, SQLite | 4 ms (7 ms) | 8 ms (11 ms) | 4 ms (10 ms) | 8 ms (11 ms) |
| Kaneo, PostgreSQL | 16 ms (21 ms) | 15 ms (21 ms) | 15 ms (20 ms) | 14 ms (19 ms) |
| Kan.bn, PostgreSQL | 23 ms (30 ms) | 27 ms (35 ms) | 23 ms (27 ms) | 27 ms (33 ms) |
| Taiga, PostgreSQL | 115 ms (153 ms) | 31 ms (42 ms) | 125 ms (150 ms) | 52 ms (65 ms) |
| Nextcloud Deck, MariaDB | 476 ms (494 ms) | 488 ms (510 ms) | 488 ms (556 ms) | 570 ms (610 ms) |
| OpenProject, PostgreSQL | 148 ms (235 ms) | 266 ms (371 ms) | 142 ms (186 ms) | 247 ms (357 ms) |

One request at a time, through each app's public API, no faster than eight a second. Moving
a card takes two requests in Vikunja, for the list and for the place in it, and in WeKan,
which wants the card's current revision first. In OpenProject it takes three. All of them
are counted.

## How it was measured

- **Computer:** a virtual machine in the cloud with 4 cores of an Intel Xeon at 2.8 GHz,
  15 GB of memory, Linux 6.18, and Docker 29.10.
- **Limits:** the app and its database share two cores, and each container can use 1 GB of
  memory. OpenProject ran out with that, so each of its containers can use 2 GB. Its
  documentation asks for 4 GB in all. The browser and the test use the other two cores.
- **Browser:** Chrome 159, with a window of 1600 by 1000 pixels and no graphics card. Playwright
  moves and adds the cards. The boards are opened in a separate Chrome without it.
- **Boards:** the same two in every app, with 50 and 1,000 cards in five lists. Every card has
  a title of 41 characters and a description of two sentences.
- **Runs:** three for each app, one app at a time, each starting with another app.
  Every run
  starts from the same copy of the data. That gives 15 first visits, 30 repeat visits, 60
  changes in the browser, and 120 API requests for each number.
- **Settings:** the defaults of each project's own Docker Compose file or documentation,
  apart from addresses, passwords, and the limits above. OpenProject runs without the
  helper that restarts broken containers. Deck has no setup of its own, so it runs on
  Nextcloud's image with MariaDB and Redis. Boardie was measured with SQLite and with
  PostgreSQL. Kanboard and Vikunja also work with PostgreSQL, but were measured only with
  SQLite this time.
- **Differences between runs:** the median time to open a board differed by up to 45%
  between the runs of most apps. It was up to 73% for Boardie with SQLite, 50% for Taiga,
  and 109% for OpenProject, because the computer got slower near the end of their last
  runs. Don't read much into small differences.
- **Repeated:** one run of Kan.bn, because a new card never showed, and one of Taiga, because
  Docker failed to create its containers.

The numbers can't be compared with those that were here before, from a slower computer.

| App | Version | Database |
| --- | --- | --- |
| Boardie | 0.20.0 | SQLite, or PostgreSQL 18 |
| Planka | 2.3.1, Community | PostgreSQL 16 |
| WeKan | 14.05 | FerretDB 1.143.0 with SQLite |
| Kanboard | 1.2.60 | SQLite |
| Vikunja | 2.9.1 | SQLite |
| Kaneo | 2.53.0 | PostgreSQL 16 |
| Kan.bn | 0.9.0 | PostgreSQL 15 |
| Taiga | 6.10.2 | PostgreSQL 12 |
| Nextcloud Deck | 1.19.4, in Nextcloud 35.0.4 | MariaDB 11.8 |
| OpenProject | 18.0.3 | PostgreSQL 18 |

[Focalboard](https://github.com/mattermost-community/focalboard) is left out because it says
that it isn't maintained. Hosted apps such as Trello are left out because their
servers and the network can't be made the same.

Not measured: many people at the same time, attachments, search, phones, and how fast a
change shows in another window.

## Repeat it

You need Linux on Intel, Docker, Node 22 or later, and Chrome. It runs as root, because it
reads the memory of the containers' processes. The 13 setups take about four and a half
hours.

```sh
cd benchmark && npm ci && mkdir -p out
curl -fLo out/ferretdb https://github.com/wekan/FerretDB/releases/download/v1.143.0/ferretdb-amd64
chmod +x out/ferretdb
curl -fLo out/deck.tgz https://github.com/nextcloud-releases/deck/releases/download/v1.19.4/deck-v1.19.4.tar.gz
mkdir -p out/deck && tar -xzf out/deck.tgz -C out/deck
docker build -t openproject/proxy:18.0.3 --build-arg APP_HOST=web --build-arg TAG=18.0.3-slim \
  "https://github.com/opf/openproject-docker-compose.git#stable/18:proxy"
taskset -c 2,3 node run.mjs           # or name the apps: node run.mjs boardie planka
node report.mjs                       # the tables and graphs on this page
```

Each app has two files in `benchmark/apps`: its Docker Compose file, and how to sign in, make
a board, and add and move cards. `BOARDIE_VERSION=0.7.1` picks the version of Boardie, and
`CHROME` the path to Chrome. The test uses ports 8097 to 8099, and leaves Docker volumes
behind whose names start with `kept-`, so that a second run doesn't have to fill the boards again.

## Go and Zig comparison, December 2026

These are historical results transcribed from the earlier language-comparison
guide. They were not rerun for the move to `server/` and do not measure this branch.

On December 26, 2026, both servers complete, on the same machine. Go has a memory limit of 32 MB, as in its
image, and in brackets one of 200 MB where that makes a difference. Zig has its safety checks on, except in
the rows with a *, which were measured without them. They cost up to 15% of the speed.

| | Go | Zig |
| --- | --- | --- |
| Memory, just started | 37 MB | 7 MB |
| Memory, after opening large boards | 66 MB | 19 MB |
| Memory, 500 people following | 86 MB (94) | 21 MB |
| Opening a board with 1,000 cards | 7.7 ms | 5.9 ms |
| Changing a card, SQLite on disk * | 0.94 ms | 0.30 ms |
| A change reaches all of 500 people | 57 ms (9) | 5 ms |
| 1,000 people with 1,000 boards on PostgreSQL, 300 requests a second * | can't keep up (4.5 to 5.2 ms, 123 MB) | 3 ms, 26 MB |
| Each of 20 small servers, after some use | 18 MB | 2 MB |
| Smallest container that opens 1,000 cards * | 32 MB | 12 MB |
| Program | 50 MB | 9 MB |
| Image to download | 20 MB | 12 MB |

Two things to know when comparing. Go gives everybody who follows a goroutine of their own, and the Zig
server first had a thread for each: then it used about as much memory as Go with 1,000 people. Most of the gain
there is from following with one thread, which could be done in Go too. And Zig sends pages that are 7 to
19% larger, because it compresses them less.
