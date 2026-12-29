# The public demo

The [public demo](https://demo.boardie.net) runs in front of an unchanged, published
Boardie. Everybody shares one board, which starts again every hour. It
isn't part of the app, and nobody needs it for their own Boardie.

- **Visitors can** add, edit, move, assign, and archive cards, and use checklists and comments.
- **Everybody gets a name,** such as Curious Wren, so people see who did what. Nobody types one.
  A cookie keeps it until the browser is closed. There are 1,000 names: somebody new gets the
  one that wasn't used for the longest time, and with more people online, some share one.
- **They can't** change lists or the board, upload files, post links, or reach settings, keys,
  sign-in, or MCP. None of them owns the install, so Boardie refuses its settings by itself too.
- **Limits:** 3,000 visitors at once, 2,000 characters in a text, 200 new cards between resets,
  1 change per second for each address, and 4 per second for everybody. Long texts can take
  1 MB together between resets.
- **Traffic:** it closes for the rest of the month once its traffic costs $2. The count is the
  program's own estimate, by what Fly.io asks for each region, and refused visits still send
  a little, so also look at the bill on Fly.io.
  Each address gets at most a hundredth of that in a day, which is enough for hundreds of
  visits. Whoever asks for too much for too long gets no answer at all, and that isn't counted.
- **Memory:** Boardie sends each change once, and the program passes it on to all visitors.
  Answers can take 24 MB together until they are sent.

- **Visitors are counted** without a script or the cookie above, and only totals are kept, by day: how
  many came, how many changed something, the most pages open at once, the region where they came
  in, and the site whose link they followed. To know somebody again on the same day, a hash of
  the address, the browser's name and version, and its language stays in memory, made with a
  secret that changes each day. All of that is in every request. People who share an address and
  have the same browser count as one, and somebody with two browsers, or after a restart, can
  count twice. At most 20 count for one address.

| File | What it does |
|---|---|
| `main.zig` | Starts the demo, handles connections, and schedules resets |
| `app.zig`, `http.zig` | Serve visitors and send requests to Boardie |
| `filter.zig` | Checks what visitors can do and counts traffic |
| `guests.zig` | Gives visitors their names |
| `live.zig` | Passes live updates on to everybody |
| `cache.zig` | Keeps answers until something changes and fills in each visitor's name |
| `boardie.zig` | Starts Boardie, makes the board, and puts it back |
| `visitors.zig` | Counts who comes |
| `tests.zig`, `proxy_test.zig` | Check the counts, limits, and what visitors see |
| `board.json` | The board |
| `demo.css` | Hides what is turned off, and says that it is a demo |
| `demo.js` | Keeps the shortcut for attaching a file from opening a window |
| `load/` | Puts a copy of the demo under load |
| `fly.toml` | The server on Fly.io |

## Change or update it

Run `docker build --target demo demo` from the top of the repository to build the
Zig program with safety checks and run its tests. Docker supplies the pinned Zig
compiler, musl, and zlib. The Go files remain for comparison. The separate
`load/` benchmark still runs in Go.

The image uses the same traffic and visitor totals as before. For another version
of Boardie, change `BOARDIE` in the `Dockerfile`. Then, in this folder, run

```sh
fly deploy --ha=false   # two servers would each have their own board
```

The files of the web app come from this server too. A CDN (`DEMO_ASSETS_URL`) made the first
visit slower, 0.6 instead of 0.3 s in Lighthouse, because browsers need a second connection.

`fly apps restart` puts the board back before the hour, for example to remove something.

The names in `DEMO_ALSO` lead to the demo for now, with a temporary redirect. Each needs a
certificate (`fly certs add <name>`), and DNS records that point to the app.

`fly ssh console -u nonroot -C "demo visitors"` shows how many came in the last 30 days. Checks of your own
don't count when they send the header `X-Demo-Check: 1`. To leave out your own browsers, choose a
long random word, set it with `fly secrets set DEMO_UNCOUNTED=<word>`, and open
`https://<your demo>/<word>` once in each. A cookie remembers it for 400 days.

Behind something else than Fly.io, visitors could make up the `Fly-Client-IP` header and get
around the limits for each address.
