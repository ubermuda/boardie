# The command line

`boardie` does from a shell what you can do on your boards in the app. It is for
scripts and for agents that work in a shell, and it only calls the [API](agents.md).

## Install

With [Homebrew](https://brew.sh), on macOS and Linux:

```sh
brew install ubermuda/tap/boardie
```

`brew upgrade boardie` updates it. A new release is there within a few hours.

Without Homebrew, this puts it in `~/.local/bin`, which has to be on your `PATH`:

```sh
version=0.25.0
system=$(uname -s | tr A-Z a-z)_$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
mkdir -p ~/.local/bin
curl -fL "https://github.com/ubermuda/boardie/releases/download/v$version/boardie-cli_${version}_$system.tar.gz" | tar -xz -C ~/.local/bin boardie
boardie --version
```

On Windows, take the zip from the [releases](https://github.com/ubermuda/boardie/releases)
and put `boardie.exe` in a folder on your `PATH`. The same page has `checksums.txt`.

### Complete commands with Tab

Homebrew sets this up. Otherwise, put one of these in the file that your shell reads when it starts:

```sh
source <(boardie completion bash)     # ~/.bashrc
source <(boardie completion zsh)      # ~/.zshrc, after compinit
boardie completion fish | source      # ~/.config/fish/config.fish
```

In PowerShell: `boardie completion powershell | Out-String | Invoke-Expression`.

### Check the signature

Downloads of versions after 0.13.0 are signed by GitHub. The signature shows that a file was
built from this repository's code and not changed since. To check it before you unpack it, use
the [GitHub command line](https://cli.github.com), signed in with any account. With `version`
and `system` from above:

```sh
file=boardie-cli_${version}_$system.tar.gz
curl -fLO "https://github.com/ubermuda/boardie/releases/download/v$version/$file"
gh attestation verify "$file" --repo ubermuda/boardie
```

It fails when there is no valid signature.

### Build it yourself

Build it from source with `just install-cli` using Docker, Node, and just. With Zig 0.17.1
already installed, run `cd cli && zig build -Doptimize=safe` and copy the program
from `zig-out/bin` to a folder on your `PATH`. The result is one program with
nothing else to install. The server's program is called `boardie` too, but it normally
stays in its container.

## Sign in

```sh
boardie login https://boardie.example.com
```

Your browser opens, and you approve it there. On a computer without a browser, use
a key from Settings, "Agents and scripts":

```sh
boardie login https://boardie.example.com --with-key < key.txt
```

For a sign-in that can look at your boards and change nothing, add `--read-only`. The page
in your browser then starts with that choice. With a key, choose it when you create the key.

```sh
boardie login https://boardie.example.com --read-only
```

`boardie status` says whose boards you see and which access you have. A change that
isn't allowed fails with exit code 1. So does everything while you have
[paused](agents.md#pausing-one) it in Settings.

The sign-in is kept in `~/.config/boardie/login.json`, which only you can read.
`boardie logout` ends it. The name stays taken until you disconnect it in Settings,
so to sign in again under the same name, disconnect the old one first.

A script can set these instead, and then nothing is saved:

| Variable | |
|---|---|
| `BOARDIE_URL` | the address of the app |
| `BOARDIE_KEY` | a key |
| `BOARDIE_BOARD` | the board to use when there is no `--board` |

Everything done with one sign-in shows under one name. Give each agent its own
key in `BOARDIE_KEY` to tell them apart.

### Proxies, redirects, and your own certificates

- `HTTPS_PROXY`, `HTTP_PROXY`, and `NO_PROXY` work as in other programs, for proxies with an
  address that starts with `http://`. This computer itself is never asked through a proxy.
- When your Boardie's address sends from `http` to `https` on the same host, `boardie` follows.
  It never follows to another host or away from `https`, because your key would go there too.
- A certificate counts when this computer trusts who signed it. On a Mac, an authority of your
  own has to be in the System keychain, not only in yours. `SSL_CERT_FILE` and `SSL_CERT_DIR` name
  others: on Linux in place of the computer's own, and on macOS and Windows next to them.

## Use

```sh
boardie board add Website --code WEB --list "To do" --list Doing --list Done
boardie board show Website
boardie board show Website --list "To do" --with descriptions,comments
boardie card find "login safari"
boardie card find export --label bug --person Linda
boardie card find --person me --due late
boardie card add "Fix login" --list Doing --board Website
boardie card add "Fix login" --list Doing --description - < notes.md
boardie card move "Fix login" --list Done
boardie card move WEB-42 WEB-43 --list Done --comment "Released."
boardie card move WEB-42 --to HOME --list "To do"
boardie card edit WEB-42 --replace "on Safari" --with "on Safari 26"
boardie card edit WEB-42 --assign Linda
boardie card edit WEB-42 --due 2027-01-15
boardie card edit WEB-42 --add-label milestone:beta --remove-label bug
boardie label list Website
boardie label edit milestone:beta --name 1.0 --board Website
boardie view add Beta --label milestone:beta --board Website
boardie view list Website
boardie board show Website --view Beta
boardie card assigned
boardie list edit Done --show-last 7d
boardie checklist add "Fix login" Steps --item Reproduce --item Fix
boardie link add "Fix login" https://github.com/example/website/pull/12
boardie comment add "Fix login" "It only happens on Safari."
boardie file add "Fix login" screenshot.png
boardie card show WEB-42
boardie card working "Fix login"
boardie card working "Fix login" --on card --for 20m
boardie card archive "Fix login"
boardie card delete "Fix login" --yes
```

`boardie --help` lists everything, and every command has its own `--help`.

- Boards, lists, and cards can be given by name, ID, or link, and boards and cards also
  by code, such as `WEB` and `WEB-42`. A name that fits more than one is an error, which
  lists what to use instead. So is a link to another Boardie than the one you are signed
  in to.
- Several cards that are moved at once keep the order you give them in. If one can't be
  moved, none is.
- `--to` moves cards to another board, where they get a new code. The old one still leads to them,
  until the board it is from is deleted. Comments, files, and history come along, and an assignee
  who isn't on that board is taken off the card.
- `--replace` changes one piece of a description, and fails when that text isn't there
  exactly once. So it never undoes what someone else changed in the meantime.
- `--assign` takes a person on the board, one of your own agents or scripts, or `me`. An empty
  one, `--assign ""`, takes the card away from whoever has it. It works for `card add` too.
- `--due` takes a day, such as 2027-01-15. An empty one, `--due ""`, takes the date off.
- A label is a name, such as `bug`, or a name and a value, such as `milestone:beta`. A card has each
  name once, so `--add-label milestone:1.0` replaces `milestone:beta`. `card add` takes `--label`.
- `label edit` changes a name, a value, or the color of a name on every card of the board. A name that
  is taken is an error.
- A view is what a board is filtered by, saved under a name, and the same for everyone on the board.
  `view add` and `view edit` take `--label`, `--person`, and `--due`, each more than once, and `--text`. Any of a kind is
  enough, and `--all-labels` asks for all the labels. `--person me` is whoever looks at the view, and
  `--person nobody` is for cards without anybody. A link to a view works where a board is asked
  for, but means the whole board: use `board show --view`.
- `card assigned` shows the cards that this sign-in has, on all boards, with the last comment
  from somebody else. With `--person` it shows yours, as "For you" does in the app, with cards that
  have a due date and nobody to do them. Cards in
  lists that mean done are only counted.
- `--done` says that the cards in a list are done, for `list add` and `list edit`. `--done=false`
  takes that back.
- `--show-last` makes a list show only its last cards: `20` for that many, `7d` for those that
  came in during the last 7 days, and `0` for all. `board show` leaves out the older ones and
  says how many, unless you ask for the list with `--list`. `--json` always has all of them.
- `card working` shows whoever has the card open that you are busy with it, for 5 minutes or as
  long as `--for 20m` says, 30 minutes at most. It ends when you comment on the card or change
  it, or with `--stop`. It isn't saved. `watch` doesn't print it, and the API's live updates
  leave it out for the key that shows it, so check it in the app or with another key.
- `card working --on card` is for an agent or script that works on a card it has: its face on the
  board gets a ring. Comments and changes don't end it. It ends after 5 minutes in which it did nothing
  on the card, or what `--for` says, with `--stop`, and when somebody else gets the card.
- `card find` looks for all the words in titles, descriptions, comments, and checklists,
  and shows at most 25 cards. It says how many more are in the archive, and `--archived`
  shows those.
- Deleting is for good and asks first. Without a terminal to ask on, it needs `--yes`.
  Boards, lists, and cards have to be archived first.
- `--json` prints what the API answered.
- The exit code is 0 when it worked, 1 when it failed, 2 when the command was not
  right, 3 when nothing or more than one thing has that name or ID, and 4 when you
  are not signed in.

## Watch for changes

```sh
# everything that happens on a board, as it happens
boardie watch Website

# only comments written by people, one JSON object per line
boardie watch Website --only comments --by people --json

# cards that come into one list, or leave another
boardie watch Website --into "To do" --out-of Blocked

# ticked and changed checklist items
boardie watch Website --only item.updated

# stop after the next new comment, so that an agent can react to it
boardie watch Website --only comment.created --by people --once --json
```

Without a board, it watches all of them.

| Option | Shows |
|---|---|
| `--only` | changes to `boards`, `lists`, `cards`, `links`, `checklists`, `comments`, or `files`, or one exact type, such as `comment.created` |
| `--into` | a card that is added to this list, moved there from another one, or restored there |
| `--out-of` | a card that is moved from this list to another one, or archived |
| `--by` | only what `people` did, or `agents`, which includes scripts |

`--only` takes more than one with commas in between. `--into` and `--out-of` can be
repeated. These three add up: a change is shown when one of them fits. `--by` applies to
all of them. A list that is archived or restored with its cards doesn't count as cards
that leave or come in.

It keeps running, and connects again by itself after Boardie was down or the computer
slept. Nothing that happened in between is missed. It only stops for good when the board,
or a list given to `--into` or `--out-of`, is gone, or when the key no longer works, with
the exit codes above.

### Wait until it is quiet

Someone who adds a card often types its description next, or moves it again. `--quiet 15`
waits until nothing happened for 15 seconds, then shows everything as one result:

```sh
boardie watch Website --into "To do" --quiet 15 --once --json
```

The number is up to you: 10 is often enough for comments, and 15 for the rest.

- More changes to the same cards make it wait longer. Other changes on the board don't.
- It also waits while a person is still writing on one of those cards.
- `--into` and `--out-of` leave out moves that came to nothing: a card that was moved away
  and straight back, or that only passed through the list.
- With `--json`, the result is one line: `{"type":"changes","seq":812,"events":[…]}`.
- What happened while nothing was watching comes as one result too.

### Continue where it stopped

Every change has a number: the first thing on its line, or `seq` with `--json`.
`--remember` keeps the last one in a file, and the same command continues from there the
next time:

```sh
boardie watch Website --only comment.created --by people --once --json --remember ~/.website-comments
```

A script or agent runs this again after each result, and also gets what happened in between.
The first time, it starts with new changes. To start somewhere else, write a number in the
file. Use another file for each thing you watch.

The number is saved when a change is shown, not when it was dealt with. A script that is
stopped in between doesn't get that change again. If that matters, keep the number yourself:
save the `seq` of a result when you are done with it, and give it to `--since`:

```sh
boardie watch Website --only comment.created --by people --once --json --since 812
```

`boardie board show Website --json` has a `seq` to start from, too.

Changes are kept for 7 days. If some that you haven't seen are gone, you get the line
`{"type":"reset","seq":1650}`, whatever the filters say, and `--once` stops after it. Look
at the board again for what you missed, and continue from that number.

### What is in a change

With `--json`, each line is an event as the [API](agents.md) sends it. In it are `type`,
such as `comment.created`, `comment.updated`, or `comment.deleted`, `actor`, the `code` and
`title` of the card, and the new values in `changes`, such as the whole comment. A card
that moved to another list has the list it is in now in `listId`, and the one it came from
in `from`, with its `id` and `name`. One that went to another board is a change on both, and
the one on the board it left has no `listId`. Messages about the connection go to the error output.

### Without signing in

Where the board opens in your browser without signing in, `boardie watch` works without it
too, and gets in under the same rules. Say where the app is:

```sh
export BOARDIE_URL=http://localhost:8080
boardie watch Website
```

The other commands always need a sign-in, so that changes show under the right name.
