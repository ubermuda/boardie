# ADR-027: The first download has only what the first screen needs

- Status: Accepted
- Date: 2026-12-28
- Decided by: the owner, for a first download that stays as small as possible and a second
  one that may grow a little. What goes where was chosen while building.

## Why it came up

There was one limit for everything the web app downloads. It treated a feature that loads
quietly in the background like one that everybody waits for.

## Decision

Each has a limit of its own in `web/size.mjs`: 70 KB for the first screen, with the styles
and the font, and 75 KB for what loads after it, which was 60 KB until due dates, search, labels, and filters came. `web/src/rest.ts` has what isn't needed
to show a board: open cards, the content of menus, animations, tooltips, and more. It loads
as soon as the browser is idle, or right away when somebody opens something from it.

On a simulated phone with a slow connection, moving the menus, animations, and tooltips
there showed a board after 960 instead of 1,080 ms.

## Turned down

- A file for each part, loaded when it is opened: the first click on it would wait, and
  fail without a connection. A page that stays open during an update would no longer find
  its files.
- All styles that the first screen doesn't need in a second file: the first download would be about
  3 KB smaller, but everything together over 1 KB larger, and the order of the rules would no
  longer be the one in `style.css`.
- Later, some did move, to `web/src/rest.css`: what only the second file uses and little else
  depends on, such as the calendar and the list of what changed.

## What follows

- In the moment before the second file is there, a menu opens a little later, and things
  appear without an animation.
- Code in the first file can't import from the second one, except through `later` or
  `import()`. Otherwise it all ends up in the first file, and the size check fails.
