# PDR-030: Each person has their own order of boards

- Status: Accepted
- Date: 2026-12-29
- Decided by: the owner asked to drag boards into another order, on the page with all boards and
  in the menu that switches boards. That everyone has their own was chosen while building.

## Why it came up

Boards were always in the order they were made, so the ones used most could be anywhere.

## Decision

- The order belongs to the person, not to the boards. It is the same in both places, on "For you",
  and on all their devices.
- Moving a board needs no more than seeing it, so it also works for one that is read-only.
- A board that is new, or was just shared, comes last until it is moved. One that comes back from
  the archive goes about where it was.
- Nobody else is told. It isn't in the recent changes.
- Agents and scripts get the boards in the order of whoever connected them. The API can change it,
  but there is no MCP tool or command for it, because it is about how somebody's own screen looks.

## Turned down

- One order for everybody on a board: two people would keep undoing each other's.
- Remembering it per device, like collapsed lists (PDR-009): the order says which boards matter
  to somebody, which doesn't depend on the screen.
