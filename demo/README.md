# The public demo

What runs at [demo.boardie.net](https://demo.boardie.net): a small program in front of an
unchanged, published Boardie. Everybody shares one board, which starts again every hour. It
isn't part of the app, and nobody needs it for their own Boardie.

- **Visitors can** add, edit, move, and archive cards, and use checklists and comments.
- **They can't** change lists or the board, upload files, post links, or reach settings, keys,
  sign-in, or MCP. Boardie sees them as an agent, so it refuses its settings by itself too.
- **Limits:** 200 visitors at once, 2,000 characters in a text, 200 new cards between resets,
  1 change per second for each address, and 4 per second for everybody.
- **Traffic:** it closes for the rest of the month after 20 GB. The count is the program's own
  estimate, and refused visits still send a little, so also look at the bill on Fly.io.

| File | What it does |
|---|---|
| `filter.go` | What visitors can do |
| `boardie.go` | Starts Boardie, makes the board, and puts it back |
| `traffic.go` | Counts what was sent |
| `board.json` | The board |
| `demo.css` | Hides what is turned off, and says that it is a demo |
| `fly.toml` | The server on Fly.io |

## Change or update it

Test with `scripts/go -C demo test ./...` from the top of the repository, which `just check`
does too. For another version of Boardie, change `BOARDIE` in the `Dockerfile`. Then, in this
folder:

```sh
fly deploy --ha=false   # two servers would each have their own board
```

`fly apps restart` puts the board back before the hour, for example to remove something.

Behind something else than Fly.io, visitors could make up the `Fly-Client-IP` header and get
around the limits for each address.
