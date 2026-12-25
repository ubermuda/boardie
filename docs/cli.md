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
version=0.2.0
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
boardie card add "Fix login" --list Doing --board Website
boardie card add "Fix login" --list Doing --description - < notes.md
boardie card move "Fix login" --list Done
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
- Deleting is for good and asks first. Without a terminal to ask on, it needs `--yes`.
  Boards, lists, and cards have to be archived first.
- `--json` prints what the API answered.
- The exit code is 0 when it worked, 1 when it failed, 2 when the command was not
  right, 3 when nothing or more than one thing has that name or ID, and 4 when you
  are not signed in.
