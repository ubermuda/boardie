# Agents and scripts

Everything you can do on your boards, agents and scripts can do too, including
deleting. Only sign-in settings, looking for updates, and managing agents and scripts
need you. What they do is marked with a robot in a card's history.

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
[`boardie watch`](cli.md#watch-for-changes), an agent can wait for your comments, or
for a card that you move to a list, and react soon after. Agents know this and may offer
it. It needs an app that keeps running on your computer.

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
