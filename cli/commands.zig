//! The command tree. An option ending with ? takes a boolean, :x is a shortcut.
pub const Command = struct {
    path: []const u8,
    flags: []const u8 = "",
    min: usize = 0,
    max: usize = 0,
    group: bool = false,
    help: []const u8,
};

pub const commands = [_]Command{
    .{ .path = "", .flags = "version:v?", .group = true, .help =
    \\Work with your Boardie boards from the command line.
    \\
    \\Sign in once with "boardie login". Without a browser, set BOARDIE_URL and
    \\BOARDIE_KEY instead; a key comes from Settings, under "Agents and scripts".
    \\
    \\Boards, lists and cards can be given by name, ID or link, and boards and cards
    \\also by code, such as HOME or HOME-42. Everything else has an
    \\ID, which "boardie card show" prints. A text given as "-" is read from the input.
    \\
    \\Usage:
    \\  boardie [command]
    \\
    \\Available Commands:
    \\  archive     List what is in the archive, latest first
    \\  board       List, show, add and change boards
    \\  card        Show, find, add, move and change cards
    \\  checklist   Add, rename and delete the checklists on a card
    \\  comment     Add, change and delete comments on a card
    \\  completion  Print the script that completes commands in your shell
    \\  file        Attach, save and delete files on a card
    \\  help        Help about any command
    \\  history     Show what happened to a card, and bring back earlier descriptions
    \\  item        Add, tick, change and delete checklist items
    \\  label       List and change the labels on a board
    \\  link        Add and delete the links on a card
    \\  list        Add, move and change the lists on a board
    \\  login       Sign in, by approving it in your browser
    \\  logout      Sign out on this computer
    \\  status      Show where you are signed in, and for whom
    \\  view        List, add and change the views of a board, which are filters with a name
    \\  watch       Show changes as they happen
    \\
    \\Flags:
    \\  -h, --help[=true|false]      help for boardie
    \\      --json[=true|false]      print the API's answer as JSON
    \\  -v, --version[=true|false]   version for boardie
    \\
    \\Use "boardie [command] --help" for more information about a command.
    \\
    \\Exit codes:
    \\  0  it worked
    \\  1  it failed
    \\  2  the command was not right
    \\  3  nothing, or more than one thing, has that name or ID
    \\  4  you are not signed in
    },
    .{ .path = "archive", .flags = "type", .help =
    \\List what is in the archive, latest first
    \\
    \\Usage:
    \\  boardie archive [flags]
    \\
    \\Examples:
    \\  boardie archive --type card
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for archive
    \\      --type string         card, list or board
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board", .group = true, .help =
    \\List, show, add and change boards
    \\
    \\Usage:
    \\  boardie board [flags]
    \\  boardie board [command]
    \\
    \\Available Commands:
    \\  add         Add a board
    \\  archive     Put a board in the archive
    \\  delete      Delete an archived board for good
    \\  edit        Change a board's name, code or color
    \\  list        List your boards
    \\  restore     Bring a board back from the archive
    \\  show        Show a board, with its lists and cards
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for board
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie board [command] --help" for more information about a command.
    },
    .{ .path = "board add", .flags = "code color list", .min = 1, .max = 1, .help =
    \\Add a board
    \\
    \\Usage:
    \\  boardie board add <name> [flags]
    \\
    \\Examples:
    \\  boardie board add Website --code WEB --list "To do" --list Doing --list Done
    \\
    \\Flags:
    \\      --code string         short code for its cards: HOME gives HOME-1, HOME-2 (default: made from the name)
    \\      --color string        blue, plum, forest, coral, yellow, teal, lime, or rose
    \\  -h, --help[=true|false]   help for add
    \\      --list stringArray    name of a list to start with; repeat for more
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board archive", .min = 1, .max = 1, .help =
    \\Put a board in the archive
    \\
    \\Usage:
    \\  boardie board archive <board> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for archive
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete an archived board for good
    \\
    \\Usage:
    \\  boardie board delete <board> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board edit", .flags = "code color name", .min = 1, .max = 1, .help =
    \\Change a board's name, code or color
    \\
    \\Usage:
    \\  boardie board edit <board> [flags]
    \\
    \\Examples:
    \\  boardie board edit Website --name "New website"
    \\
    \\Flags:
    \\      --code string         the new code; links with the old one keep working
    \\      --color string        blue, plum, forest, coral, yellow, teal, lime, or rose
    \\  -h, --help[=true|false]   help for edit
    \\      --name string         the new name
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board list", .help =
    \\List your boards
    \\
    \\Usage:
    \\  boardie board list [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for list
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board restore", .min = 1, .max = 1, .help =
    \\Bring a board back from the archive
    \\
    \\Usage:
    \\  boardie board restore <board> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for restore
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "board show", .flags = "list:l view with", .max = 1, .help =
    \\Show a board, with its lists and cards
    \\
    \\Usage:
    \\  boardie board show [board] [flags]
    \\
    \\Examples:
    \\  boardie board show Website
    \\  boardie board show Website --list "To do" --with descriptions,comments
    \\  boardie board show Website --view Beta
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for show
    \\  -l, --list stringArray    only this list, by name or ID; repeat for more
    \\      --view string         only the cards of this view, by its name
    \\      --with strings        also what is on the cards: descriptions, comments, or both with a comma in between
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card", .group = true, .help =
    \\Show, find, add, move and change cards
    \\
    \\Usage:
    \\  boardie card [flags]
    \\  boardie card [command]
    \\
    \\Available Commands:
    \\  add         Add a card
    \\  archive     Put a card in the archive
    \\  assigned    Show the cards that are assigned to you, on all boards
    \\  delete      Delete an archived card for good
    \\  edit        Change a card's title, description, assignee, due date, or labels
    \\  find        Find cards by words, label, person, or due date
    \\  move        Move cards to a list, or within their list; they go last without --first or --after
    \\  restore     Bring a card back from the archive
    \\  show        Show everything on a card
    \\  working     Show that you are working on a card, or that an answer is coming
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for card
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie card [command] --help" for more information about a command.
    },
    .{ .path = "card add", .flags = "after assign:a board:b description:d due first? label list:l", .min = 1, .max = 1, .help =
    \\Add a card
    \\
    \\Usage:
    \\  boardie card add <title> [flags]
    \\
    \\Examples:
    \\  boardie card add "Fix login" --list Doing
    \\  boardie card add "Fix login" --list Doing --board Website --description - < notes.md
    \\
    \\Flags:
    \\      --after string         put it right after this card
    \\  -a, --assign string        who gets it: somebody on the board, one of your agents or scripts, or me
    \\  -b, --board string         the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -d, --description string   Markdown, or - to read it from the input
    \\      --due string           the day it is due, such as 2027-01-15
    \\      --first[=true|false]   put it first
    \\  -h, --help[=true|false]    help for add
    \\      --label stringArray    a label, such as bug or milestone:beta; repeat for more
    \\  -l, --list string          the list, by name or ID
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card archive", .flags = "board:b", .min = 1, .max = 1, .help =
    \\Put a card in the archive
    \\
    \\Usage:
    \\  boardie card archive <card> [flags]
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for archive
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card assigned", .flags = "person?", .help =
    \\Show the cards that are assigned to you, on all boards
    \\
    \\Usage:
    \\  boardie card assigned [flags]
    \\
    \\Examples:
    \\  boardie card assigned
    \\  boardie card assigned --person
    \\
    \\Flags:
    \\  -h, --help[=true|false]     help for assigned
    \\      --person[=true|false]   for an agent or script: the cards of whoever connected it, and cards with a due date that nobody has
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete an archived card for good
    \\
    \\Usage:
    \\  boardie card delete <card> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card edit", .flags = "add-label assign:a board:b description:d due remove-label replace title with", .min = 1, .max = 1, .help =
    \\Change a card's title, description, assignee, due date, or labels
    \\
    \\Usage:
    \\  boardie card edit <card> [flags]
    \\
    \\Examples:
    \\  boardie card edit "Fix login" --title "Fix login on Safari"
    \\  boardie card edit WEB-42 --assign Linda
    \\  boardie card edit WEB-42 --due 2027-01-15
    \\  boardie card edit WEB-42 --add-label milestone:beta --remove-label bug
    \\  boardie card edit "Fix login" --replace "on Safari" --with "on Safari 26"
    \\
    \\Flags:
    \\      --add-label stringArray      a label, such as bug or milestone:beta, which replaces another milestone; repeat for more
    \\  -a, --assign string              who gets it: somebody on the board, one of your agents or scripts, or me; empty is nobody
    \\  -b, --board string               the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -d, --description string         Markdown that replaces the description, or - to read it from the input
    \\      --due string                 the day it is due, such as 2027-01-15; empty is none
    \\  -h, --help[=true|false]          help for edit
    \\      --remove-label stringArray   a label to take off, where the name is enough; repeat for more
    \\      --replace string             exact text that is in the description once, to change only that
    \\      --title string               the new title
    \\      --with string                what to put in place of --replace; empty takes it out
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card find", .flags = "all-labels? archived? board:b due label person", .min = 0, .max = 1, .help =
    \\Find cards by words in their title, description, comments, or checklists, and by label, person, or due date
    \\
    \\Usage:
    \\  boardie card find [text] [flags]
    \\
    \\Examples:
    \\  boardie card find "login safari"
    \\  boardie card find export --label bug --person me
    \\  boardie card find --due late
    \\
    \\Flags:
    \\      --all-labels[=true|false]   a card needs all of the labels, not any of them
    \\      --archived[=true|false]     only cards in the archive
    \\  -b, --board string              the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\      --due stringArray           cards that are late or soon; repeat for both
    \\  -h, --help[=true|false]         help for find
    \\      --label stringArray         cards with this label, such as bug or milestone:beta; repeat for more
    \\      --person stringArray        cards of this person or agent, by name; me is you, nobody is for cards without anybody; repeat for more
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card move", .flags = "after board:b comment:c first? list:l to", .min = 1, .max = 65535, .help =
    \\Move cards to a list, or within their list; they go last without --first or --after
    \\
    \\Usage:
    \\  boardie card move <card>... [flags]
    \\
    \\Examples:
    \\  boardie card move "Fix login" --list Done
    \\  boardie card move WEB-42 WEB-43 --list Done --comment "Released."
    \\  boardie card move WEB-42 --to HOME --list "To do"
    \\
    \\Flags:
    \\      --after string         put it right after this card
    \\  -b, --board string         the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -c, --comment string       also add this comment to each card; Markdown, or - to read it from the input
    \\      --first[=true|false]   put it first
    \\  -h, --help[=true|false]    help for move
    \\  -l, --list string          the list, by name or ID
    \\      --to string            another board to move to, by code, name, ID or link; the card gets a new code there
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card restore", .min = 1, .max = 1, .help =
    \\Bring a card back from the archive
    \\
    \\Usage:
    \\  boardie card restore <card> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for restore
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card show", .flags = "board:b", .min = 1, .max = 1, .help =
    \\Show everything on a card
    \\
    \\Usage:
    \\  boardie card show <card> [flags]
    \\
    \\Examples:
    \\  boardie card show "Fix login"
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for show
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "card working", .flags = "board:b for on stop?", .min = 1, .max = 1, .help =
    \\Show that you are working on a card, or that an answer is coming
    \\
    \\With --on card, an agent or script shows on the board that it works on a card that is assigned to
    \\it. That stays while it comments on the card and changes it, and ends after 5 minutes in which it
    \\did nothing there, or with --stop. Otherwise, whoever has the card open sees for 5 minutes that an
    \\answer is coming, until you comment on the card or change it.
    \\
    \\Usage:
    \\  boardie card working <card> [flags]
    \\
    \\Examples:
    \\  boardie card working WEB-42
    \\  boardie card working WEB-42 --on card --for 20m
    \\  boardie card working WEB-42 --on card --stop
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\      --for duration        how long to show it, up to 30m
    \\  -h, --help[=true|false]   help for working
    \\      --on string           what you are doing: card for working on it, thinking, or writing a comment or the description (default "thinking")
    \\      --stop[=true|false]   stop showing it, or everything without --on
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "checklist", .group = true, .help =
    \\Add, rename and delete the checklists on a card
    \\
    \\Usage:
    \\  boardie checklist [flags]
    \\  boardie checklist [command]
    \\
    \\Available Commands:
    \\  add         Add a checklist to a card
    \\  delete      Delete a checklist for good
    \\  rename      Rename a checklist
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for checklist
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie checklist [command] --help" for more information about a command.
    },
    .{ .path = "checklist add", .flags = "board:b item", .min = 2, .max = 2, .help =
    \\Add a checklist to a card
    \\
    \\Usage:
    \\  boardie checklist add <card> <name> [flags]
    \\
    \\Examples:
    \\  boardie checklist add "Fix login" Steps --item Reproduce --item Fix
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for add
    \\      --item stringArray    an item to start with; repeat for more
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "checklist delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete a checklist for good
    \\
    \\Usage:
    \\  boardie checklist delete <checklist-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "checklist rename", .min = 2, .max = 2, .help =
    \\Rename a checklist
    \\
    \\Usage:
    \\  boardie checklist rename <checklist-id> <name> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for rename
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "comment", .group = true, .help =
    \\Add, change and delete comments on a card
    \\
    \\Usage:
    \\  boardie comment [flags]
    \\  boardie comment [command]
    \\
    \\Available Commands:
    \\  add         Comment on a card; the text is Markdown, or - to read it from the input
    \\  delete      Delete a comment for good
    \\  edit        Change a comment
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for comment
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie comment [command] --help" for more information about a command.
    },
    .{ .path = "comment add", .flags = "board:b", .min = 2, .max = 2, .help =
    \\Comment on a card; the text is Markdown, or - to read it from the input
    \\
    \\Usage:
    \\  boardie comment add <card> <text> [flags]
    \\
    \\Examples:
    \\  boardie comment add "Fix login" "It only happens on Safari."
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for add
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "comment delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete a comment for good
    \\
    \\Usage:
    \\  boardie comment delete <comment-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "comment edit", .min = 2, .max = 2, .help =
    \\Change a comment
    \\
    \\Usage:
    \\  boardie comment edit <comment-id> <text> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for edit
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "completion", .group = true, .help =
    \\Print the script that completes commands in your shell
    \\
    \\Usage:
    \\  boardie completion [command]
    \\
    \\Available Commands:
    \\  bash        Print the script for bash
    \\  fish        Print the script for fish
    \\  powershell  Print the script for PowerShell
    \\  zsh         Print the script for zsh
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for completion
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie completion [command] --help" for more information about a command.
    },
    .{ .path = "completion bash", .flags = "no-descriptions?", .help =
    \\Print the script for bash
    \\
    \\Homebrew already sets it up. Otherwise, put this in ~/.bashrc:
    \\
    \\  source <(boardie completion bash)
    \\
    \\Usage:
    \\  boardie completion bash [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]              help for bash
    \\      --no-descriptions[=true|false]   complete without descriptions
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "completion fish", .flags = "no-descriptions?", .help =
    \\Print the script for fish
    \\
    \\Homebrew already sets it up. Otherwise, put this in ~/.config/fish/config.fish:
    \\
    \\  boardie completion fish | source
    \\
    \\Usage:
    \\  boardie completion fish [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]              help for fish
    \\      --no-descriptions[=true|false]   complete without descriptions
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "completion powershell", .flags = "no-descriptions?", .help =
    \\Print the script for PowerShell
    \\
    \\Homebrew already sets it up. Otherwise, put this in your profile, whose name is in $PROFILE:
    \\
    \\  boardie completion powershell | Out-String | Invoke-Expression
    \\
    \\Usage:
    \\  boardie completion powershell [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]              help for powershell
    \\      --no-descriptions[=true|false]   complete without descriptions
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "completion zsh", .flags = "no-descriptions?", .help =
    \\Print the script for zsh
    \\
    \\Homebrew already sets it up. Otherwise, put this in ~/.zshrc, after compinit:
    \\
    \\  source <(boardie completion zsh)
    \\
    \\Usage:
    \\  boardie completion zsh [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]              help for zsh
    \\      --no-descriptions[=true|false]   complete without descriptions
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "file", .group = true, .help =
    \\Attach, save and delete files on a card
    \\
    \\Usage:
    \\  boardie file [flags]
    \\  boardie file [command]
    \\
    \\Available Commands:
    \\  add         Attach a file to a card
    \\  delete      Delete a file for good
    \\  get         Save an attached file here, under its own name
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for file
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie file [command] --help" for more information about a command.
    },
    .{ .path = "file add", .flags = "board:b", .min = 2, .max = 2, .help =
    \\Attach a file to a card
    \\
    \\Usage:
    \\  boardie file add <card> <path> [flags]
    \\
    \\Examples:
    \\  boardie file add "Fix login" screenshot.png
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for add
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "file delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete a file for good
    \\
    \\Usage:
    \\  boardie file delete <file-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "file get", .flags = "output:o", .min = 1, .max = 1, .help =
    \\Save an attached file here, under its own name
    \\
    \\Usage:
    \\  boardie file get <file-id> [flags]
    \\
    \\Examples:
    \\  boardie file get 0198c0de-0000-7000-8000-000000000000 --output copy.png
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for get
    \\  -o, --output string       where to save it, or - to print it
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "history", .group = true, .help =
    \\Show what happened to a card, and bring back earlier descriptions
    \\
    \\Usage:
    \\  boardie history [flags]
    \\  boardie history [command]
    \\
    \\Available Commands:
    \\  list        Show what happened to a card, newest first, 50 at a time
    \\  restore     Bring back the description from before a change
    \\  show        Show the description from before a change; the last 100 are kept
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for history
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie history [command] --help" for more information about a command.
    },
    .{ .path = "history list", .flags = "before board:b", .min = 1, .max = 1, .help =
    \\Show what happened to a card, newest first, 50 at a time
    \\
    \\Usage:
    \\  boardie history list <card> [flags]
    \\
    \\Flags:
    \\      --before string       only what is older than this entry, by ID
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for list
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "history restore", .min = 1, .max = 1, .help =
    \\Bring back the description from before a change
    \\
    \\Usage:
    \\  boardie history restore <entry-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for restore
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "history show", .min = 1, .max = 1, .help =
    \\Show the description from before a change; the last 100 are kept
    \\
    \\Usage:
    \\  boardie history show <entry-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for show
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "item", .group = true, .help =
    \\Add, tick, change and delete checklist items
    \\
    \\Usage:
    \\  boardie item [flags]
    \\  boardie item [command]
    \\
    \\Available Commands:
    \\  add         Add an item to a checklist
    \\  check       Tick an item
    \\  delete      Delete a item for good
    \\  edit        Change the text of an item
    \\  uncheck     Untick an item
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for item
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie item [command] --help" for more information about a command.
    },
    .{ .path = "item add", .min = 2, .max = 2, .help =
    \\Add an item to a checklist
    \\
    \\Usage:
    \\  boardie item add <checklist-id> <text> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for add
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "item check", .min = 1, .max = 1, .help =
    \\Tick an item
    \\
    \\Usage:
    \\  boardie item check <item-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for check
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "item delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete a item for good
    \\
    \\Usage:
    \\  boardie item delete <item-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "item edit", .min = 2, .max = 2, .help =
    \\Change the text of an item
    \\
    \\Usage:
    \\  boardie item edit <item-id> <text> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for edit
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "item uncheck", .min = 1, .max = 1, .help =
    \\Untick an item
    \\
    \\Usage:
    \\  boardie item uncheck <item-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for uncheck
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "label", .group = true, .help =
    \\List and change the labels on a board
    \\
    \\Usage:
    \\  boardie label [flags]
    \\  boardie label [command]
    \\
    \\Available Commands:
    \\  edit        Change the name or color of a label, or the name of a value, on every card
    \\  list        List the labels on the cards of a board
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for label
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie label [command] --help" for more information about a command.
    },
    .{ .path = "label edit", .flags = "board:b color name", .min = 1, .max = 1, .help =
    \\Change the name or color of a label, or the name of a value, on every card
    \\
    \\Usage:
    \\  boardie label edit <label> [flags]
    \\
    \\Examples:
    \\  boardie label edit bug --color red --board Website
    \\  boardie label edit milestone --name release
    \\  boardie label edit milestone:beta --name 1.0
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD)
    \\      --color string        red, orange, yellow, green, teal, blue, violet, pink, or gray
    \\  -h, --help[=true|false]   help for edit
    \\      --name string         the new name; for a label with a value, the new name of the value
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "label list", .max = 1, .help =
    \\List the labels on the cards of a board
    \\
    \\Usage:
    \\  boardie label list [board] [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for list
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "link", .group = true, .help =
    \\Add and delete the links on a card
    \\
    \\Usage:
    \\  boardie link [flags]
    \\  boardie link [command]
    \\
    \\Available Commands:
    \\  add         Add a link to a card, such as a pull request or a discussion with an agent
    \\  delete      Delete a link for good
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for link
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie link [command] --help" for more information about a command.
    },
    .{ .path = "link add", .flags = "board:b name:n", .min = 2, .max = 2, .help =
    \\Add a link to a card, such as a pull request or a discussion with an agent
    \\
    \\Usage:
    \\  boardie link add <card> <address> [flags]
    \\
    \\Examples:
    \\  boardie link add "Fix login" https://github.com/example/website/pull/12
    \\  boardie link add WEB-42 codex://threads/0198c0de-0000-7000-8000-000000000000 --name "Fixing the login"
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for add
    \\  -n, --name string         what people read; without it, the title of the page
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "link delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete a link for good
    \\
    \\Usage:
    \\  boardie link delete <link-id> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list", .group = true, .help =
    \\Add, move and change the lists on a board
    \\
    \\Usage:
    \\  boardie list [flags]
    \\  boardie list [command]
    \\
    \\Available Commands:
    \\  add         Add a list to a board
    \\  archive     Put a list in the archive
    \\  delete      Delete an archived list for good
    \\  edit        Change a list's name, color, card limit, how many cards show, or whether they are done
    \\  move        Move a list on its board; without a flag it goes last
    \\  restore     Bring a list back from the archive
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for list
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie list [command] --help" for more information about a command.
    },
    .{ .path = "list add", .flags = "after board:b color done? first? limit show-last", .min = 1, .max = 1, .help =
    \\Add a list to a board
    \\
    \\Usage:
    \\  boardie list add <name> [flags]
    \\
    \\Examples:
    \\  boardie list add Review --board Website --after Doing
    \\
    \\Flags:
    \\      --after string         put it right after this list
    \\  -b, --board string         the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\      --color string         sky, lime, amber, rose, lilac or none
    \\      --done[=true|false]    the cards in it are done, so nobody still has to do them
    \\      --first[=true|false]   put it first
    \\  -h, --help[=true|false]    help for add
    \\      --limit string         how many cards it should hold at most
    \\      --show-last string     show only the last cards, such as 20, or 7d for those of the last 7 days; 0 for all
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list archive", .flags = "board:b", .min = 1, .max = 1, .help =
    \\Put a list in the archive
    \\
    \\Usage:
    \\  boardie list archive <list> [flags]
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\  -h, --help[=true|false]   help for archive
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list delete", .flags = "yes:y?", .min = 1, .max = 1, .help =
    \\Delete an archived list for good
    \\
    \\Usage:
    \\  boardie list delete <list> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list edit", .flags = "board:b color done? limit name show-last", .min = 1, .max = 1, .help =
    \\Change a list's name, color, card limit, how many cards show, or whether they are done
    \\
    \\Usage:
    \\  boardie list edit <list> [flags]
    \\
    \\Examples:
    \\  boardie list edit Doing --limit 3
    \\  boardie list edit Done --show-last 7d
    \\  boardie list edit Shipped --done
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\      --color string        sky, lime, amber, rose, lilac or none
    \\      --done[=true|false]   the cards in it are done, so nobody still has to do them; --done=false for not
    \\  -h, --help[=true|false]   help for edit
    \\      --limit string        how many cards it should hold at most; 0 for no limit
    \\      --name string         the new name
    \\      --show-last string    show only the last cards, such as 20, or 7d for those of the last 7 days; 0 for all
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list move", .flags = "after board:b first?", .min = 1, .max = 1, .help =
    \\Move a list on its board; without a flag it goes last
    \\
    \\Usage:
    \\  boardie list move <list> [flags]
    \\
    \\Examples:
    \\  boardie list move Review --after Doing
    \\
    \\Flags:
    \\      --after string         put it right after this list
    \\  -b, --board string         the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)
    \\      --first[=true|false]   put it first
    \\  -h, --help[=true|false]    help for move
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "list restore", .min = 1, .max = 1, .help =
    \\Bring a list back from the archive
    \\
    \\Usage:
    \\  boardie list restore <list> [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for restore
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "login", .flags = "name read-only? with-key?", .max = 1, .help =
    \\Sign in, by approving it in your browser
    \\
    \\Usage:
    \\  boardie login [address] [flags]
    \\
    \\Examples:
    \\  boardie login https://boardie.example.com
    \\  boardie login --name "Backup script"
    \\  boardie login --read-only
    \\  boardie login --with-key < key.txt
    \\
    \\Flags:
    \\  -h, --help[=true|false]        help for login
    \\      --name string              shown next to every change; you can still change it in the browser (default "Boardie CLI")
    \\      --read-only[=true|false]   ask for access that can't change anything; the owner decides in the browser
    \\      --with-key[=true|false]    read a key from the input instead of opening a browser
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "logout", .help =
    \\Sign out on this computer
    \\
    \\Usage:
    \\  boardie logout [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for logout
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "status", .help =
    \\Show where you are signed in, and for whom
    \\
    \\Usage:
    \\  boardie status [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for status
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "view", .group = true, .help =
    \\List, add and change the views of a board, which are filters with a name
    \\
    \\Usage:
    \\  boardie view [flags]
    \\  boardie view [command]
    \\
    \\Available Commands:
    \\  add         Save a filter of a board as a view, for everyone on it
    \\  delete      Delete a view, but not its cards
    \\  edit        Change a view's name, filter, or place
    \\  list        List the views of a board
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for view
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    \\
    \\Use "boardie view [command] --help" for more information about a command.
    },
    .{ .path = "view add", .flags = "all-labels? board:b due label person text", .min = 1, .max = 1, .help =
    \\Save a filter of a board as a view, for everyone on it
    \\
    \\Usage:
    \\  boardie view add <name> [flags]
    \\
    \\Examples:
    \\  boardie view add Beta --label milestone:beta --board Website
    \\  boardie view add "My week" --person me --due late --due soon
    \\
    \\Flags:
    \\      --all-labels[=true|false]   a card needs all of the labels, not any of them
    \\  -b, --board string              the board, by code, name, ID or link (default: BOARDIE_BOARD)
    \\      --due stringArray           cards that are late or soon; repeat for both
    \\  -h, --help[=true|false]         help for add
    \\      --label stringArray         cards with this label, such as bug or milestone:beta; repeat for more
    \\      --person stringArray        cards of this person or agent, by name; me is whoever looks, nobody is for cards without anybody; repeat for more
    \\      --text string               cards with all of these words, such as "login safari"
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "view delete", .flags = "board:b yes:y?", .min = 1, .max = 1, .help =
    \\Delete a view, but not its cards
    \\
    \\Usage:
    \\  boardie view delete <view> [flags]
    \\
    \\Flags:
    \\  -b, --board string        the board, by code, name, ID or link (default: BOARDIE_BOARD)
    \\  -h, --help[=true|false]   help for delete
    \\  -y, --yes[=true|false]    don't ask first
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "view edit", .flags = "after all-labels? board:b due first? label name person text", .min = 1, .max = 1, .help =
    \\Change a view's name, filter, or place
    \\
    \\Usage:
    \\  boardie view edit <view> [flags]
    \\
    \\Examples:
    \\  boardie view edit Beta --name "Public beta" --board Website
    \\  boardie view edit Beta --label milestone:beta --label bug --person ""
    \\
    \\Flags:
    \\      --after string              put it after this view
    \\      --all-labels[=true|false]   a card needs all of the labels, not any of them
    \\  -b, --board string              the board, by code, name, ID or link (default: BOARDIE_BOARD)
    \\      --due stringArray           late or soon, in place of what it had; empty is neither; repeat for both
    \\      --first[=true|false]        put it first
    \\  -h, --help[=true|false]         help for edit
    \\      --label stringArray         a label, in place of those it had; empty is none; repeat for more
    \\      --name string               the new name
    \\      --person stringArray        a person or agent, in place of those it had; empty is none; repeat for more
    \\      --text string               words to find, in place of those it had; empty is none
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "view list", .max = 1, .help =
    \\List the views of a board
    \\
    \\Usage:
    \\  boardie view list [board] [flags]
    \\
    \\Flags:
    \\  -h, --help[=true|false]   help for list
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
    .{ .path = "watch", .flags = "by into once? only out-of quiet remember since", .max = 1, .help =
    \\Show what changes on a board, or on all boards, as it happens. It keeps running,
    \\and connects again by itself when the connection is lost.
    \\
    \\--into shows a card that is added to a list, moved there from another one, or
    \\restored there. --out-of shows a card that is moved to another list or archived.
    \\A list that is archived or restored with its cards doesn't count. --only, --into,
    \\and --out-of add up: a change is shown when one of them fits. --by applies to all.
    \\
    \\--quiet waits until nothing happened for that many seconds, then shows everything
    \\as one result. More changes to the same cards make it wait longer. A card that was
    \\moved away and back, or only passed through a list, is left out of --into and
    \\--out-of, so use it to skip moves that somebody corrects right away. It also waits
    \\while a person is still writing on one of those cards. 10 seconds is often enough for
    \\comments, and 15 for the rest.
    \\
    \\Every change has a number, which comes first on its line, and is "seq" with
    \\--json. Give the last one you saw to --since to continue after it. Without
    \\--since, only new changes are shown. The "seq" in the answer of
    \\"boardie board show --json" is a place to start from, too.
    \\
    \\--remember keeps that number in a file instead, so the same command continues
    \\where it stopped. The first time, it starts with new changes. To start somewhere
    \\else, write a number in the file. Use another file for each thing you watch. The
    \\number is saved when a change is shown. To get a change again when you were stopped
    \\before you dealt with it, use --since, and keep the number yourself.
    \\
    \\Changes are kept for 7 days. When some that you haven't seen are gone, a line of
    \\the type "reset" says so. Look at the board again, and continue from its number.
    \\It is shown whatever the filters say, and --once stops after it.
    \\
    \\--json prints one JSON object per line: the event, as the API sends it. With
    \\--quiet it is {"type":"changes","seq":812,"events":[...]}, with those in "events".
    \\
    \\Exit codes are those of "boardie --help": 3 when the board or a list is gone, and
    \\4 when you have to sign in.
    \\
    \\Usage:
    \\  boardie watch [board] [flags]
    \\
    \\Examples:
    \\  boardie watch Website
    \\  boardie watch Website --only comments --by people --json
    \\  boardie watch Website --only comment.created --by people --once --json --since 812
    \\  boardie watch Website --into "To do" --out-of Blocked --quiet 15 --once --json --remember website.seq
    \\
    \\Flags:
    \\      --by string            only changes made by people, or by agents (which includes scripts)
    \\  -h, --help[=true|false]    help for watch
    \\      --into stringArray     cards that come into this list; can be repeated
    \\      --once[=true|false]    stop after the first change, or the first result with --quiet
    \\      --only strings         only changes to these, separated by commas: boards, lists, cards, links, checklists, comments, files, or a type such as comment.created
    \\      --out-of stringArray   cards that leave this list; can be repeated
    \\      --quiet int            wait until it was quiet for this many seconds, then show everything as one result
    \\      --remember string      keep the number of the last change in this file, and continue from it
    \\      --since int            start with what happened after the change with this number
    \\
    \\Global Flags:
    \\      --json[=true|false]   print the API's answer as JSON
    },
};
