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
version=0.7.2
system=$(uname -s | tr A-Z a-z)_$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
mkdir -p ~/.local/bin
curl -fL "https://github.com/ubermuda/boardie/releases/download/v$version/boardie-cli_${version}_$system.tar.gz" | tar -xz -C ~/.local/bin boardie
boardie --version
```

On Windows, take the zip from the [releases](https://github.com/ubermuda/boardie/releases)
and put `boardie.exe` in a folder on your `PATH`. The same page has `checksums.txt`.

To build it from the source code instead, use `just install-cli`, which needs Docker,
or `go build -o ~/.local/bin/boardie ./cmd/cli`. The result is one program with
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

## Use

```sh
boardie board add Website --code WEB --list "To do" --list Doing --list Done
boardie board show Website
boardie board show Website --list "To do" --with descriptions,comments
boardie card find "login safari"
boardie card add "Fix login" --list Doing --board Website
boardie card add "Fix login" --list Doing --description - < notes.md
boardie card move "Fix login" --list Done
boardie card move WEB-42 WEB-43 --list Done --comment "Released."
boardie card edit WEB-42 --replace "on Safari" --with "on Safari 26"
boardie checklist add "Fix login" Steps --item Reproduce --item Fix
boardie comment add "Fix login" "It only happens on Safari."
boardie file add "Fix login" screenshot.png
boardie card show WEB-42
boardie card archive "Fix login"
boardie card delete "Fix login" --yes
```

`boardie --help` lists everything, and every command has its own `--help`.

- Boards, lists, and cards can be given by name, ID, or link, and boards and cards also
  by code, such as `WEB` and `WEB-42`. A name that fits more than one is an error, which
  lists what to use instead.
- Several cards that are moved at once keep the order you give them in. If one can't be
  moved, none is.
- `--replace` changes one piece of a description, and fails when that text isn't there
  exactly once. So it never undoes what someone else changed in the meantime.
- `card find` looks for all the words in titles, descriptions, comments, and checklists,
  and shows at most 25 cards. It leaves out the archive.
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

# stop after the first one, so that an agent can react to it
boardie watch Website --only comments --by people --once --json
```

Without a board, it watches all of them. `--only` takes `boards`, `lists`, `cards`,
`checklists`, `comments`, and `files`, and more than one with commas in between. `--by`
takes `people` or `agents`, which includes scripts.

It keeps running, and connects again by itself after Boardie was down or the computer
slept. Nothing that happened in between is missed. It only stops for good when the board
is gone or the key no longer works, with the exit codes above.

Every change has a number: the first thing on its line, or `seq` with `--json`. To
continue where you stopped, give the last one you saw:

```sh
boardie watch Website --only comments --by people --once --json --since 812
```

An agent that waits for comments runs this again after each one, with the `seq` it got
last. For the first time, `boardie board show Website --json` has a `seq` to start from.

Changes are kept for 7 days. If some of those after `--since` are gone, the first line is
`{"type":"reset","seq":1650}`, whatever the filters say, and `--once` stops after it. Look
at the board again for what you missed, and continue from that number.

With `--json`, each line is an event as the [API](agents.md) sends it. In it are `type`,
such as `comment.created`, `comment.updated`, or `comment.deleted`, `actor`, the `code` and
`title` of the card, and the new values in `changes`, such as the whole comment.
Messages about the connection go to the error output.
