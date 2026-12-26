# ADR-010: A batch saves everything or nothing, and still is one event for each change

- Status: Accepted
- Date: 2026-12-25
- Decided by: chosen while building. The owner asked for changing several cards at once.

## Why it came up

Agents move, edit, and comment on several cards in a row, and every call costs them time and
tokens. With several changes in one call, one of them can fail, for example because a card
was archived in the meantime.

## Decision

A batch is one transaction. When one change fails, nothing is saved, and the message says
which card it was. The caller can correct that and send the same batch again, without
finding out first what was already done.

Inside, each part is the same change as on its own, with its own history and its own event.
A card that is edited, moved, and commented on in one call has three events.

## Turned down

- Saving what works and listing what failed: the caller has to read that list, and an agent
  that just tries again adds the same comment twice.
- One event for the whole batch: open boards, `boardie watch`, and the message about what
  changed while someone was away would all need a second way to read events.

## What follows

Other changes wait until a batch is done, so it can have 100 cards at most. Within a batch,
the lock is taken and each board and list is read only once, which is safe because a batch
changes nothing but cards. Changes to lists or boards in a batch would have to end that.

A new checklist with its items, at most 100, is saved the same way.
