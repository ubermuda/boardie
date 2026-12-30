# Go and Zig comparison, December 2026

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
