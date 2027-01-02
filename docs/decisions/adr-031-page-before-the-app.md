# ADR-031: The page shows the background and the bar before the app is there

- Status: Accepted
- Date: 2027-01-02
- Decided by: the owner, for a page that isn't empty while the app loads. How it is built was
  chosen while building.

## Why it came up

After an update, the first visit downloads the app again, and the page stayed empty until that was
done. On a simulated phone with a slow connection that was almost 0.7 seconds.

## Decision

`web/index.html` has the bar and a pale bird in `#app`, and the few styles they need,
`web/src/shell.css`, are in the page itself. The server adds the color of the board, and leaves the bar
out for who isn't signed in. Preact takes over those same elements, so nothing moves. In the same
test, something shows after about 0.45 seconds.

The rules in `shell.css` are only there, not in `style.css` too. So what shows first can't look
different from the app, and the first download is 0.4 KB smaller. The page itself is about 3 KB
larger, before compression.

## Turned down

- A service worker that keeps the files: see [ADR-011](adr-011-app-without-service-worker.md).
- Cards drawn by the server: they would show sooner too, but everything about a card would have to be
  written twice.

## What follows

- `style.css` has to load from the body. From the head, browsers show nothing before it is there.
- Safari waits for the styles and the font anyway, unless the page has an image of more than 32 by 32
  pixels. That is what the empty one in `index.html` is for.
- `shell.css` comes before `style.css`, and its rules keep to what the page needs before the app.
- The page's policy allows these styles by their checksum, like the script in the head.
