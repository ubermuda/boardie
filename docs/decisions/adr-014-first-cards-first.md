# ADR-014: A large board shows the cards on the screen first, then adds the rest

- Status: Accepted
- Date: 2026-12-26
- Decided by: chosen while building

## Why it came up

Most of the time that a large board takes to open goes to creating its cards and laying
them out. With 1,000 cards that was about 160 ms on a computer, and half a second in a
simulated phone.

## Decision

The page first gets the cards of each list that fit on the screen. The others follow right
after, up to 100 per list at a time, with a drawn frame in between. In the same tests,
1,000 cards then showed in about 90 and 210 ms, and all of them were there after about 190
and 480 ms. A small board gets all its cards at once.

## Turned down

- Only ever creating the cards near the screen: opens about as fast, and makes dragging
  and live changes on a very large board faster. But the browser's own search and screen
  readers miss all other cards, and the focus is lost when its card scrolls away. It is
  worth another look if boards of several thousand cards become common.
- The board in Solid instead of Preact: no faster in the same tests, and a larger download.

## What follows

- For a moment after a board opens, not every card is on the page. Code that looks for
  one there has to manage without it. Adding a card brings in all of them at once,
  because its form is below the last one.
- Later on, every card is on the page. Search on the page, the keyboard, and dragging rely
  on that.
