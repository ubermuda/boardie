# Boardie next to other board apps

How much memory Boardie uses and how fast it is, compared with eight other board apps that
you can host yourself: [Planka](https://github.com/plankanban/planka),
[WeKan](https://github.com/wekan/wekan), [Kanboard](https://github.com/kanboard/kanboard),
[Vikunja](https://github.com/go-vikunja/vikunja), [Kaneo](https://github.com/usekaneo/kaneo),
[Kan.bn](https://github.com/kanbn/kan),
[Nextcloud Deck](https://github.com/nextcloud/deck), and
[OpenProject](https://github.com/opf/openproject). Measured on December 30, 2026. For what
each of them can do, see the [feature comparison](comparison.md).

These tests were written by the makers of Boardie. The scripts are in
[benchmark](../benchmark), so you can check them and run them yourself.

## In short

- Boardie reopened a board of 1,000 cards in **85 ms** with either database. Vikunja
  took 265 ms, and Kaneo took 361 ms. With 50 cards, Boardie took 72 ms with SQLite
  and 79 ms with PostgreSQL. Kanboard took 88 ms.
- A new Boardie used **5.5 MB with SQLite** and **36 MB with PostgreSQL**. In use,
  Boardie with PostgreSQL and Kanboard with SQLite were close at 58 and 59 MB.
- Boardie's image was 12 MB. With PostgreSQL, the download grew to 133 MB, more than
  Kanboard (33 MB) or Vikunja (57 MB) with SQLite. A first visit to a 50-card board
  downloaded 142 KB in Boardie and 454 KB in Kanboard.
- SQLite used less memory, but PostgreSQL saved moves faster on the large board
  (17 ms against 21 ms). Vikunja also took 21 ms.

Boardie doesn't yet have due dates, labels, or filters in the web app. See the
[feature comparison](comparison.md) for what each app does.

## Results

Times for opening and changing boards are medians across all visits or changes.
The 95th percentile is in parentheses. Startup, memory, and page downloads are medians
of three runs. Image sizes come from the compressed layers. Shorter bars are better.

### Memory

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/memory-dark.svg"><img src="images/benchmarks/memory-light.svg" alt="Memory of a new install, by app. The numbers are in the table below." width="600"></picture>

| | New install | App | Database | In use | `docker stats`, new install | `docker stats`, in use |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 36 MB | 7.4 MB | 29 MB | 58 MB | 36 MB | 49 MB |
| Boardie, SQLite | 5.5 MB | 5.5 MB | in the app | 15 MB | 6.6 MB | 17 MB |
| Planka, PostgreSQL | 220 MB | 198 MB | 22 MB | 255 MB | 241 MB | 189 MB |
| WeKan, FerretDB | 286 MB | 217 MB | 69 MB | 519 MB | 286 MB | 416 MB |
| Kanboard, SQLite | 45 MB | 45 MB | in the app | 59 MB | 57 MB | 40 MB |
| Vikunja, SQLite | 75 MB | 75 MB | in the app | 102 MB | 118 MB | 56 MB |
| Kaneo, PostgreSQL | 268 MB | 223 MB | 45 MB | 355 MB | 217 MB | 304 MB |
| Kan.bn, PostgreSQL | 296 MB | 267 MB | 30 MB | 430 MB | 339 MB | 372 MB |
| Nextcloud Deck, MariaDB | 273 MB | 100 MB | 173 MB | 404 MB | 331 MB | 351 MB |
| OpenProject, PostgreSQL | 1,681 MB | 1,620 MB | 61 MB | 3,387 MB | 1,724 MB | 3,410 MB |

The first four columns use proportional set size (PSS). Each process counts its share
of shared pages. The total includes the app, its helpers, and its database. We measured
a new install 30 seconds after startup and measured again after 30 timed visits,
40 moves, and 40 additions across both boards. Memory is in MiB, labeled MB here.

`docker stats` leaves out most of the program files that are in memory, and counts some of
the files that Linux keeps there to read them faster. That part changes from run to run.

### Install and start

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/download-dark.svg"><img src="images/benchmarks/download-light.svg" alt="Download of a first visit to a board of 50 cards, by app. The numbers are in the table below." width="600"></picture>

| | Images | First start | Start with data | First visit, 50 cards | First visit, 1,000 cards |
| --- | ---: | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 133 MB | 378 ms | 250 ms | 142 KB | 178 KB |
| Boardie, SQLite | 12 MB | 300 ms | 240 ms | 142 KB | 178 KB |
| Planka, PostgreSQL | 250 MB | 2.7 s | 2.3 s | 2.7 MB | 3.3 MB |
| WeKan, FerretDB | 380 MB | 3.3 s | 2.6 s | 2.9 MB | 2.9 MB |
| Kanboard, SQLite | 33 MB | 742 ms | 344 ms | 454 KB | 671 KB |
| Vikunja, SQLite | 57 MB | 444 ms | 310 ms | 985 KB | 1.0 MB |
| Kaneo, PostgreSQL | 239 MB | 7.5 s | 6.3 s | 1.3 MB | 1.4 MB |
| Kan.bn, PostgreSQL | 371 MB | 4.1 s | 3.6 s | 1.2 MB | 1.2 MB |
| Nextcloud Deck, MariaDB | 676 MB | 19 s | 913 ms | 6.1 MB | 6.1 MB |
| OpenProject, PostgreSQL | 741 MB | 47 s | 46 s | 1.9 MB | 2.1 MB |

- **Images** are the compressed downloads for the app and its database, for Linux on ARM64. WeKan's
  includes FerretDB, which its setup downloads when it first starts, and Deck's includes
  Nextcloud. Shared layers count once. We compressed the locally built OpenProject proxy with gzip.
- **Start** is the time from starting the app's container until it answers, with its database
  already running. "First start" is a new install, which also creates the tables.
- **First visit** is everything the server sends from navigation until five seconds
  after the board appears, starting with an empty browser cache. This includes files
  that Vikunja’s service worker saves for later.

### Opening a board

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/open-dark.svg"><img src="images/benchmarks/open-light.svg" alt="Time to open boards of 50 and 1,000 cards again, by app. The numbers are in the table below." width="600"></picture>

| | First visit, 50 cards | Again, 50 cards | First visit, 1,000 cards | Again, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 71 ms (134 ms) | 79 ms (88 ms) | 82 ms (92 ms) | 85 ms (107 ms) |
| Boardie, SQLite | 64 ms (77 ms) | 72 ms (91 ms) | 78 ms (88 ms) | 85 ms (95 ms) |
| Planka, PostgreSQL | 774 ms (1.1 s) | 353 ms (573 ms) | 1.6 s (1.8 s) | 1.2 s (1.4 s) |
| WeKan, FerretDB | 1.3 s (1.5 s) | 892 ms (1.2 s) | 1.5 s (1.8 s) | 1.1 s (1.4 s) |
| Kanboard, SQLite | 89 ms (100 ms) | 88 ms (104 ms) | 434 ms (958 ms) | 431 ms (477 ms) |
| Vikunja, SQLite | 245 ms (299 ms) | 261 ms (274 ms) | 252 ms (279 ms) | 265 ms (282 ms) |
| Kaneo, PostgreSQL | 428 ms (474 ms) | 306 ms (353 ms) | 422 ms (459 ms) | 361 ms (474 ms) |
| Kan.bn, PostgreSQL | 361 ms (395 ms) | 207 ms (312 ms) | 567 ms (624 ms) | 427 ms (494 ms) |
| Nextcloud Deck, MariaDB | 1.2 s (1.5 s) | 689 ms (967 ms) | 3.4 s (5.0 s) | 2.9 s (3.9 s) |
| OpenProject, PostgreSQL | 1.6 s (2.6 s) | 1.3 s (2.0 s) | 5.3 s (10 s) | 5.8 s (10 s) |

We timed navigation until Chrome drew the first five cards in each of five lists.
"First visit" is with an empty cache, and "again" with the files already there. Browser and
server are on the same computer. Over a slower network, the size of the download adds to
the first visit.

Some apps draw only part of a large board at first. On this Mac, Boardie took
slightly longer on repeat visits than on first visits with either database.

Every visit starts at another site, as from a new tab, in a Chrome that Playwright doesn't
control. Playwright makes the first page in a new process slower, and Chrome starts one for
each visit to Boardie, because Boardie sends a header (`Cross-Origin-Opener-Policy`) that
keeps other sites from holding on to its window.

### Largest Contentful Paint on a 1,000-card Boardie board

In the 90 visits below, Chrome recorded a Largest Contentful Paint (LCP) of **104 ms or less**.
In every visit, the largest element Chrome reported was the first card's title.
LCP measures when that element appeared. The opening times above measure when
five cards appeared in each of the five lists.

| Database | Cache | Visits | Median | 95th percentile | Maximum |
| --- | --- | ---: | ---: | ---: | ---: |
| SQLite | Empty | 15 | 80 ms | 84 ms | 84 ms |
| SQLite | Warm | 30 | 84 ms | 92 ms | 92 ms |
| PostgreSQL 18 | Empty | 15 | 84 ms | 100 ms | 100 ms |
| PostgreSQL 18 | Warm | 30 | 92 ms | 104 ms | 104 ms |

A [repeat of the test](#repeat-just-the-lcp-test) with freshly populated boards took
at most 112 ms to reach LCP across another 90 visits. We kept those results separate.

We measured Boardie 0.25.0 separately on the same Mac with Chrome 159 at 1600 × 1000.
Chrome and Boardie ran locally. We didn't simulate a slower connection or a phone.

Each of three rounds started with a fresh copy of each database. We ran SQLite
first in rounds one and three and PostgreSQL first in round two. We signed in
and opened the small board before timing the large one. For each database in
each round, we cleared the browser cache, service workers, and Cache Storage
before each of five visits. We then made ten visits without clearing them.

The [script](../benchmark/lcp.mjs) registered a `PerformanceObserver` before the
page's scripts ran. After three seconds without interaction, it took the last
`largest-contentful-paint` entry's `startTime`, measured from navigation. It checked
that the page was visible and that all 1,000 cards were in the document. We pooled
visits by database and cache state. With 15 visits, the 95th percentile by nearest
rank is the maximum.

### Changing a board in the browser

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/change-dark.svg"><img src="images/benchmarks/change-light.svg" alt="Time to add and to move a card on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Add, 1,000 cards | Move, 50 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 40 ms (48 ms) | 43 ms (48 ms) | 13 ms (22 ms) | 17 ms (29 ms) |
| Boardie, SQLite | 42 ms (49 ms) | 42 ms (47 ms) | 13 ms (19 ms) | 21 ms (27 ms) |
| Planka, PostgreSQL | 44 ms (49 ms) | 62 ms (90 ms) | 388 ms (407 ms) | 536 ms (567 ms) |
| WeKan, FerretDB | 181 ms (212 ms) | 357 ms (464 ms) | 257 ms (356 ms) | 580 ms (771 ms) |
| Kanboard, SQLite | 78 ms (146 ms) | 316 ms (556 ms) | 31 ms (41 ms) | 160 ms (609 ms) |
| Vikunja, SQLite | 58 ms (65 ms) | 57 ms (65 ms) | 19 ms (32 ms) | 21 ms (35 ms) |
| Kaneo, PostgreSQL | 63 ms (74 ms) | 64 ms (68 ms) | 37 ms (51 ms) | 43 ms (69 ms) |
| Kan.bn, PostgreSQL | 59 ms (68 ms) | 110 ms (116 ms) | 41 ms (65 ms) | 99 ms (117 ms) |
| Nextcloud Deck, MariaDB | 86 ms (95 ms) | 364 ms (375 ms) | 267 ms (293 ms) | 1.2 s (1.3 s) |
| OpenProject, PostgreSQL | 167 ms (273 ms) | 307 ms (443 ms) | 478 ms (630 ms) | 581 ms (1.2 s) |

- **Add** is from pressing Enter, or the button in apps where Enter doesn't add a card,
  until the new card is drawn. Boardie, Planka, and Vikunja
  add it to the page. Kanboard loads the board again, which takes longer the more cards it has.
- **Move** is from letting go of a card until the server has answered that it is saved.
  On the large board, Kanboard took 160 ms to save a move and Deck took 1.2 s.

### API

<picture><source media="(prefers-color-scheme: dark)" srcset="images/benchmarks/api-dark.svg"><img src="images/benchmarks/api-light.svg" alt="Time to add and to move a card through the API on a board of 1,000 cards, by app. The numbers are in the table below." width="600"></picture>

| | Add, 50 cards | Move, 50 cards | Add, 1,000 cards | Move, 1,000 cards |
| --- | ---: | ---: | ---: | ---: |
| Boardie, PostgreSQL | 9 ms (21 ms) | 9 ms (20 ms) | 9 ms (20 ms) | 10 ms (22 ms) |
| Boardie, SQLite | 9 ms (19 ms) | 10 ms (18 ms) | 10 ms (20 ms) | 11 ms (18 ms) |
| Planka, PostgreSQL | 23 ms (39 ms) | 26 ms (42 ms) | 29 ms (46 ms) | 35 ms (49 ms) |
| WeKan, FerretDB | 78 ms (120 ms) | 340 ms (474 ms) | 93 ms (118 ms) | 236 ms (307 ms) |
| Kanboard, SQLite | 20 ms (32 ms) | 16 ms (32 ms) | 20 ms (44 ms) | 37 ms (74 ms) |
| Vikunja, SQLite | 9 ms (18 ms) | 15 ms (26 ms) | 10 ms (30 ms) | 16 ms (25 ms) |
| Kaneo, PostgreSQL | 22 ms (39 ms) | 21 ms (34 ms) | 20 ms (36 ms) | 19 ms (40 ms) |
| Kan.bn, PostgreSQL | 24 ms (41 ms) | 29 ms (50 ms) | 26 ms (44 ms) | 28 ms (49 ms) |
| Nextcloud Deck, MariaDB | 679 ms (718 ms) | 691 ms (720 ms) | 659 ms (700 ms) | 715 ms (769 ms) |
| OpenProject, PostgreSQL | 116 ms (154 ms) | 204 ms (286 ms) | 120 ms (221 ms) | 197 ms (770 ms) |

One request at a time, through each app's public API, no faster than eight a second. Moving
a card takes two requests in Vikunja, for the list and for the place in it, and in WeKan,
which wants the card's current revision first. In OpenProject it takes three. All of them
are counted.

## How it was measured

- **Computer** — Apple M1 Max with 32 GB of memory. Docker Desktop ran Linux 7.0.12
  and Docker Engine 29.7.2 with 10 virtual CPUs and 16 GB of memory.
- **Limits** — Each app and its database shared virtual CPUs 0 and 1. Each container
  had a 1 GB limit, or 2 GB for OpenProject. Chrome and Node ran on macOS without
  CPU pinning. The virtual CPUs weren't reserved for the benchmark.
- **Browser** — Headless Chrome 159 at 1600 × 1000 pixels. Playwright added and moved
  cards. A separate Chrome opened boards.
- **Boards** — Five lists with 50 or 1,000 cards in total. Each card had a 41-character
  title and two sentences of description.
- **Runs** — Three rounds in one session, one setup at a time. Each round started
  with a different setup. Each run restored the same populated volumes. For each
  board size we timed 15 first visits, 30 repeat visits, 60 additions, 60 moves,
  and 120 of each API operation per setup.
- **Settings** — We used the projects' Compose files or documented defaults with
  local addresses, test credentials, and the limits above. OpenProject ran without
  its restart helper. Deck ran in Nextcloud with MariaDB and Redis. We used the
  published Boardie 0.25.0 image with both databases.
- **Background load** — We sampled 34 or 35 other containers about once a minute.
  They used 0.07 of one CPU on average and peaked at 0.55 across 199 samples.
- **Variation** — On repeat visits to the large board, the highest run median was
  2% above the lowest for Boardie with SQLite, 20% for Boardie with PostgreSQL,
  and 42% for OpenProject. The other setups varied by at most 11%. On the small
  board, Planka varied by 37%. Small differences can change order between runs.
- **Repeats** — We repeated one incomplete Deck run after a process exited during
  a memory reading and one OpenProject run after the browser missed the login cookie.

[Taiga](https://github.com/taigaio) 6.10.2 had no native ARM64 images. We excluded it
to avoid timing emulation. The earlier results came from a different computer and
can't show how much a change of server affected performance.

| App | Version | Database |
| --- | --- | --- |
| Boardie | 0.25.0 | SQLite, or PostgreSQL 18 |
| Planka | 2.3.1, Community | PostgreSQL 16 |
| WeKan | 14.05 | FerretDB 1.143.0 with SQLite |
| Kanboard | 1.2.60 | SQLite |
| Vikunja | 2.9.1 | SQLite |
| Kaneo | 2.53.0 | PostgreSQL 16 |
| Kan.bn | 0.9.0 | PostgreSQL 15 |
| Nextcloud Deck | 1.19.4, in Nextcloud 35.0.4 | MariaDB 11.8 |
| OpenProject | 18.0.3 | PostgreSQL 18 |

[Focalboard](https://github.com/mattermost-community/focalboard) is left out because it says
that it isn't maintained. Hosted apps such as Trello are left out because their
servers and the network can't be made the same.

Not measured: many people at the same time, attachments, search, phones, and how fast a
change shows in another window.

## Repeat it

We used Docker Desktop on Apple silicon, Node 26, and Chrome. The ten setups took
about three hours and twenty minutes. Use a fresh checkout and a unique Compose project.
The scripts remove that project's containers and volumes between runs. On macOS,
a read-only BusyBox container joins each service's PID namespace with `SYS_PTRACE`
to read its processes' memory.

```sh
cd benchmark && npm ci && mkdir -p out
curl -fLo out/ferretdb https://github.com/wekan/FerretDB/releases/download/v1.143.0/ferretdb-arm64
chmod +x out/ferretdb
curl -fLo out/deck.tgz https://github.com/nextcloud-releases/deck/releases/download/v1.19.4/deck-v1.19.4.tar.gz
mkdir -p out/deck && tar -xzf out/deck.tgz -C out/deck
docker build --platform linux/arm64 -t openproject/proxy:18.0.3 --build-arg APP_HOST=web --build-arg TAG=18.0.3-slim \
  "https://github.com/opf/openproject-docker-compose.git#stable/18:proxy"
export BENCH_PROJECT=boardie-benchmark DOCKER_DEFAULT_PLATFORM=linux/arm64
node run.mjs boardie-sqlite boardie kanboard-sqlite vikunja-sqlite planka kaneo kanbn wekan deck openproject
node report.mjs
```

Each app has two files in `benchmark/apps`: its Docker Compose file, and how to sign in, make
a board, and add and move cards. `BOARDIE_VERSION=0.25.0` picks the version of Boardie, and
`CHROME` the path to Chrome. The test uses ports 8097 to 8099, and leaves Docker volumes
behind whose names start with `kept-`, so that a second run doesn't have to fill the boards again.

### Repeat just the LCP test

You need Docker, Node 26, Chrome, and free ports 8097 and 8099. Start in the repository root.

```sh
cd benchmark
npm ci
BOARDIE_VERSION=0.25.0 node lcp.mjs
```

Set `CHROME` if Chrome is installed elsewhere. The script creates its own boards,
removes its temporary Docker projects after a successful run, and prints the table.
It also prints the path to the raw visits. To rebuild the table without running
Chrome again, pass that path to `node lcp.mjs --report`.
