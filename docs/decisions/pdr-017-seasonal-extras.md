# PDR-017: Extras for the seasons are visible, optional, and ask for nothing

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner

## Why it came up

Snow began as a hidden surprise. Six taps on the bird started it, and shaking a phone threw
it off the lists. An iPhone only tells a page that it is shaken after asking for access to
motion.

## Decision

An icon in the bar turns the snow on and off, because six taps were too many. There is no
shaking: a question about motion access is odd in a kanban board. A finger or the mouse
wipes the snow away. One setting in Appearance turns off this extra and later ones.

They follow the seasons of the half of the world the device is in. The time zone tells
which, so there is no question about the location either.

Chosen while building: the setting is kept in the browser, like the theme.

## Turned down

- Shaking the phone: see above.
- Snow all year: it is for a season.

## What follows

- `south` in `web/src/seasons.ts` lists the southern time zones that never change their
  clocks. A country there that stops changing them has to be added.
- A later extra uses `season` and `seasonal`, and never needs a permission.
