# Product decisions

What the app does and why, as decided while building it. Looks and interaction are in
`DESIGN.md`.

★ marks what the owner asked for or confirmed. Only the first sentence after the
star is theirs. Don't change those without asking.

- ★ Simple first, with sensible defaults, and options for those who look for
  them. The reference is the original Trello, because other tools do too much.
- ★ A board opens in under 250 ms, and nothing polls.
- ★ A new card asks only for its title. The rest is added in the card.
- ★ A board has a short code that the owner chooses, such as `HOME`, and its cards are
  `HOME-1`, `HOME-2`, and so on, counted for each board. The code is suggested from the
  board's name, has 2 to 10 letters and digits, and starts with a letter. The number of
  a deleted card is not used again.
- ★ A card's address is its board's address with the number added: `/b/HOME` and
  `/b/HOME-42`. These are the only two. The code of a board has no hyphen, so an address
  can't mean both. Addresses don't work with IDs.
- When a code changes, the old one still leads to the board and its cards, and no other
  board can take it. Deleting the board for good frees its codes. Codes are unique for
  each owner.
- A code works wherever an ID does in the API, MCP, and the command line.
  Small letters work too. IDs keep working, and don't change when a code does.
- A new card shows at once, and its number a moment later.
- ★ Archiving asks first when it is done from inside a card. From the board, with
  the A key, it happens at once and shows a message with Undo.
- ★ Archiving a board asks first. So does archiving a list. Both also show a message
  with Undo afterwards. Deleting for good always asks.
- ★ A right click on a card opens a menu. It has Open, Rename, Move to, Move to top, Move
  to bottom, Copy link, and Archive, which asks first. M opens it from the keyboard. A
  card moved to another list goes to the bottom, as when it is dropped on a collapsed
  list. In a text field the browser's own menu opens. On a touch screen there is no such
  menu, because holding a card picks it up.
- ★ Each device remembers its own collapsed lists. The first time it shows a list, that
  starts as the board has it. `collapsed` in the API and MCP sets that start, and changes
  nothing on a device that has shown the list before.
- A tap just beside a collapsed list doesn't expand it, though phones pass such a tap on.
- A change by somebody else never interrupts what a person is doing. A list stays
  open while a card is being written in it, or its name is being changed, and
  collapses after that. If the list is archived meanwhile, the half-written card
  stays on the board and offers to restore the list.
- When a card or list is archived while it is being dragged, it is let go and a
  message says so. An open card whose list is archived says so too, keeps
  unsaved text, and offers to restore the list.
- ★ Files can be attached by dropping them on an open card.
- ★ Completed checklist items can be hidden. The count and the bar still include
  them, and the choice is remembered in that browser.
- Only the checkbox ticks a checklist item. A click on its text edits it.
- ★ On a local network, the first-time setup can skip creating an account. The
  install is then open to everyone on that network, settings included, and closed
  to everyone else. The skip is only offered when the app is sure that the visit
  is local. An email and password can be added later, or an OpenID Connect provider
  connected. Until then the local network can't be set to ask for sign-in, because
  nobody could get in.
- When Docker hides where a visit comes from, setup says how to go without an account,
  and when that is safe. It says so to anyone who gets there, and the visit never counts
  as local because of it.
- The app doesn't ask for the owner's name. Their own changes say "You", and
  agents see "Owner". ★ The question was theirs: "do we even need a name in a
  single user app?"
- ★ A name that is taken gives an error, and the app never changes a name on its
  own. This is for agents and scripts: making a key, renaming, and approving in
  the browser, where the name can be changed on the spot.
- ★ A card that an agent just changed is highlighted, without the agent's name.
  The name is in the card's history and on comments.
- ★ An agent can have an icon, and Boardie picks the logo of the ones it knows. It goes by
  what the app calls itself when it connects, or by the name of a key when that is
  exactly the name of an app. An agent from before gets its icon the next time it connects
  through MCP.
- An icon is picked once. After that, or when somebody chose one in Settings, it stays.
  The choices are a logo, a simple picture, or the first letter. Pictures can't be uploaded.
- A logo is only shown for an agent, to say which app it is. Grok shows its letter,
  because we couldn't read the rules for its logo.
- Comments show the icon the agent has now, and keep it after the agent is disconnected.
- What somebody reads in a long list stays where it is when others add, move or archive
  cards above it. Holding a card at the edge of a list scrolls it, faster after a second.
- ★ A message tells what changed on a board since it was last looked at. It starts to
  gather when the window isn't in front any more, or after five minutes of nothing, and
  appears with the first change. It keeps counting until someone is back, and stays until
  it is closed, also when the page is opened again.
- That message counts what the card history tells and changes to lists and the board. It
  leaves out what isn't worth telling, such as another place in the same list or
  collapsing one, and what was done in the same browser. The same thing done again to a
  card is one change.
- What was last seen is kept in each browser, so a phone and a computer each tell what
  the other did. Events are kept for 7 days, and older changes are left out. Agents have
  no tool for this, because they are not away.
- ★ Settings shows how to connect each agent, picked from a dropdown, with the
  install's own address filled in. The list is in `web/src/harnesses.ts`.
- ★ There is a command line tool for agents that work in a shell, and for scripts.
  It is a client of the public API with no rules of its own. It never guesses
  between things with the same name, and asks before deleting for good.
- ★ Every install serves `/agents.md`, which tells an agent how to connect. It works
  without signing in, so it says nothing about the boards or the account.
- ★ The small skill for the command line is a file in the public repository, not
  served by the app. `/agents.md` and Settings link to it as it was in the running
  version, so it never names commands that version doesn't have. A test checks every
  command in it and in the guides.
- An agent keeps working through an update of the server. It reads the descriptions of the
  tools only when it connects, so they don't promise which fields an answer has, and a tool
  isn't renamed or removed.
- An agent approved for MCP can't use the API with the same approval. The command
  line asks for all of the app.
- ★ Settings shows the real version, with the commit it was built from, and has a
  "Check for updates" button. Code that is newer than the last release
  shows as "0.1.1 + 3 changes", with one for each merged pull request. The app shows
  what is new and how to update, and never updates itself.
- ★ It can also look for updates once a day, with a switch that is off by default. A
  new version then shows as a message. That message comes once for each version: closing
  it, following it, or clicking the button in Settings counts as seen, in every browser.
- The server asks GitHub, not the browser, and the request doesn't say which version
  is running. When GitHub can't be reached, the button says so, and the daily check
  stays quiet and tries again an hour later.
- Anyone who can use the boards can look for updates, also without signing in at home,
  because it doesn't change who has access. Agents and scripts can't.
- ★ Everything can be kept in PostgreSQL or in SQLite. SQLite is for whoever wants one
  container, less memory, and no database password. PostgreSQL stays the default.
- Every feature works the same with both, and both pass the same tests. A command moves
  everything from one to the other, in either direction.
- With SQLite only one server can run, on a local disk. A saved change survives a power
  cut with both.
