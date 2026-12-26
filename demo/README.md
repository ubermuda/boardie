# The public demo

What runs at [demo.boardie.net](https://demo.boardie.net): a small program in front of an
unchanged, published Boardie. Everybody shares one board, which starts again every hour. It
isn't part of the app, and nobody needs it for their own Boardie.

- **Visitors can** add, edit, move, and archive cards, and use checklists and comments.
- **They can't** change lists or the board, upload files, post links, or reach settings, keys,
  sign-in, or MCP. Boardie sees them as an agent, so it refuses its settings by itself too.
- **Limits:** 3,000 visitors at once, 2,000 characters in a text, 200 new cards between resets,
  1 change per second for each address, and 4 per second for everybody. Long texts can take
  1 MB together between resets.
- **Traffic:** it closes for the rest of the month once its traffic costs $2. The count is the
  program's own estimate, by what Fly.io asks for each region, and refused visits still send
  a little, so also look at the bill on Fly.io.
- **Memory:** Boardie sends each change once, and the program passes it on to all visitors.
  In a test with 256 MB it held 16,000 of them. Answers can take 24 MB together until they
  are sent.

| File | What it does |
|---|---|
| `filter.go` | What visitors can do |
| `live.go` | Passes live updates on to everybody |
| `cache.go` | Keeps answers until something changes |
| `boardie.go` | Starts Boardie, makes the board, and puts it back |
| `traffic.go` | Counts what was sent, and what it costs |
| `board.json` | The board |
| `demo.css` | Hides what is turned off, and says that it is a demo |
| `fly.toml` | The server on Fly.io |

## Change or update it

Test with `scripts/go -C demo test ./...` from the top of the repository, which `just check`
does too. For another version of Boardie, change `BOARDIE` in the `Dockerfile`. Then, in this
folder:

```sh
# The files of the web app, which come from a CDN (DEMO_ASSETS_URL in fly.toml)
mkdir files && docker run --rm ghcr.io/ubermuda/boardie:<version> assets | tar x -C files
wrangler pages deploy files --project-name boardie-assets --branch main

fly deploy --ha=false   # two servers would each have their own board
```

`fly apps restart` puts the board back before the hour, for example to remove something.

Behind something else than Fly.io, visitors could make up the `Fly-Client-IP` header and get
around the limits for each address.
