# Load tests

They start a server, fill it with boards, and put it under load. Every test works with Zig and the published reference binary, on SQLite or PostgreSQL. Only Docker, Node, and
`just` are needed.

```sh
just load short --against last      # before a release: the Zig server next to the latest pinned release
just load short both                # both servers next to each other
just load both                      # everything, about 35 minutes
just load growth zig --minutes 60   # one test
```

| Test | What it does |
|---|---|
| `speed` | One person opens, changes, moves, and finds cards |
| `live` | Many people have one board open while somebody changes it |
| `crowd` | Many people work at a fixed pace, each on their own board |
| `large` | Files of 24 MB and long texts, many at once |
| `stalled` | Hundreds of connections that stop halfway, while somebody else works |
| `growth` | Everything at once for a long time, on data that stays the same size |

| Option | |
|---|---|
| `short` | Smaller and shorter, about 3 minutes for each server, and 9 with `--against` |
| `reference`, `zig`, `both`, or a path | Which server, or which program. `zig` without one |
| `--against` | Also runs `last` (the latest pinned release), a tag, `reference`, `zig`, or a program, and fails when the server is slower or larger than it |
| `--database postgres` | Starts a PostgreSQL of its own. SQLite without it |
| `--rounds` | How often to repeat, for the median. 3 with `--against` |
| `--minutes` | How long `growth` runs: 30, or 3 when short |
| `--people`, `--pace` | For `live` and `crowd`: how many people, and requests per second |
| `--save` | Writes the results to a file, as JSON |

## When it fails

- A request fails, or the server stops.
- With `--against`: a time is more than 1.4 times that of the other version and 0.5 ms longer, or
  memory is more than 1.25 times and 8 MB larger. Less than that is noise.
- `large` and `stalled`: over 400 MB, or somebody else waits over half a second.
- `growth`, from 10 minutes on: memory in the last third is over 10% and 5 MB higher than in
  the middle third.

Times from another computer or another day can't be compared, so there are no fixed limits for
them, and both versions take turns. Close other programs, and run it once more before you
believe a small difference. The slowest 1% depends on the disk, so it is shown and never fails.

## When you change a test

- Give each edit a title that wasn't there before (`title()`). With the same title nothing is
  saved, and the server looks fast.
- Check the answers. A server that refuses everything is fast too.
- A growing database looks like a leak, so what a long test adds, it also deletes.
- Memory still rises during the first minutes. Below 10 minutes, compare with another version.

## The public demo

[demo/load](../demo/load) does the same for the demo's program, with the limits of its server
on Fly.io. [benchmark](../benchmark) compares Boardie with other board apps.
