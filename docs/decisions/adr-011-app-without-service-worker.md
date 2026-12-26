# ADR-011: Installable as an app, without a service worker

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner, for an installable app without offline use and push
  notifications. How it is built was chosen while building.

## Why it came up

Boardie is opened many times a day. With an icon of its own, and without the browser's
bars, it is closer at hand and has more room on a phone.

## Decision

A manifest, icons, and a color for what is around the window are all there is. There is no
service worker: browsers no longer need one to install an app from their menu.

## Turned down

- Offline use: changes made without a connection have to be saved and merged later, see
  [ADR-004](adr-004-push-and-optimistic.md). It can come later.
- Push notifications: there are no notifications yet, see
  [PDR-002](pdr-002-simple-first.md). They would need a service worker.
- A service worker that only keeps the app's files: the browser already keeps those, and an
  old copy could stay in use after an update.

## What follows

- Chrome lets the page open its install question without a service worker, although its
  documentation says otherwise. That was checked in Chrome 159. If a later version stops
  doing so, the suggestion in the app disappears there, and the browser's menu still works.
- Most browsers only install an app from an HTTPS address or `localhost`. On a plain
  `http://` address, an iPhone can still add it to the home screen.
