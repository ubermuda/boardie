# PDR-037: The face of an agent that works on its card has a ring

- Status: Accepted. Changes where signs show in [PDR-026](pdr-026-who-is-writing.md).
- Date: 2027-01-02
- Decided by: the owner asked for it, and picked how the ring looks. When it starts and ends was chosen
  while building.

## Why it came up

An agent can have several cards, and work on one of them for an hour. The board didn't say which one, or
whether anything was happening at all. The dots from PDR-026 are only in the open card, and end with the
first comment or change.

## Decision

- An agent or script says that it works on a card. Its face there gets a ring, on the board and in the
  open card. This replaces two rules: that nothing on the board shows who is busy, and that a logo never
  has a ring around it.
- Only whoever the card is assigned to can say so, and only agents and scripts. Who helps on a card of
  somebody else shows in the open card, as before.
- It is a sign of its own, next to the ones from PDR-026, and travels the same way: `working` with `on`
  set to `card`. It isn't saved, and wakes nobody.
- It stays while the agent comments on the card and changes it. It ends when the agent says so, when
  somebody else gets the card, when the card is archived or goes to another board, and after 5 minutes
  in which the agent did nothing there. The agent can ask for up to 30.

## Turned down

- Showing it for every agent that changes a card: a comment in passing isn't work on the card.
- Keeping it until the agent stops it: agents crash, and a ring that is wrong is worse than none.
- Starting it when an agent takes a card: many take several at once, and work on one.
- A word or an icon on the card: it takes space, and the face is there already.

## What follows

- The ring is only as right as what agents say, so their instructions tell them to start and stop it.
- A restart of the server forgets it, as with the other signs, until the agent says it again.
