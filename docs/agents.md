# Agents and scripts

On each board, agents and scripts can do what you can do there, including deleting, unless
you make them [read-only](#read-only-access). Only sharing, settings, and managing agents
and scripts need you. What they do is marked with a robot in a card's history.

Your agents and scripts are yours: other people don't see them in Settings, and on a board
that you share they read "Codex for Linda". Two people can each have one with the same name.

## Read-only access

An agent or script with read-only access sees everything on your boards and can't change
anything. That fits one that only reports, or waits for changes with
[`boardie watch`](cli.md#watch-for-changes).

You choose it when you approve an agent or create a key. To change it later, click the
access under its name in Settings. It works right away, without connecting again.

An agent can ask for it: `boardie login --read-only` does, and so does an MCP client that
asks for the OAuth scope `read`. You still decide on the page that opens.

It limits what an agent can do with its own key or approval. If you turned off sign-in on
your local network, any program on that network can also open the app and say that it is
you, as long as you have no password.

## Pausing one

Pause an agent or script in Settings, under "Agents and scripts", when it should stop for
now. It is refused everywhere at once, also where it was following changes, and is told
so. It keeps its name, key, and access, so *Resume* is all it takes to go
on. A `boardie watch` that is still running then continues by itself. No agent can pause or
resume one.

A new password doesn't stop agents and scripts, because they don't use it. When you change
it, you can tick the ones to pause with it. With a link for a forgotten password you can
pause all of them. Do that when someone else may have gotten in, look at the list in
Settings, disconnect what you don't know, and resume the rest.

As with read-only access, pausing stops a key or approval, not a program. Where sign-in is
off on your local network, a program there can still say that it is you, unless you have a
password.

## Icons

Boardie picks an icon for the apps it knows when they connect. To change it, click the
round face of the agent in Settings.

## Agents, through MCP

Settings, under "Agents and scripts", shows what to run for your agent, with your
own address filled in. The address is `BOARDIE_URL` followed by `/mcp`. Your
browser opens to approve the agent, and disconnecting it in Settings ends its
access at once.

### Claude Code

```sh
claude mcp add --transport http --scope user boardie https://boardie.example.com/mcp
claude mcp login boardie
```

### Codex

```sh
codex mcp add boardie --url https://boardie.example.com/mcp
```

### Gemini CLI

```sh
gemini mcp add --transport http --scope user boardie https://boardie.example.com/mcp
```

Then type this inside Gemini:

```
/mcp auth boardie
```

### Grok Build (was Cursor)

In `~/.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "boardie": {
      "url": "https://boardie.example.com/mcp"
    }
  }
}
```

### OpenCode

```sh
opencode mcp add boardie --url https://boardie.example.com/mcp
opencode mcp auth boardie
```

### Pi

Needs Pi 0.99 or newer.

```sh
pi mcp add boardie --url https://boardie.example.com/mcp
pi mcp login boardie
```

### VS Code (Copilot)

In `~/.copilot/mcp-config.json`:

```json
{
  "mcpServers": {
    "boardie": {
      "type": "http",
      "url": "https://boardie.example.com/mcp",
      "tools": [
        "*"
      ]
    }
  }
}
```

### Any other agent

Tell it this:

```
Read https://boardie.example.com/agents.md and connect to my Boardie.
```

Or add the address as a remote MCP server (streamable HTTP). If the agent can't open
a browser, create a key in Settings and send it as `Authorization: Bearer <key>`.

An agent that runs elsewhere, such as Claude on the web, has to be able to reach
the address from the internet over HTTPS.

## Agents that work in a shell

They can use the [command line](cli.md) instead of MCP. `/agents.md` in the app tells
any agent what this app is and how to connect, and needs no sign-in. With
[`boardie watch`](cli.md#watch-for-changes), an agent can wait until you comment, tick a
checklist item, or move a card to a list, and react soon after. Agents know this and may
offer it. It needs an app that keeps running on your computer. How long it waits for you to
finish is a number in that command, so ask your agent to change it if it is too slow.

While an agent works on a card that is assigned to it, its face on the board has a ring. Agents are
told to say when they start and when they stop, and the ring goes away by itself after 5 minutes
in which the agent did nothing on that card, or up to 30 if it asks for more.

An open card shows when an agent is thinking about an answer, as it shows when a person is
writing. Agents are told to say so before any comment, also a quick one.

When a card needs several things from you, agents are told to add a checklist that you can
tick, instead of a comment. When a card waits for you, they are told to assign it to you, and
you find it under "For you".

Agents are also told to leave a link to their discussion on the card they work on. One in Claude
Code has an address on the web or with Remote Control, and one in Codex opens in the ChatGPT app.

There is also a [small skill](../skills/boardie/SKILL.md) for the command line. The
commands below get the newest one. Settings and `/agents.md` have the address of the
one for your version.

For Claude Code, save the skill like this:

```sh
mkdir -p ~/.claude/skills/boardie
curl -fsS https://raw.githubusercontent.com/ubermuda/boardie/main/skills/boardie/SKILL.md -o ~/.claude/skills/boardie/SKILL.md
```

For VS Code:

```sh
mkdir -p ~/.copilot/skills/boardie
curl -fsS https://raw.githubusercontent.com/ubermuda/boardie/main/skills/boardie/SKILL.md -o ~/.copilot/skills/boardie/SKILL.md
```

Codex, Gemini CLI, Grok Build, OpenCode, and Pi all read this folder:

```sh
mkdir -p ~/.agents/skills/boardie
curl -fsS https://raw.githubusercontent.com/ubermuda/boardie/main/skills/boardie/SKILL.md -o ~/.agents/skills/boardie/SKILL.md
```

## Scripts, through the API

The reference is at `/api` in the app. It also describes the live stream of changes.

```sh
curl https://boardie.example.com/api/v1/boards -H "Authorization: Bearer $KEY"
curl https://boardie.example.com/api/v1/cards/HOME-42 -H "Authorization: Bearer $KEY"
```

Change several cards in one request with `PATCH /cards`. Either everything is saved or
nothing. A change can edit a card, move it, comment on it, or do all three:

```sh
curl -X PATCH https://boardie.example.com/api/v1/cards -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
  -d '{"cards": [{"cardId": "HOME-42", "listId": "Done", "comment": "Released."}, {"cardId": "HOME-43", "listId": "Done"}]}'
```

A board or card can be given by its code, such as `HOME` or `HOME-42`, wherever its ID
goes, and the list that a card moves to by its name. Keep the ID in a script that has to
last, because codes and names can be changed.

To move cards to another board, give its `boardId` next to the `listId`. Nothing in the app does
this yet, but an agent can, if it may change both boards. So two boards can become one:

- Each card gets the next number on its new board. Its old code and links still lead to it, as long
  as the old board isn't deleted. Archive that board when it is empty.
- Comments, files, and history come along, and everyone on the new board can read them. An
  assignee who isn't on that board is taken off the card.
- Archived cards don't move. Restore them first.
