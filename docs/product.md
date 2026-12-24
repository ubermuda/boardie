# Product decisions

What the app does, and why, as decided while building it. The product spec linked
in `CLAUDE.md` describes the rest. Looks and interaction are in `DESIGN.md`.

★ marks what the owner asked for or confirmed. Only the first sentence after the
star is theirs. Don't change those without asking.

- ★ Simple first, with sensible defaults, and options for those who look for
  them. The reference is the original Trello, because other tools do too much.
- ★ A board opens in under 250 ms, and nothing polls.
- ★ A new card asks only for its title. The rest is added in the card.
- ★ Archiving asks first when it is done from inside a card. From the board, with
  the A key, it happens at once and shows a message with Undo.
- Archiving a list or a board also happens at once, with Undo. Deleting for good
  always asks.
- ★ Files can be attached by dropping them on an open card.
- ★ Completed checklist items can be hidden. The count and the bar still include
  them, and the choice is remembered in that browser.
- Only the checkbox ticks a checklist item. A click on its text edits it.
- ★ A name that is taken gives an error, and the app never changes a name on its
  own. This is for agents and scripts: making a key, renaming, and approving in
  the browser, where the name can be changed on the spot.
- ★ A card that an agent just changed is highlighted, without the agent's name.
  The name is in the card's history and on comments.
