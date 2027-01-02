# DESIGN.md

How Boardie looks and responds, so that a new screen feels like the ones already
there. When a rule here and the app disagree, ask which one is right, then fix
the other.

★ marks what the owner asked for or confirmed. Only the first sentence after the star
is theirs. What follows it is how it was built. Don't change a starred rule without
asking. Everything else is a choice made while building. It can change for a good
reason, and this file changes with it.

Only design goes here: looks, layout, wording, and how things respond to being used. A
rule belongs here if it would also help on a screen that doesn't exist yet. What a
feature does isn't design. If the reason for it isn't obvious, it gets a record in
`docs/decisions`.

## Principles

- ★ Instant: a change shows at once. Saving happens behind the scenes.
- Never lose what someone typed. If saving fails, the text comes back. A form with
  text in it doesn't close by itself.
- The browser also keeps what is typed in a form for a new card, list, item, or board. The form
  can close, by a click on another one or by leaving the page. Its button says "Continue your
  card" then. Escape keeps the text too, and Cancel throws it away.
- A name or title that couldn't be saved stays in its field, with a red outline. It is saved
  with Enter or after another change, not by only clicking away, and Escape puts the old one back.
- "This doesn't exist" is only said when the server says so. When the server can't be reached,
  the page keeps waiting and loads by itself.
- ★ A description or comment that isn't saved is there again when the card opens again, also
  after a reload. The browser keeps it until it is saved or Cancel throws it away. It doesn't
  take the focus then, and a line above the buttons says that a description isn't saved yet.
  Signing out throws it away, after a question.
- What somebody else changes never interrupts what a person is doing. A list stays open
  while a card is being written in it, and an open card keeps its unsaved text when its
  list is archived.
- Stay quiet until needed. Forms, options, and history wait behind a click.
- Everything works with a mouse, a finger, and a keyboard, in light and dark.
- What is saved, and what others do on the board, is also said to screen readers, in the
  words of the history: "You moved this card to Doing, 2 of 5: Buy paint." More than three
  at once are only counted. What a message in the corner says isn't said twice.
- With the high contrast colors of the system, whatever is only a background or a shadow
  elsewhere gets a line, and what is chosen gets the system's highlight.

## The Soft look

- ★ A pale background tinted by the board's color, with rounded lists and cards.
- ★ On the page with all boards, each is a pale tile in its color, with dark text. The owner
  chose pale tiles on 2026-12-26, and wanted no gray or brown among them. In dark they are deep, with
  light text. There are eight colors, given in turn, and picked so that color-blind people can
  tell them apart too.
- ★ The boards can be dragged into another order, there and in the menu on the bird. What is in
  the hand is a picture of the tile or of the line in the menu, a little turned.
- A board with views is one tile like the others. Its views are small buttons under the number of
  cards, with a bookmark, and a click anywhere else opens the whole board.
- The button that archives a board is at the top right of its tile, only for its admins. It shows
  when the pointer is over the tile or the keyboard is on the button, and always on a touch
  screen. Its space is always there, so nothing moves.
- What is small or only a tint, such as the dot in a menu and the background of a board, uses
  the stronger `--g`, because a pale dot can't be seen.
- ★ Corners are only slightly round. The owner tried rounder ones first, and
  chose these on 2026-12-24.
- ★ Figtree for all text. It comes with the app: nothing loads from elsewhere.
- ★ A list's name sits in a small label in the list's color, never in a colored band
  across the full width of the list.
- ★ Every color carries a meaning. It stands for a board, a list, a person, an agent, the main
  action, a change, a success, or a problem.
- ★ The accent color is dim, with low contrast to what is around it. The owner chose
  it on 2026-12-24, after stronger blues were too much. Text on it keeps a contrast of
  at least 4.5 to 1, also when hovering, so buttons get darker when hovered.
- ★ The focus outline is quiet: 2 px in a light tone of the accent. It sits on
  the edge of a field and just outside anything else, and has a contrast of at
  least 3 to 1.
- ★ A card on the board shows no number. With the face of who it is assigned to, that was
  too much. Its line with the icons is 8 px under the title, and is only there when there is
  something to show.
- ★ Each board says which icons its cards show, and in which order: description, checklist,
  comments, attachments, and due date. The first and the fourth are off until somebody turns them
  on. The face stays at the right end, whatever shows.
- ★ Those icons are 16 px with lines of 1.7 px, and dimmed, so that titles stand out. So are
  their numbers, but never below a contrast of 4.5 to 1. What is late or due today isn't dimmed.
- ★ An icon is level with the word after it. Words sit a little above the middle of their line,
  so icons go up 0.5 px, and the calendar with its rings 1 px.
- The open card has its whole code, such as `HOME-42`, small and gray above the title.
- ★ Next to that code is a button that copies the card's link. It shows when the pointer is
  on the code or the keyboard is on the button, and always on a touch screen. Its space is
  always there, so nothing moves.
- Shadows are soft and tinted by the board. Only what floats has a strong one:
  a dialog, a menu, a message, a card being dragged.
- Colors are variables at the top of `web/src/style.css`, and those of boards in `web/src/shell.css`, each with a light and
  a dark value. Use those before adding one.

| Variable | For |
|---|---|
| `--ink`, `--soft` | Text, and quieter text or icons |
| `--card`, `--panel`, `--dlg` | Cards and fields, gray areas, dialogs |
| `--act`, `--on` | The main action, and text on it |
| `--focus` | The focus outline |
| `--quiet` | Other buttons |
| `--tint` | Selected, or made by an agent |
| `--lit`, `--edge` | The highlight on what an agent just changed |
| `--bad`, `--good` | Destructive actions and problems, and something saved |
| `--line` | Borders |
| `--g`, `--t`, `--lc` | The board's color, its pale version for a tile, the list's color |

A link in formatted text is a little stronger than the accent, so that it has a contrast of 4.5
to 1 in a dialog and in a comment, in light and dark.

Corners are variables at the top of `web/src/style.css`. Always use those:

| Variable | For | Size |
|---|---|---|
| `--r-dialog` | Dialogs | 14 px |
| `--r-list` | Lists, menus, large panels, messages | 12 px |
| `--r-card` | Cards, fields, boxes in a dialog | 8 px |
| `--r-button` | Buttons, tabs, list names | 8 px |
| `--r-small` | Menu items, color swatches, items | 6 px |
| `--r-tiny` | Tags, keys, progress bars | 4 px |
| `--r-bubble` | Comments, except their top left corner | 20 px |

What sits inside something never has larger corners than what is around it, except the
bubble of a comment. ★ Faces, radio buttons, and the loading ring are always circles. A
sharp corner on the faces in comments was tried and dropped.

## The bar

- ★ A normal full-width bar at the top, with the bird on the left.
- ★ Below 680 px it is at the bottom, on every page and also in a browser, where a thumb reaches
  it. The owner chose that on 2026-12-28 over only doing it from the Home Screen, so that it is
  always in the same place. Its menus open upwards, and messages are above it.
- ★ There the arrow next to the bird points up, and the board name or the way back is in the
  middle of the screen. It moves to the left when what is on the right needs the room.
- At the bottom it disappears while the keyboard of a phone is open, to leave its place to what
  is written. It stays when that is in its own menu.
- In an open card, the arrows to the next and previous one take its place, in the same height.
  They disappear with the keyboard too.
- ★ The bird opens a menu to switch boards, which can also start a new one. It ends with
  "For you" and "All boards", so the bar of a phone doesn't need them, and "Archives". The bird
  is still a link to all boards, for a new tab.
- ★ There, every board is a row with its dot, and opens all its cards. Its views are under it, 22 px
  further to the right and a little lighter, each with a bookmark in the color of the board. The
  owner found a heading with "All cards" under it confusing: it looked as if the board was gone.
- ★ A small arrow next to the bird says that it opens a menu. The owner chose it on 2026-12-28,
  after somebody new found this corner confusing.
- ★ All the links are on the right: Boards and Shortcuts. The archives are only in the menu
  on the bird, also on a phone.
- ★ An extra for the season is an icon before the links, which turns it on and off. While it
  is on, the icon has the same background as the page that is open. ★ On a phone it is in the
  menu on the person's face instead, with a switch, because next to the face it made the name in
  the middle look out of place. That menu stays open after a tap, so that the switch is seen.
- ★ The board name is close to the bird: 16 px. On a phone it is in the middle.
- ★ On the page with all boards, "Boardie" is there instead. It looks the same as a board name, and
  on a phone it is in the middle too. A click on it opens the menu of the bird.
- ★ In the settings and the archives, "Back to Summer trip" is there, with an arrow. It leads to
  the last board that was open in this tab, or says "Back to your boards" without one. It is
  smaller than a board name, because it is a link and not a title.
- ★ The board name has a cog, because it opens the settings of that board. Switching boards
  is what the bird does.
- ★ The cog is hidden until the pointer is on the name. It also shows with the keyboard on it
  and while its menu is open, and always on a touch screen that isn't a phone. It keeps its place
  while hidden, so nothing moves when it appears.
- ★ On a phone the name has no cog. A tap on it still opens the settings of the board.
- Board name and its menu on the left, everything else on the right.
- *Filter* comes right after the board name. A phone has none, and filters in [Search](#search). It has the background of the page that is open while a filter is on. See [Filters](#filters).
- The faces of the others on a board are next to its name, and open the window to share it. A
  board that can only be read has an eye and "Read-only" beside them. On a phone that is only
  the eye. There is no cog then, because there is nothing to set.
- The person's own face is at the right end. Its menu says who is here, and leads to
  somebody else. ★ *Settings* is only there, not in the bar. While the settings are open, the
  face has the background of the page that is open.
- In a window of its own, the title bar or status bar above it has the same color, in the
  theme picked in the app. On a phone that has the color of the board instead, and is dimmed
  only while a window is open.

## Buttons

- One filled button per form or dialog, for the main action. The rest are gray.
- ★ Buttons next to each other, or doing the same kind of job, have the same
  height.
- ★ Buttons in a card's main area are smaller than the ones in its sidebar.

| Where | Height |
|---|---|
| Pages and dialogs | 44 px |
| Small, in rows and in forms on the board | 36 px |
| A card's sidebar | 40 px |
| A card's main area | 32 px |

- ★ A button that switches a view, like History, is highlighted while it is on.
  A second click switches back.
- Labels say what happens, such as "Archive card" or "Add an item", and never "OK" or
  "Submit".

## Clickable things

- ★ Everything that can be clicked has the hand cursor and a pressed state. This goes
  for buttons, links, cards, tabs, dropdowns, checkboxes, and text that is clicked to
  edit it. The one exception is the empty part of a list's header, which is only for
  dragging and has the grab cursor.
- Pressing darkens a little and shrinks by 1 to 3%. A card only changes color,
  because dragging measures its size. A link inside something clickable doesn't
  press what is around it.
- In a menu every item has an icon, and what can't be done now is dimmed instead of left
  out, so that the others keep their place. The arrow keys go through it, and closing it
  gives the focus back. Typing goes to the item that starts with it. A board or a list has a dot in its color instead of an icon, and
  the one that is open has the background of something selected.
- ★ In the menu of a list, *Move left* and *Move right* are side by side, and so are *Collapse*
  and *Archive list*. Lines separate its color, its limits, and those actions.
- When a list hides its older cards, a quiet line above the cards says how many, with a clock.
  It is a button that shows them in their places, and then hides them again. It shows 100 at a
  time, and then *Show more* is next to it.
- ★ Older cards that are shown look quieter than recent ones: an outline and the background of the
  list, no shadow, and softer text. They keep their places among the others, so there is no line
  where they start.
- ★ The number next to the name of a list is "20 of 134" while older cards are hidden, and "3/5"
  with a card limit, which goes first when a list has both. While a filter is on, it is "1 of 4". From 1,000 up it is short, such as
  "20 of 1.2k". The tooltip and screen readers have all of it in words.
- When a menu doesn't fit, the boards in it scroll, and what is under the line stays.
- After a click nothing stays focused where it can't be seen, or a stray Space would press
  it again. After a key, the focus stays with what was used.
- The rules are under "Pressed" in `web/src/style.css`. Add new kinds there.

## Tooltips

- ★ Tooltips are our own, never the browser's `title`. They show at once, by default above
  the element and centered. There is no delay and no fade, also not between two of them.
- Put the text in `data-tip`, and `web/src/tip.ts` does the rest. At the edge of the window
  it moves sideways, and without room above it goes under the element.
- In a column of icons, such as a collapsed sidebar, they are on the left, or they would
  cover the next icon. Put `data-tips="left"` on the column.
- They have the surface of a menu with a smaller shadow, and take no clicks.
- One that only repeats what can be read there doesn't show, so a name that may be cut off
  can always have one.
- They also show for the focus of a keyboard. A click, scrolling, or Escape hides them.
- None shows because something moved under the pointer, see [Motion](#motion).
- A touch screen has none, so a tooltip is never the only place for something. A button
  with only an icon still needs its label for screen readers.

## Loading and success

- ★ Every action that uses the API has a loading state and a success state. They
  are small cues on the thing that was used.
- On a card in a list they are in its top right corner, over nothing else. A quick save only
  shows the tick.
- ★ Nobody waits for them: the change itself shows right away.
- ★ What the page still gets from the API by itself, such as a number in the bar, has a light
  loading sign too. It is the small ring, where the answer will be, so that nothing looks
  missing or changes without a reason.
- ★ A page is never empty while the app loads. Its background, in the color of the board, and the bar
  with the bird are there at once, each in its place. The bird is pale until the app is there, and then
  the page fades in, both in 200 ms. Who isn't signed in only sees the background, because there is
  no bar before signing in.
- The loading state is a small ring. It only appears after a quarter of a
  second, so a fast answer doesn't flicker.
- The success state is a green tick that fades after a second. When the result
  can be seen, as with signing in or loading more, that is the success state.
- ★ Collapsing or expanding a list has no tick. It is only kept in the browser.
- Something that was archived or removed can't show a cue any more, so the
  message at the bottom does.
- A failure puts things back as they were and shows a message.
- ★ Closing or reloading the page while something is still being saved makes the browser ask
  first. The question is the browser's own, and an iPhone doesn't show it.
- Neither state moves anything around it.

| When | Use |
|---|---|
| The change shows at once | `change`, and `<State id>` where it shows |
| A button has to wait for the answer | `<Act>`, or `saving()` on a form's button |
| A question has to wait for the answer | `wait: true` on the question |
| There is nothing to show yet | `<Wait />` |

## The bird

- ★ Boardie's icon is a soft blue bird, with a wing in another blue. It is in the browser tab, the
  bar at the top, the phone's home screen, and on the pages before the boards.
- These colors are only for the bird. The rest of the app keeps its own.

  | | Body | Wing | Behind it |
  |---|---|---|---|
  | Light | `#5370ac` | `#a9bce0` | `#ebf0f9` |
  | Dark | `#93a9d6` | `#536894` | `#161d2c` |

- ★ A narrow gap of one width goes around the wing, and the background shows through it.
- In the app it is `<Logo>`: 26 px in the bar, and 52 px above the title on the pages
  before the boards. It follows the theme picked in the app. The one in the tab follows
  the device, and has a bigger eye and gap so that it reads at 16 px.
- Browsers that can't draw that one, such as those on an iPhone, get a picture of the light
  bird. It has no background either, because a square stands out in a dark address bar.
- Where the background isn't ours, such as a home screen, it sits on the
  last color. The home screen always has the light one.
- Android cuts the icon to its own shape, so that one has a smaller bird that stays inside
  every shape. It is also the picture for sharing a page, because an iPhone shows an icon
  small in the middle of a white tile, and only a picture fills it.
- ★ It winks now and then on setup and sign-in, and flaps its wing once when "You're
  connected" opens. Apart from the page without boards, it is still everywhere else in the app, also in the bar and the browser
  tab, where it is too small for it.
- ★ In the README and on the page without boards it tweets: it lifts its head, opens its beak five times in quick
  succession, and big notes fly out past the square. Then it lowers its head, flutters its
  wing in eight very quick beats, and rests for four seconds. The open beak shows the
  background, not a mouth.
- The first wink comes 3 seconds after the page opens, and then there is one every 11
  seconds. The flapping takes 1.2 seconds. With less motion it doesn't move at all.
- Next to another picture, as when approving an agent, it doesn't wink.

## Icons

- ★ Section titles have an icon, and so do the lines of a history.
- ★ "Add a list" and "New board" have an icon. It is a plus, as on every button
  that starts something new. Attaching a file has the paperclip instead, and
  adding a checklist has the checklist, because in a strip of icons a plus says too little. The
  button that then saves a form has no icon.
- ★ Every icon is from [Lucide](https://lucide.dev/icons). Only the bird is ours. Import
  the shape from `lucide` and wrap it in `icon()` from `web/src/ui.tsx`, which keeps the
  lines equally thick at every size. They are 16 px next to text, and 18 to 20 px alone.
  The one in `style.css`, the tick, is a copy.
- One meaning per icon: the speech bubble is always comments. A discussion elsewhere has two
  bubbles.
- In titles and history they are gray, so that the text comes first.
- A button with only an icon needs a label for screen readers.

## Forms

- ★ A form to add something hides behind a button: "Add a card", "Add an item".
- ★ A "New" or "Add" button that stays while its form is open shows an X and "Close" then,
  and a click closes the form. Use `Opener`: it keeps its width, so it stays under the
  pointer. The form has no Cancel button next to it, and a title when its first field doesn't
  say what it is for. "Add a card" is replaced by its form, so nothing changes there.
- ★ The plus turns into the X on its way to its new place, by 135 degrees in 220 ms. A whole
  turn was too much. One label fades out before the other fades in.
- A box that asks "Are you sure?" says what will happen, to each person if it differs. It has
  no other tasks in it. What someone may have to do later is on the page, where they look
  for it.
- ★ The form to add a card closes when it is left empty. So do other small
  forms, and any form with text in it stays. Use `useLeave`: it waits for the mouse
  button to come up, so that nothing moves under a click.
- After adding, the form stays open and focused for the next one.
- ★ The comment box is different: it closes once the comment is sent. If sending fails, it
  opens again with the text. Escape closes it too, and what was written stays in it.
  Cancel throws the text away.
- ★ The comment box starts one line high and grows to about three when used. The
  same goes for other boxes for longer text that are always there.
- ★ A comment's box grows with its text up to a limit, both for a new comment and to edit
  one. The limit is half the window, like the description's, and longer text scrolls in it.
- Enter saves a single line. Cmd or Ctrl with Enter saves longer text. Escape
  leaves a small form and doesn't close the card.

## Editing in place

- ★ Click the description to edit it, with a hover state and no Edit button. Do
  the same for other text where a click has no other job.
- ★ Checklist items are edited in place too.
- The cursor goes where the click was, and the text doesn't move when the box
  appears.
- In formatted text, links still open and dragging still selects.
- Clicking away saves a single line. Longer text is only saved with its button,
  and stays open once something changed.
- When the click is the only visible way in, the keyboard gets a button that
  appears when Tab reaches it.

## Destructive actions

- ★ Destructive actions ask first, in the app's own dialog and never the
  browser's. Use `question` in `web/src/ui.tsx`.
- The A key on the board is the one exception: it archives a card at once, and a message
  offers Undo. Archiving a card from inside it, a list, or a board asks first.
- The dialog names the thing, and says what goes with it and whether it can be undone.
  The focus starts on Cancel.
- The button repeats the verb. It is red when there is no way back, and blue
  when there is.

## Dialogs and sections

- ★ The buttons at the end of a dialog or a gray box are at its right edge, Cancel first
  and the main one outermost. ★ Under something edited or added in place, Save, Add, or
  Post and then Cancel stay on the left, also in an open card.
- ★ A dialog or a gray box leaves 24 px above its last row of buttons.
- ★ What is in a section is indented by its icon, so it lines up with the title.
  Only the icon is in the left margin. ★ On a phone nothing is indented: all of it starts
  at the left edge.
- ★ A second view, like a card's history, replaces the content of the dialog.
  Don't stack windows, except to ask a question or to look at an attachment. Unsaved text
  is kept behind it.
- A picture opens over its card, with "Back to the card" on the left, its name in the
  middle, and Download on the right. On a phone the name is under the buttons. Back,
  Escape, and a tap outside lead to the card too. Any other file is downloaded.
- An iPhone's Home Screen version has no back button, and a download there takes over the
  whole window. So every file opens over its card, also one without a preview, and "Save or
  share" opens the phone's own sheet instead of a download.
- A window over the page stays clear of the phone's clock and battery.
- An open card is never taller than the window. The title and the sidebar stay, and the
  rest scrolls, with the same fade at its edges as a list. Only a phone held sideways
  scrolls everything.
- The title of an open card is as tall as its text, without a scrollbar. Only one taller than
  a quarter of the window scrolls, so that the description keeps its room.
- ★ The sidebar of a card collapses to a strip of icons, for more room for the text. The
  owner chose it on 2026-12-25 over a row of buttons under the title. It slides, the icons
  stay in their place, and the window keeps its size. The browser remembers it for all
  cards. Collapsed, the names are in tooltips and the list is only its dot.
- ★ While Option (Alt) is held, each button in the sidebar shows the number that presses it
  together with that key. The number is at the right, where the list has its arrow, and in
  the corner of an icon. It shows and goes at once, like a tooltip. A button keeps its number
  when others are missing, so that it can be learned.
- On a phone there is no sidebar. The list is under the title, and the icons are in a row
  under the list.
- ★ The buttons in the sidebar are in the same order as the sections of the card. A new
  section gets its button there, and the numbers behind it move along.
- ★ A click in the sidebar scrolls to its section, unless all of that is in view. The title of
  the section goes to the top. With less motion it jumps.
- Where a file can be dropped, the whole window takes it, so a near miss doesn't
  make the browser open the file.
- ★ Arrows up and down next to the × lead to the previous and the next card, of the page "For
  you" or of its list, with "3 of 6 for you" or "3 of 6 in Doing" before them. ★ On a phone
  they are in a bar at the bottom, where a thumb reaches them. The owner chose that on
  2026-12-31 over keeping them at the top of a phone, and over a row with the names of both cards.
- ★ J is the next card, and K the previous one, as in vim.
- The tooltip of an arrow has the name of its card. At either end that arrow is dimmed, and it
  doesn't start over. With only one card there are no arrows.
- The order stays as it was when the first card was opened, also when one is commented on or
  moved. Archived cards, and older ones hidden in the list, are left out.
- ★ The whole window of the next card slides in from below, while the one before leaves at the
  top. The previous one comes from above. The owner chose that on 2026-12-31 over only sliding
  what is in the window.
- That takes 280 ms. The page behind stays dimmed, and the bar at the bottom of a phone stays in
  its place. Meanwhile the arrows and the × can be pressed where they will be.
- Closing the card leads back to where the first one was opened, scrolled to the last one if
  that is out of view.

## Links on a card

- ★ They have a section of their own, under the description, also when that is long. Without
  links there is no section.
- A link is one line: an icon for what it leads to, its name, and in gray where that is, such
  as "Claude" or "boardie #131". Both come from the address.
- The newest is first. Five or more show the first three, and "Show 2 more".
- ★ Removing one asks first, as for a file.
- ★ When a link is pasted, its name is the title of the page. What somebody typed as a name
  is never replaced. While the server asks, a line under the name says so, and it keeps its
  room so that the buttons don't move.
- The form has Cancel, because the button that opens it is in the sidebar and stays as it is.

## Long text

- Descriptions, comments, and release notes are for reading: 16 px, with lines of at most about
  85 characters and a line height of 1.6. There is more space above a heading than below it,
  and a little between the items of a list. ★ Comments look like descriptions, because they
  can be long and complex too.
- The box to edit it grows with the text up to half the window. Save and Cancel are right
  under it, above the preview.

## Comments

- ★ Comments need real design, not a plain list. Each has a round face, the name
  and time, and the text in a bubble. ★ The bubble is under the face, not next to it, so
  that a comment has no indent of its own. ★ Its top left corner, by the face, is sharp, and
  the others are much rounder, so that it looks like a bubble.
- ★ Edit and Delete are at the right of the line with the name, and only show while the
  pointer is over the comment. They keep their room, so nothing moves. They also show when
  the keyboard is in the comment.
- ★ On a touch screen they are in a menu instead, behind three dots in the same place.
- ★ The oldest comment is first. The box to write one is under the newest, and stays in
  view while it is used. When it is out of sight, a button next to the title goes to it.
- ★ The box to write one has no face next to it, because that looked out of place. It is as
  wide as the section and starts where the bubbles do.
- An agent's face is the logo of its app, a picture, or its initial. What people look like is
  under "People".
- ★ A logo has no ring around it, except while that agent works on its card. It is as its company draws it, in its own colors or in
  black or white, on a plain gray circle. Boardie only gives it to that app. A picture is drawn in the agent's color. Both are files,
  listed in `web/src/faces.ts`, so only the ones on screen are downloaded.
- In Settings, a click on an agent's face opens the choices.
- ★ Each agent has its own color, the same every time. There are eight soft ones, all
  equally light, so none stands out. The face is in line with the name.
- A time doesn't break over two lines.
- ★ A robot icon marks what an agent or script did, in comments and in the history. Its
  tooltip and its name for screen readers are "Automated".

### Who is working

- ★ While an agent works on the card that it has, its face has a ring that breathes, on the board and
  next to "Assigned to" in the open card. Nothing else on the board says who is busy.
- The ring is 2 px, in the agent's color, and 4 px outside the face. It takes no space, so nothing on
  the card moves. It fades in and out in 0.4 seconds, and gets lighter and darker in 2.8 seconds.
  With less motion it stands still.
- At full strength it is at least 3 to 1 against the card, in light and dark.
- The tooltip and the name for screen readers say it in words: "Claude is working on this".

### Who is writing

- ★ It shows only in the open card, never on the board, and where the result will be.
- ★ Who writes a comment, or thinks about an answer, has a comment of their own under the
  newest one: face, name, "is writing" or "is thinking" where the time goes, and a bubble with
  three dots. The dots are 5 px, in the main color.
- ★ Who edits the description is on the line of its title: a small face, "Linda is editing", and
  three dots of 3 px in gray. The large dots were too much there.
- The dots get lighter and darker one after the other, in 1.8 seconds. With less motion they
  stand still.
- The bubble fades in like a comment. The finished comment takes its place without any motion.
- When two edit the same description, both read so next to *Save*. Nothing is locked.

## Fields and dropdowns

- ★ A dropdown is our own and looks like the other buttons, never the browser's `<select>`.
  Use `<Choose>`. It opens the same menu as everything else, as wide as the button and
  right under it, or above it when there is more room there.
- ★ Every dropdown opens 6 px from its button, and never covers it: below it, or above it at the
  bottom of a phone and where there is no room. That is said once for all of them. Give `<Menu>`
  the place of the button with `under`, and a `<Pop>` the distance `--gap`. A right-click menu opens
  at the pointer instead, and a menu next to another one at its side.
- ★ The one in a card has no "List" label. The dot in the color of the list says what it is,
  and screen readers still hear the name.
- ★ A dropdown doesn't have its arrow against the edge. The arrow is as far from it as the
  text is on the other side. While a choice is saved, the ring and the tick take its place.
- Text in a field is at least 16 px, or iPhones zoom in.

## Phones

- One finger scrolls, and holding for a moment picks something up. Letting go of a card
  without having moved it opens its menu, where the finger was. There is no room for a second menu next to that
  one, so the lists to move to take its place.
- ★ Below 680 px, scrolling sideways ends with an open list at the left edge, or at the end
  of the board. Collapsed lists don't count. The one before that list stays in view beside it, as
  far as there is room. It only stops at one that would be out of reach otherwise, such as
  those in the middle of three or more in a row. A fast swipe passes several. It is off while something is dragged. If the
  board scrolled meanwhile, it then glides to the list where that was dropped.
  A list that is opened glides to the edge too, and one that is collapsed there gives its
  place to the next open one.
- Where a list, an open card, or an open message has more out of sight, that edge fades over 32 px. A
  card that gets the focus stops outside the fade.
- ★ A scrollbar only shows while the pointer is over what scrolls. It takes no room: it
  lies on top of the right edge, or of the bottom edge under the lists of a board.
- It is a gray handle without a track that fades in and out, gets darker under the
  pointer, and can be dragged (`web/src/bar.tsx`). Lists, cards, pages, the list of
  changes, and the menu of boards have it. On a touch screen the browser shows its own.
- Text boxes, code, and what only scrolls in a small window have the browser's scrollbar,
  without a track, and also only under the pointer. With a mouse on a Mac it takes room,
  so test it like that.
- The keyboard never covers what is being written, nor the button that saves it: the app
  gets as tall as the keyboard leaves free (`web/src/keyboard.ts`). Held sideways only
  a strip is left, and the field is scrolled into that.
- Below 680 px words in the bar
  that aren't needed disappear.
- Nothing depends on hovering, and hover styles are inside `@media (hover: hover)`: on
  a touch screen they stay on after a tap.
- Held sideways, nothing is under the notch. Colors and scrolling still reach the edges.
- Opened from the Home Screen, nothing to tap is under the bar at the bottom of an iPhone.
- A control that looks smaller than a finger takes taps around it too.
- ★ The icon that collapses a list is `> <`. It shows when the pointer is over the list
  or the keyboard is on the icon, and always on touch screens. Focus elsewhere in the
  list doesn't show it, because a card has that after its window closes. Its space is
  always there, so nothing shifts.
- ★ When a list that expands doesn't fit in view, the board scrolls along with it in one
  motion, only as far as it takes to show the whole list.
- ★ In a collapsed list, the space under the name is the same as at its sides. A long
  name stays on one line and is cut off.

## Motion

- ★ A change of view or place is animated without anybody having to ask for it. That goes for a
  first design and a prototype too.
- ★ Going from one month to another in a calendar is animated. It slides in the direction
  somebody goes.
- ★ When a switch sorts or groups cards another way, each card moves to its new spot.
- ★ While an animation plays, hover effects are off, tooltips included. Otherwise they flicker on
  what passes under a pointer that stands still, such as the arrows while J and K go through
  cards. Clicks still work. Motion that never ends, such as the dots of who is writing, doesn't
  count.
- ★ What expands and collapses slides open and closed. What just appears on the board or
  disappears from it, such as a new card, fades in and out.
- What a button opens slides out from under it in 180 ms, while what is below makes room,
  and slides back when it closes. That is so for forms, boxes in the settings, an earlier
  description, and completed checklist items. A form that takes the place of its button
  grows out of it. New ones go in `folds` in `web/src/motion.ts`.
- What closes while it still opens goes back from where it is. It never jumps to fully open first.
  Menus, windows, and the label of a button that opens something do the same.
- ★ In a switch of a few short choices, the background of the chosen one slides to the next
  in 180 ms. Every such switch is `Seg` in `web/src/ui.tsx`.
- ★ Another theme fades in over 250 ms, on the whole page at once.
- ★ Menus that do the same kind of job open and close with the same animation. The one of
  *Assign to* is the standard: 8 px out of where the menu was opened, while it fades in. That goes
  for everything the right-click menu of a card opens, and for *Assign to someone* and *Add a due
  date* in an open card. What is in the menu, or how large it is, makes no difference.
- ★ On a phone, what *Move to*, *Assign to*, and *Due date* open is a second page of the card's menu. It
  slides in from the right and pushes the first one out, and *Back* slides them the other way.
  The menu takes the size of the new page at the same time, all in 240 ms. *What cards show* in
  the menu of a board does the same everywhere.
- ★ The calendar opens like the other menus. The owner chose that on 2027-01-01, after it only
  faded at first. Another month slides in from its side in 240 ms.
- ★ When "For you" changes between *By board* and *By date*, each card glides to its new place, in
  380 ms.
- Only a few things just change: the history that takes the place of a card, a text that becomes
  a field, errors, and more lines at the end of a list.
- ★ The highlight fades in and out. A new card only fades in, at its full size and in its
  place.
- The space for it opens first, in 160 ms, and then it fades in over 320 ms. What goes
  away fades out over 200 ms, and then the space closes. Lists, checklist items,
  comments, and rows do the same. The messages at the bottom, which need no space, fade in
  over 180 ms.
- A board that leaves *Your boards* fades out where it was, on top of the one that takes its
  place.
- ★ A card that moves is seen moving. It glides from its old place to its new one
  in 380 ms, on top of the others, while the old gap closes and the new one
  opens. Its highlight shows on arrival. Moves made with the keyboard or the
  list dropdown glide too. A card that was dragged doesn't, because its move was
  already seen.
- ★ While a card is dragged, the others slide aside for it in 200 ms, and close the gap that
  it left. The list gets taller or shorter along with them. The other lists do the same for a
  list that is dragged. The gap itself is in its new place at once, because that is where the
  card would go.
- ★ Boards do the same, in rows: one that has to go to another row slides there. In the menu that
  takes 200 ms, and tiles take 280 ms because they go further. They also slide when the order was
  changed with the keyboard or on another device.
- ★ A list doesn't scroll along with a card that is moved from its right-click menu, so that
  you can go on where you were.
- With the keyboard it does, because the focus stays on the card.
- ★ A collapsed list shows that it takes the card held over it. It gets an outline and
  a stronger background in its own color, and the card in the hand shrinks so that
  it doesn't cover the list. After the drop the number of cards grows for a moment.
- Into and out of a collapsed list a card shrinks and grows. An end that is
  scrolled out of view counts as the edge of its list, where the card fades. A
  card that moves again on the way turns from where it is.
- Lists move like cards. A list glides sideways with everything in it in 380 ms,
  on top of the others, and those make room at the same time. A list folds and
  unfolds in 260 ms, and its content isn't squeezed meanwhile. A new color blends
  in over 300 ms, and a new name fades in while its label grows or shrinks.
- ★ The highlight on a card that an agent changed is calm, not a bright outline.
- It is a pale warm background with a thin line around it. In a list of changes a line only
  gets the background.
- It fades in over 300 ms, stays for 2.6 seconds after the last change, and fades out
  over 400 ms.
- Motion never makes anyone wait: what appears can be used from the first frame,
  and what goes away can't be clicked any more.
- No motion for a whole page except the theme, for more than four things at the same
  moment, or for a card that was just dropped. What makes room for something dragged can be
  more than four, because it moves as one. At most eight cards glide at a time, except when a
  switch gives all of them another spot: then every card in view does. A list that scrolls only
  fades, so that what you read stays where it is.
- What an extra for the season draws lies over the page and takes no clicks. It can move for
  as long as it is on, because somebody turned it on. Nothing turns itself on.
- Snow that lies on something is behind whatever covers it: menus, windows, messages, and
  what is being dragged. Only falling snow passes in front of menus.
- ★ The bar of a checklist glides to its new length in 300 ms, whoever changed the items.
- None of it for people who ask their device for less motion. A button that only starts
  motion isn't there for them.

## Messages

- ★ All messages have the same width, 380 px, so that their edges line up in the corner and the
  buttons stay in the same place. A long text gets more lines. On a phone they fill the width.
  Opening "While you were away" only makes it taller.
- ★ Each one starts with an icon that says what it is about. When it also shows that something is
  being saved, that takes the place of the icon.
- The icon is gray, and red when something didn't work.

## New version message

- ★ It is a toast in the bottom right corner. It stays until it is closed, because it can
  appear when nobody is looking.
- ★ It slides in from the side of the window, and back out when it is closed, in about
  200 ms. The message above it makes room at the same time, but moves back down only once
  the closed one is out of the window, so that they never overlap.
- ★ In light mode it is light, because black was too aggressive. All messages have the
  surface and the shadow of a menu, in light and in dark mode.
- The other messages stay at the bottom in the middle, with the same look. When one of
  them shows on a window under 1,220 px, this one moves up to make room.
- On a phone it is as wide as the screen, less the margins.
- An open dialog covers it, because it is never urgent. So does the keyboard of a phone.
- ★ After an update, a page that is still open suggests a reload. It says so in the same
  message, which takes the place of the one about a new version.
- ★ "See what's new" in that message shows the release notes in a window of Boardie, not on
  GitHub. It is before the button to reload, on the same line, and only there for a release.
- The window lies over the page, so nobody loses their place. Closing it leads back to the
  message, which still has the button to reload.
- It never reloads by itself. The button first waits until everything is saved, and asks when
  there is text on the page that isn't.

- When there is nothing about a version, it can suggest a Boardie with its own icon and
  window, once somebody has used it for two days in that browser. Closing it or trying it
  is an answer, and it never comes back there. Appearance in the settings keeps the same offer.
- ★ It is clear that this isn't a native app. It is never called an app, and the text says
  that it stays this web page. Only the browser's own question says "Install app".
- It only shows where that works. Where the browser can't be asked to do it, as on an
  iPhone, it says which buttons to use.

## What changed while away

- ★ It is a message in the bottom right corner that opens up, with the look of the new
  version message and above it when both show.
- Closed it is one line with the number of changes. The number goes up without moving
  anything. It slides open upwards from behind the line, which stays where it is, and
  closes the same way.
- ★ The arrow only opens it, so it points up and is gone once the message is open. Then only
  the × closes it. An arrow never closes anything for good.
- ★ "Recent changes" in the menu on the board name opens the same message, also when nothing is
  new. It has that name in its line instead of a number. What is new comes first, then a
  thin line that says "You stopped reading here", and then the rest. Without anything new
  there is no such line. "Show older" at the end goes further back.
- It tells what agents, scripts, and other people did, and never what the person did.
- ★ Each person can turn the message off in the settings. "Recent changes" still opens it.
- ★ When more comes in, it lights up like a card that an agent changed, with the same
  color and times. Open, only the lines with something new do, or the heading when they are
  folded away. More in a row keeps the light on instead of flashing again. In a tab in the
  background it waits until somebody can see it.
- Open it scrolls when it gets taller than 62% of the window.
- ★ There are two views, and a switch in the top right corner: by what happened, which is
  the first one shown, and by card. The browser remembers the choice.
- ★ Switching between them fades from one to the other, in 180 ms, while the message slides
  to its new height.
- ★ By what happened, a line reads like a sentence with the number first, such as "6 cards
  moved to Done". It opens to the cards, each with its number in front of the title.
  Opening one closes the others. With up to six cards everything starts open.
- ★ Where the card alone doesn't tell what changed, by what happened also shows a preview
  under its title: the start of a new comment, or what each small edit did, such as the
  item that was ticked or the new part of the description. It is plain text of at most two
  lines. A card shows up to three, the latest first, or two and how many more there are.
  What was written is dark, and the words around it are gray. A comment that was edited
  shows its new text, and one that was deleted isn't shown.
- ★ By card, each card has one summary, whoever did it. The most important thing is on its
  own line, and the rest in a gray one below. The order is fixed: archived or deleted,
  moved, added, comments, checklists, files, description, name. Cards with only small
  edits are together at the end.
- By card there are headings for the time, such as "Last hour". By what happened there are
  no times: the history of the card has them.
- ★ With several authors, their faces are on top of each other at the top, with how many
  there are and a tooltip with the name on each. A single author has the name beside the
  face. By card, small faces beside the number of the card show who did something to it.
- ★ Every mention of a list is a small label in its color.
- ★ Both views have the same spacing: 44 px for a heading or title, and 30 px for a line
  under it. What is under a heading starts below its text.
- A click on a card opens it, and the message is still open afterwards.
- By card, the number is at the right end of the line with the name, small and gray like on
  the board.
- The names start at the same left edge as the line at the bottom, and the × is as far
  from the right edge. The row with the count has no box of its own: with a mouse, only
  the arrow and the × get a background.

## Settings

- ★ A menu on the left with an icon for each section, and one section at a time
  in a white panel. The links to the API reference and the source code are under
  the panel.
- ★ The buttons to connect an agent or create a key are above the list of agents,
  with clear space between them and no line. They stay when the steps or the form
  open under them. With nothing connected the steps are open from the start.
- ★ A box slides out from under its button and pushes down what is below it, and
  slides back when it closes. When one box takes over from another, they fade
  into each other and only the height moves.
- The button of an open box is highlighted and says "Close", see [Forms](#forms).
  One box is open at a time.
- Forms open in place, in a gray box where they were asked for, not in a
  dialog. A box that opens scrolls into view and has the focus. Escape closes it
  and the focus goes back to its button. A new key is the exception: it can't be
  shown again, so only its Done button closes it, and the buttons above it are
  off until then.
- Click a name to rename it, so a row only has the buttons to pause and to disconnect.
- ★ Somebody who already uses Boardie adds their own password, so the owner has no button for
  that. Only while everyone has to sign in, a person without a password gets *Make a sign-in
  link*, since they couldn't get in otherwise.
- ★ A choice that needs something else first isn't turned off. It can be clicked, and asks for
  that right there: *Ask everyone to sign in* opens the form for the owner's own email and
  password, and is done once they are saved. Before that it says who has no password yet.
- ★ When a person or agent was last active is on a line of its own.
- The access of an agent is the first thing on the line under its name, with a small arrow.
  It opens a menu, so it needs no button. An eye stands for read-only, and a
  pencil for full access.
- A paused agent has a dimmed face and the word "Paused" before its access, and *Resume*
  takes the place of *Pause*. Neither asks first, because the other one undoes it.
- ★ Changing the password shows the agents and scripts, each with a box to pause it. None is
  ticked at first. One box above them ticks all, and shows a line when only some are. They
  are in columns where there is room, with their faces and when they were last active.
- The message after that says who was paused, or that they all still have access, and
  leads to the list.
- Disconnect is gray in a row, and only red in the question that follows.
- A problem with a name shows under it, and the field stays open.
- A command breaks between words, and the rest of a long line is indented. A
  word wider than its box breaks after a slash. Copy buttons are gray.
- ★ One switch in Appearance turns all the extras for the seasons off.
- Two or three short choices are a row of buttons in one gray bar, like the
  theme. Choices that need explaining are boxes with a radio button.
- What is about the person is under *You*, which comes first. *People* and *Updates* are only
  there for the owner.
- On a phone the menu is a row of tabs without icons, the content isn't
  indented, a row keeps its button on the same line, an agent's two are under its text, and Copy is under the
  command. Tabs that don't fit scroll sideways and fade at the edge. A line
  of text beside a wide button goes under both. ★ The footer stays on one
  line, version included: it drops words before it wraps.

## Setup and sign-in

- ★ Setup and sign-in look the same. So do a new password and approving an agent.
- What the browser shows after approving the command line tool looks the same too. A green
  tick takes the place of the link between the two pictures, or a red cross when it wasn't
  connected. Under it are a title, one line, and one button.
- ★ The page has two sides: the form on the left, and cards sliding at an angle on
  the right. The cards are lists like the app's own.
- ★ They lean to the right by 8 degrees, and the contrast is soft. The background
  is a muted blue, not the full board color.
- ★ The side with the form has a clean edge and a tight shadow on the cards, as if
  it lies on top of them. No fade.
- ★ The side with the form is frosted glass, on trial (solid before). The cards go
  on behind it. You notice them moving, but their outlines are soft: a blur of
  38 px was too subtle and 24 px a bit too clear. It has a thin light edge. The gray text on it is a bit stronger.
  It is solid for people who ask their device for less transparency.
- ★ The cards stay on their side. The form as a card on top of them made the page
  too busy.
- Approving an agent asks two things: its access and its name. The line under the access
  says what it can do, and changes with the choice. Creating a key asks the same.
- ★ What is about a person is centered: a big face, the title under it, one line of text,
  and then the form. The face takes the place of the bird, because both together looked
  strange. Until there is a name, it shows the bird in the color that was picked.
- ★ "Who are you?" has the faces loose, without boxes, in two columns, also on a computer.
  They are 104 px, with 48 px between the columns and 36 px between the rows. The name is
  under the face. "Someone new" is the last one, with a plus.
- Who has a password has a small lock on the face.
- ★ Above the last buttons is a short trail of the bird's steps instead of a line, with the
  same space above and below. ★ They appear one after the other, from left to right. That
  happens once for each page, and not for people who ask their device for less motion.
- ★ *Back* and the main button share that last line, one third and two thirds of it.
- The first page is a choice between equal boxes. Each has an icon in place of the radio
  button, because a click goes straight on, and none is marked or filled as the main one.
- Boxes to choose from have a thin line of 1 px, here and in Settings. The owner wasn't sure
  about 2 px.
- Somebody whose team is paused sees the same page. It says what happened in one paragraph,
  and has the message of whoever paused it in a gray box, so that it reads as somebody else's words.
- Neighbouring columns go in opposite directions, at about 14 px a second, and the
  loop has no visible start. It is decoration, so it takes no clicks or focus, and
  screen readers skip it.
- When the page opens, the cards fade in and rise a little, once, in 900 ms. The form is there from the first frame.
- Below 861 px only the form is left. With less motion the cards stand still.

## People

- A person's face is their initial in white on a full circle in their own color, or their
  picture. An agent's circle is pale, so the two can't be mixed up.
- The eight colors for people are the hues of the agents, all equally dark. In dark mode the
  circle is light and the letter dark. Someone new starts with a color that nobody has yet.
- ★ What somebody else's agent does says whose it is, such as "Codex for Linda". The person's
  own agents only have their name.
- The person is "You" everywhere, also when it is about them: "Sam shared this board with you".
- ★ In the menu on the board name, a line separates its settings from what opens or archives
  something.
- ★ *Share* is in the menu on the board name, with the icon that phones use for it.
- ★ The window to share a board lists only who is on it, each with what they may do. *Add
  someone* opens a menu with everybody else, and the way to invite somebody new.
- ★ Inviting somebody to a board happens in that window too: their name, what they can do on
  the board, and then the link. Nobody is sent to the settings for it.
- ★ *Remove from board* is the last choice in the menu of a person's access, under a line. It
  asks first, and so does leaving a board.
- A choice in that menu has a line under it that says what it allows. Use `text` in `<Choose>`.
- Up to four faces show, on top of each other. With more, the last circle has how many.
- ★ A face without its name next to it has the name in a tooltip, also for agents and for each
  face of a few on top of each other. The circle with a number has the names of the rest.
- What can't be changed looks like text: no button, no hand cursor, and no empty places that
  ask to be filled.
- ★ A card is assigned to one person or agent. In a list only the face shows, 22 px, at the
  right end of the line with the icons.
- ★ In the open card the line under the title has the assignee, such as "Assigned to Linda", and
  then the due date. Each opens what changes it. With nobody it says "Assign to someone", which
  isn't there for a person who is alone and has no agents, and without a date "Add a due date".
  Labels come last, see [Labels](#labels).
- That menu has the person first, then the others on the board, and the person's agents under
  a line. *Nobody* is last, and only when there is somebody to take off.
- ★ *Assign to* in the menu of a card on the board opens the same list next to it. It is left
  out when there is nobody else to choose.

## Due dates

- ★ A card on the board shows its date only when it is late or due soon. Each board says what
  soon is: 3 days, 1 week, or 2 weeks. An open card always shows it.
- ★ A date looks and reads the same everywhere: "3 days late" in red, "Today" in dark ink, then
  "Tomorrow", the name of the day for the rest of a week, and after that "Jan 28". The year is
  there when it is another one and far away. The whole date is in a tooltip in the open card.
- A card in a list that means done is never late.
- ★ In the calendar a click on a day or on *No date* only selects. *Save*, at the bottom right,
  keeps it and closes. Closing it in any other way changes nothing.
- The calendar starts with *Today*, *Tomorrow*, and *Monday*, which only select too. The day
  that is picked is filled, today has a ring, and days that are over are gray.
- ★ On a board the calendar opens from *Due date* in the menu of a card, next to that menu. Once
  something in it was pressed, moving the pointer over the menu no longer closes it.

## What cards show

- ★ It is a second page of the board's menu, and all pages of that menu have the same width, 306 px.
- A sample card at the top and the board behind it change at once, also while an icon is
  being dragged. Each icon has a handle, its name, and a switch. With the keyboard, the arrow
  keys on a handle move it.
- ★ Labels show under the title, above it, or not at all. When that changes, they and the titles
  glide to their new places in 240 ms.

## Labels

- ★ A label is a tinted pill in the color of its name. With a value, the name is softer and the
  value bold. There are eight colors and gray, and they aren't used for anything else.
- ★ On the board labels have a line of their own, which wraps. The gap to the title looks the same
  as the one to the icons: 6 px and 10 px, because letters leave room below them.
- ★ With the mouse on a color, every label of that name shows it at once, also on the board behind.
  It goes back when the mouse leaves. A finger and the keyboard have no such preview.
- ★ A color under the mouse is a little larger, with a darker edge, in 120 ms.
- In an open card they are on the line of the assignee and the due date, also when the board
  hides them. The + after them opens a box to type in, with the labels of the board under it. It
  stays open for the next one, and says what a label would replace.
- A click on a label there opens its values, its colors, *Show only these cards*, and *Remove label*. Labels glide in
  200 ms when one comes or goes.
- *Labels* in the menu of a board unfolds one name at a time, with its color, name, and values.

## Filters

- ★ Several labels, people, or dates mean any of them, and another of the three narrows that down.
  With two or more labels, *Any* and *All* are next to *Labels* in the menu.
- ★ What is picked is on a line of its own, under the bar, and above it on a phone. The line only
  takes room while a filter is on, and slides open and shut in 180 ms.
- ★ Nothing on it has a border. Labels have their color, and people and dates are on white. All of
  them have an ×, and a click anywhere on one takes it out.
- ★ What is joined means "or": 2 px apart, with round corners only at the two ends. What stands
  apart means "and", and has that word in between. Screen readers hear both words.
- ★ Then comes "4 of 14 cards", and right next to it an × with the tooltip "Clear the filter".
  The count is a button that opens the menu to save the filter, see [Views](#views). ★ It has a
  small down arrow, and a gray background under the pointer and while its menu is open. On a phone
  the arrow points up, as that menu does. For who can only read the board, it is plain text.
- ★ The line wraps when it is full, so that nothing in it is hidden. An "and" goes along with what
  comes after it.
- The menu opens with the field on top, which has the focus on a computer. It stays open after a
  choice. Each choice says how many cards it would show together with what is picked elsewhere, and
  is dimmed when that is none.
- ★ *Me* comes first under *Assigned to*, and means whoever is looking. It has the icon of *For you*,
  because a face is always one person. The person's own name and face are right after it, for a
  filter that means them for everyone.
- ★ A filter whose meaning changes by itself has a dashed line under its word, on the line and in the
  menu: *Me*, *Late*, and *Soon*. It is 1 px, 4 px under the word, in the word's color at 55%. What is
  fixed never has it: a person, *Nobody*, or a label.
- What such a filter means now is next to it in the menu, such as "until Jan 8", and in the tooltip on
  the line. In the menu all names line up, after a face or an icon.
- Cards that no longer fit fade out in 140 ms. Then the others glide to their places in 280 ms,
  and those that are back fade in. Nothing reacts to the pointer meanwhile.
- ★ Words are a filter too: a chip with a magnifier and “export”. Typing in the menu offers *Cards with
  “export”* after the labels and people with that name. It takes the place of earlier words.
- A card that is open stays on the board, and goes once it is closed if it no longer fits. A new one gets the
  label and the person of the filter, where there is only one, and its form says so first.
  It stays until the filter changes.

## Views

- ★ A view is a filter with a name. Only the word "view" is used, never "saved filter".
- ★ Its name comes after the one of the board, "Boardie / Beta", with "Boardie /" in soft text. A
  phone without room for both shows only the view. A click on it opens the settings of the view,
  and from there those of the board.
- ★ The first line of that menu has the name and the dot of the board, and leads to all its cards.
- ★ The line with the filter is closed while a view is open. It slides open once the filter differs
  from the view, and closes after it is saved or undone. The *Filter* button stays highlighted.
- ★ Views are on top of the *Filter* menu too, with the number of cards. A click opens one and closes
  the menu. The open one has a tick, and a click on it leads back to the whole board.
- Its icon is a bookmark, everywhere.
- ★ The menu on the count has *Save to Beta*, *Undo changes*, and *Create new view*, in this order. The
  first two are only for a view that was changed. What can't be done is left out: a view without any filter can only be undone.
- ★ *Create new view* is at the bottom of the *Filter* menu too, above the count. It slides open once there
  is something to save: a filter, or a view that was changed.
- A menu with a second page slides to it and back, and keeps its place. Esc goes back first.
- ★ A label that every card of an open view has isn't on its cards: the view's only label, or all of
  them with *All*. With *Any* and several labels they stay, because they tell the cards apart, and so
  does `bug:frontend` in a view of `bug`. This goes by the filter as it is now, also when it was changed.
  An open card shows all its labels, and a filter without a view hides none.
- Opening a view moves the cards as a filter does, and the new name fades in.
- × and *Clear* lead to the whole board, also from a view.

## Search

- ★ `/` opens it, and ⌘K or Ctrl+K, also while typing and in an open card. The button is a
  magnifier in the bar, before the links. ★ A phone has none, and pulls down instead.
- ★ Closing a card that was opened from it leads back to the search as it was, with the same
  words, in the same place. Esc once more closes the search. In that card, J and K go through the
  results, and the one that was open last is then selected.
- ★ Each result is a card of its own on gray, because lines of text looked alike. Results are
  under the name of their board, the current one first, with their list at the right as in
  "For you".
- Under the title is where the words were found, in one line, unless the title has all of them.
  An icon says if it is the description or a checklist, and a comment has its face and name.
- Found words have a gray background. They aren't bold or in color, which the selection, the
  lists, and the boards already use.
- Results come while somebody types, and the old ones stay until then. The arrow keys select
  and Enter opens, without leaving the field.
- "1 more in the archive" shows archived cards at the end, with an outline and gray titles.
- Opening it again has the last words, selected, so that typing replaces them.
- On a phone it fills the screen, with the field at the bottom, where the bar was.
- ★ On a phone, pulling the page down opens it too, as on an iPhone. Search is above the page and comes
  down with the finger, and the page makes way at the bottom. The field comes in first, with the filters
  right above it, and those move up to their place on the way. It only starts when what is under the finger
  is at its top, so scrolling back up never opens it.
- After 120 px, letting go brings it in all the way in 320 ms. Letting go earlier, or while pushing it back
  up, sends it out again. Nothing says when it is far enough, because search itself shows it.
- On a phone it leaves the way it came, in 240 ms, and the page comes back from below. That is so for the ×,
  Escape, and "Show 4 cards on Boardie", and it also slides in when it is opened from the menu on the bird.
  With less motion it only follows the finger.
- ★ Nobody sees a gesture, so a dimmed "Pull down to search or filter" is above the bar of a phone, on a
  board and on the page with all boards, also without any board. It is only there while nothing else
  is: it fades out as soon as a list or a board needs the room. Only its words count, so that a long list that
  shows next to a short one doesn't hide it. For the others, and for
  people who can't pull, "Search and filter" is in the menu on the bird, only on a phone.

### Narrowing it down

- ★ `label:`, `assignee:`, `due:`, and `board:` narrow a search down, with the same chips as
  [Filters](#filters), in front of the words. A click takes one out, and so does Backspace in an empty field.
- ★ What is typed completes in the field. The rest is clearly lighter and thinner than what is typed, and on a
  computer a small "Tab" comes after it. Tab takes it, and so does the right arrow at the end.
- After an operator, its values are listed with their numbers of cards. Enter takes one, and so does a
  space after a whole name.
- ★ The operators are always in sight while somebody types, and the one that fits has an outline. On a computer
  they are under the field, and on a phone right above it. *@me* adds its chip at once.
- Words that a filter is called like offer up to 5 chips, after "Filter by".
- What doesn't exist says so: "No label is called “nope”."
- ★ "Show these 2 cards on Boardie" is above the results, with Shift and Enter as its keys. It makes this the filter
  of the board. The first card is still the one that Enter opens. It isn't there when it would change nothing, or
  when two boards are named.

### On a phone

- ★ What filters a board is above the field: views, labels, people, dates, and boards, all at once and not behind
  tabs. It starts with the filter that the board has.
- ★ The keyboard only comes with a tap on the field, because it would cover all that. It goes as soon as
  somebody scrolls.
- Each choice has the number of cards it would leave. What leaves none is dimmed.
- Nothing changes on the board until "Show 2 cards on Boardie", right above the field, next to *Clear*. After
  that, it says "Show the whole board". Only a view opens right away.
- ★ *Create new view* comes after the views. It is always there, so that nothing moves, and dimmed until
  something is picked that isn't a view yet. It shows the cards on the board and asks for the name there.

## For you

- ★ "For you" has a part for each board, in the order of the boards, with a dot in the board's
  color. A card there has its list at the right, in the color of the list, and under the title
  the newest comment: face, name, and at most 2 lines of text, or 3 on a phone. The time is only
  shown on a computer, next to the name, because at the right edge it looked like the due date.
- ★ The switch *By board* and *By date* is at the right of the title, and each browser remembers
  it. By date, the parts are *Late*, *Soon*, *Later*, and *No date*, and a card says on which
  board it is. Every date shows there, because the cards are in that order.
- ★ The due date of a card there is left of its list. In the part of a board, cards that show a
  date come first.
- A card with a due date that nobody has is there too, with "Assigned to nobody".
- "For you" is a link in the bar, with the number of cards next to it. On a phone it is in the
  menu on the bird, with the same number. Without cards, there is no number.
- ★ Until that number is known, the small ring is in its place.
- That ring is as wide as a number of one digit, so the link doesn't move when the number comes.
- ★ Cards that are done are one quiet line under the others, "4 more in Done", with a clock, like
  the line for older cards in a list. It opens and closes them.
- ★ Closing a card that was opened from "For you" leads back to the same place on the page.
- Lists of done cards that were open there still are, and with the keyboard the card
  has the focus again. The link in the bar starts at the top.
- With nothing assigned it says "Nothing is waiting for you", and what comes there.
- ★ The switch "Cards here are done" is in the menu of a list, under how many cards show.
- ★ Without any board the bird sings and flutters, as in the README. The build makes that
  picture from `docs/images/bird.svg` and `bird-dark.svg`, so a new bird only has to go there.
- ★ The form for a new board slides in above what is on the page, also when that is the bird.
- ★ In the settings *You* comes first, then *People*, then *Agents and scripts*.
- ★ To change their picture, a person clicks their face in the settings. A pencil covers it
  while the pointer is on it. On a touch screen a small one always shows at its edge. A menu
  opens: upload a picture, use a Gravatar, or go back to a color. Gravatar asks for the
  address in a box, which starts with the one they sign in with.
- ★ Nothing cuts an uploaded picture on its own. In a box under the face, the person drags it
  under a circle and zooms with a slider, the wheel, or two fingers. What is outside the
  circle is darker, and the arrow keys move it too.
- *Your data* and *Delete your account* are the last rows of *You*. The form to delete lists what
  happens to each board before it asks for the password, and only the lines that are true for
  that person. The download is next to the red button. ★ Where several people
  could become the admin of a board, their line has a menu, with one already chosen.
- An invite is a plain address to send to somebody, and is only shown once. Where the server can
  send email, the form has a second field for an address, which can stay empty. The button says
  what happens: *Make a link* or *Send invitation*. When the email can't be sent, the box
  says so and shows the link.
- The page of an invite has the address it was sent to filled in already.
- Terms of use are one checkbox above the button, which starts empty. The button always works,
  and says what is missing. When the terms change, a page before the boards asks again.
  Whoever doesn't agree can download their data and delete their account there.
- Links in emails that end something, such as saying no to an invite, open a page with a button.
  Mail programs open links by themselves, so opening one ends nothing.
- In a hosted beta (ADR-023), where the number of people is limited, the pages call a place a
  *spot*.
- ★ In a hosted beta, where everybody on a team can invite a number of people, *People* is in everybody's
  settings, and says how many that is. The buttons to invite aren't there once somebody has
  used theirs. Whoever invited somebody can remove them until they come in.
- ★ Where the people on a board are limited, *Share* says how many can be on it once it is
  full, in the place of the button to add somebody.

## Emails

- They look like the pages before the boards: the bird at 52 px, a title, a line of text, and
  one filled button as wide as the text, in light and dark.
- Under the button are smaller gray text and the whole link, for when the button doesn't work.
  The last line says which install sent it.
- An email that somebody may not want has a small gray link below everything else, to say no or
  to leave the list.
- An email with nothing to do has no button.
- An email can also have a code to type instead. It is large and in a gray box under the button,
  and takes the place of the whole link.
- Nothing loads from a server, so the font is the device's own unless it has Figtree. The bird
  comes with the email, once for light and once for dark. Without it nothing is lost.
- The plain text says the same. Both are made from the same words in `internal/mail`, so a
  new email only brings its text.
- The light look is written on each element, because some mail apps drop the styles at the
  top. The dark look is only there, so those apps show the light one.

## Admin page

- The page for whoever runs the hosted beta has the colors, buttons, and boxes of Boardie, but
  no board behind it.
- Each page starts with what matters as its title: "34 seats left", "One thing to look at".
- A red dot next to *Health* shows on every page when something is wrong.
- Deleting a team has no button, only the command to run on the server. Taking somebody off the
  waiting list and withdrawing an invitation ask first.

## Words

- Short, plain sentences. Say "agents and scripts" and "key", never identity, token,
  or account for them.
- A problem message says what didn't work and what to do about it.
- ★ Say what an option does and who it lets in, not whether that is safe. Boardie doesn't
  know the network it runs on.
- Say "local network" and "public network", never "at home" or "from outside".
- Use the same word everywhere. *Archive* can be brought back, *Remove* and
  *Delete* can't.

## Before calling it done

Look at it in light and dark, at 1280 and 390 px wide, with long text, with
nothing in it, on an archived card, with a slow server, and using only the
keyboard.
