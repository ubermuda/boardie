# DESIGN.md

How Kanban looks and behaves, so that a new screen feels like the ones already
there. When a rule here and the app disagree, ask which one is right, then fix
the other.

**★ marks what the owner asked for or confirmed.** Only the first sentence after
the star is theirs. What follows it is how it was built. Don't change a starred
rule without asking. Everything else is a choice made while building. It can
change for a good reason, and this file changes with it.

## Principles

- ★ **Simple first, with sensible defaults, and options for those who look for
  them.** The reference is the original Trello, because other tools do too much.
- ★ **Instant: a change shows at once, a board opens in under 250 ms, and nothing
  polls.** Saving happens behind the scenes.
- **Never lose what someone typed.** If saving fails, the text comes back. A
  form with text in it doesn't close by itself.
- **Quiet until needed.** Show the thing itself. Forms, options and history
  wait behind a click.
- **Everything works with a mouse, a finger and a keyboard**, in light and dark.

## The Soft look

- ★ A pale background tinted by the board's color, with rounded lists and cards.
- ★ Figtree for all text. It comes with the app: nothing loads from elsewhere.
- ★ A list's name sits in a pill in the list's color, never in a colored band
  across the full width of the list.
- Color says something: which board, which list, the main action, a problem.
  Everything else is gray.
- Shadows are soft and tinted by the board. Only what floats has a strong one:
  a dialog, a menu, a message, a card being dragged.
- Colors are variables at the top of `web/src/style.css`, each with a light and
  a dark value. Use those before adding one.

| Variable | For |
|---|---|
| `--ink`, `--soft` | Text, and quieter text or icons |
| `--card`, `--panel`, `--dlg` | Cards and fields, gray areas, dialogs |
| `--act`, `--on` | The main action, and text on it |
| `--quiet` | Other buttons |
| `--tint` | Selected, or made by an agent |
| `--bad`, `--good` | Destructive actions and problems, and something saved |
| `--line` | Borders |
| `--g`, `--lc` | The board's color, the list's color |

Corners: 28 px for dialogs, 24 for lists and large panels, 16 for cards, 14 for
fields, fully round for buttons and pills. What sits inside something has
smaller corners than what is around it, except buttons.

## The bar

- ★ A normal full-width bar at the top. It floated at the bottom at first. The
  owner tried both and chose the top on 2026-12-24.
- Board name and its menu on the left, everything else on the right.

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

- ★ The History button is highlighted while the history shows. Any button that
  switches a view does the same, and a second click switches back.
- Labels say what happens: "Archive card", "Add an item". Not "OK" or "Submit".

## Clickable things

- ★ Everything that can be clicked has the hand cursor and a pressed state. This
  goes for buttons, links, cards, tabs, dropdowns, checkboxes and text that is
  clicked to edit it. The one exception is the empty part of a list's header,
  which is only for dragging and has the grab cursor.
- Pressing darkens a little and shrinks by 1 to 3%. A card only changes color,
  because dragging measures its size. A link inside something clickable doesn't
  press what is around it.
- The rules are under "Pressed" in `web/src/style.css`. Add new kinds there.

## Loading and success

- ★ Every action that uses the API has a loading state and a success state. They
  are small cues on the thing that was used.
- ★ Nobody waits for them: the change itself shows right away.
- The loading state is a small ring. It only appears after a quarter of a
  second, so a fast answer doesn't flicker.
- The success state is a green tick that fades after a second. When the result
  can be seen, as with signing in or loading more, that is the success state.
- Something that was archived or removed can't show a cue any more, so the
  message at the bottom does.
- A failure puts things back as they were and shows a message.
- Neither state moves anything around it.

| When | Use |
|---|---|
| The change shows at once | `change`, and `<State id>` where it shows |
| A button has to wait for the answer | `<Act>`, or `saving()` on a form's button |
| A question has to wait for the answer | `wait: true` on the question |
| There is nothing to show yet | `<Wait />` |

## Icons

- ★ Every section title in a card has an icon, and so does every line of its
  history.
- ★ "Add a list" has an icon. It is a plus, as on everything that adds.
- Drawn as lines on a 14 px grid with rounded ends. The shared ones are in
  `web/src/ui.tsx`, the ones for cards in `web/src/past.tsx`.
- One meaning per icon: the speech bubble is always comments.
- In titles and history they are gray, so that the text comes first.
- A button with only an icon needs a label for screen readers.

## Forms

- ★ A form to add something hides behind a button: "Add a card", "Add an item".
- ★ A new card asks only for its title. The same goes for other forms: ask for
  what is needed to start, and leave the rest for later.
- ★ Adding a card closes when it is left empty. Other small forms do the same,
  and any form with text in it stays. Use `useLeave`: it waits for the mouse
  button to come up, so that nothing moves under a click.
- After adding, the form stays open and focused for the next one.
- ★ A comment box starts one line high and grows to about three when used.
- Enter saves a single line. Cmd or Ctrl with Enter saves longer text. Escape
  leaves a small form and doesn't close the card.

## Editing in place

- ★ Click the description to edit it, with a hover state and no Edit button. Do
  the same for other text where a click has no other job.
- ★ Checklist items are edited in place too. A click on the text edits it, with
  the cursor where the click was, and only the checkbox ticks the item. The text
  doesn't move when the box appears.
- In the description, links still open and dragging still selects.
- Clicking away saves a single line. Longer text is only saved with its button,
  and stays open once something changed.
- When the click is the only visible way in, the keyboard gets a button that
  appears when Tab reaches it.

## Destructive actions

- ★ In a card, everything destructive asks first, and so does archiving, in the
  app's own dialog and never the browser's. Use `question` in `web/src/ui.tsx`.
- Outside a card, archiving happens at once and shows a message with Undo.
  Deleting for good always asks.
- The dialog names the thing, says what goes with it and whether it can be
  undone. The focus starts on Cancel.
- The button repeats the verb. It is red when there is no way back, and blue
  when there is, as with archiving.

## Cards

- ★ What is in a section is indented by its icon, so it lines up with the title.
  Only the icon is in the left margin.
- ★ History replaces the content of the card, in the same window. In general,
  don't stack windows, except to ask a question. Unsaved text is kept behind it.
- ★ A file can be dropped on an open card. The whole window takes it, so a near
  miss doesn't make the browser open the file.
- ★ Comments need real design, not a plain list. Each has a round face, the name
  and time, and the text in a bubble. You have a person icon in the main color.
  Agents have their initial in a lighter one, and the word "Automated".
- ★ Completed checklist items can be hidden. The count and the bar still
  include them, and the choice stays in that browser.

## Fields and dropdowns

- ★ A dropdown doesn't have its arrow against the edge. It has our own arrow, as
  far from the edge as the text is on the other side.
- Text in a field is at least 16 px, or iPhones zoom in.

## Phones

- One finger scrolls. Holding a card for a moment picks it up.
- Below 680 px a card's sidebar goes under its content, and words in the bar
  that aren't needed disappear.
- Nothing depends on hovering.

## Motion

- Short, and only to show where something came from: 120 to 140 ms.
- None of it for people who ask their device for less motion.

## Words

- Short, plain sentences. Say "agents and scripts" and "key", never identity,
  token or account for them.
- A problem message says what didn't work and what to do about it.
- Use the same word everywhere. *Archive* can be brought back, *Remove* and
  *Delete* can't.

## Before calling it done

Look at it in light and dark, at 1280 and 390 px wide, with long text, with
nothing in it, on an archived card, with a slow server, and using only the
keyboard.
