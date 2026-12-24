# The command line

`kanban` does from a shell what you can do on your boards in the app. It suits
scripts, and agents that work in a shell. It only calls the [API](agents.md).

## Install

There is no download yet. This builds it with Docker, for the computer you run it
on, and puts it in `~/.local/bin`:

```sh
just install-cli
```

With Go instead: `go build -o ~/.local/bin/kanban ./cmd/cli`. It is one program
with nothing else to install. The server's program is called `kanban` too, but
that one normally stays in its container.

## Sign in

```sh
kanban login https://kanban.example.com
```

Your browser opens, and you approve it there. On a computer without a browser, use
a key from Settings, "Agents and scripts":

```sh
kanban login https://kanban.example.com --with-key < key.txt
```

The sign-in is kept in `~/.config/kanban/login.json`, which only you can read.
`kanban logout` ends it. The name stays taken until you disconnect it in Settings,
so to sign in again under the same name, disconnect the old one first.

A script can set these instead, and then nothing is saved:

| Variable | |
|---|---|
| `KANBAN_URL` | the address of the app |
| `KANBAN_KEY` | a key |
| `KANBAN_BOARD` | the board to use when there is no `--board` |

Everything done with one sign-in shows under one name. Give each agent its own
key in `KANBAN_KEY` to tell them apart.

## Use

```sh
kanban board add Website --list "To do" --list Doing --list Done
kanban board show Website
kanban card add "Fix login" --list Doing --board Website
kanban card add "Fix login" --list Doing --description - < notes.md
kanban card move "Fix login" --list Done
kanban checklist add "Fix login" Steps --item Reproduce --item Fix
kanban comment add "Fix login" "It only happens on Safari."
kanban file add "Fix login" screenshot.png
kanban card archive "Fix login"
kanban card delete "Fix login" --yes
```

`kanban --help` lists everything, and every command has its own `--help`.

- Boards, lists and cards can be given by name, ID or link. A name that fits more
  than one is an error, which lists the IDs.
- Deleting is for good and asks first. Without a terminal to ask on, it needs
  `--yes`. Boards, lists and cards have to be archived before.
- `--json` prints what the API answered.
- The exit code is 0 when it worked, 1 when it failed, 2 when the command was not
  right, 3 when nothing or more than one thing has that name or ID, and 4 when you
  are not signed in.
