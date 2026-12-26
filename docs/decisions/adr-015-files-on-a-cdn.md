# ADR-015: The files of the web app can come from a CDN, off by default

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner wants Boardie to stay self-hosted, and also to be tuned for a large
  public install. How it works was chosen while building.

## Why it came up

Scripts, styles, and fonts are over 95% of a first visit. On a small public server they
use up traffic, and they come from far away for most visitors. In a test with simulated
distances, a CDN took a first visit from 336 to 264 ms in Europe, and from 558 to 407 ms in
Asia, with the server in North America.

## Decision

`BOARDIE_ASSETS_URL` is an address with a copy of the files, which `boardie assets` writes.
Without it, nothing changes. With it, pages load them from there, and:

- The server compares the files there with its own first, and its main script every minute.
  While something is missing or different, it serves its own. An update needs no exact order.
- The page has a checksum for each script and style, and its policy allows only that address.
- When a browser can't get a file from there, it opens the page again with the server's own.

## Turned down

- Putting the CDN in front of the whole app: no setting needed, but the CDN then reads
  everything, and every live connection goes through it.
- Trusting the address without a check: a forgotten upload would leave an empty page.

## What follows

- Near the server a first visit gets slightly slower, because of the second connection.
- Browsers without checksums in import maps load the later scripts from there unchecked.
  The first script and the styles are checked everywhere.
- The browser doesn't check the font.
