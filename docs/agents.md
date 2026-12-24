# Agents and scripts

Everything you can do on your boards, agents and scripts can do too, including
deleting. Only sign-in settings, and managing agents and scripts, need you. What they
do is marked "Automated" in a card's history.

## Agents, through MCP

Settings, under "Agents and scripts", shows what to run for your agent, with your
own address filled in. The address is `KANBAN_URL` followed by `/mcp`. Your
browser opens to approve the agent, and disconnecting it in Settings ends its
access at once.

### Claude Code

```sh
claude mcp add --transport http --scope user kanban https://kanban.example.com/mcp
claude mcp login kanban
```

### Codex

```sh
codex mcp add kanban --url https://kanban.example.com/mcp
```

### Gemini CLI

```sh
gemini mcp add --transport http --scope user kanban https://kanban.example.com/mcp
```

Then type this inside Gemini:

```
/mcp auth kanban
```

### Grok Build (was Cursor)

In `~/.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "kanban": {
      "url": "https://kanban.example.com/mcp"
    }
  }
}
```

### OpenCode

```sh
opencode mcp add kanban --url https://kanban.example.com/mcp
opencode mcp auth kanban
```

### Pi

Needs Pi 0.99 or newer.

```sh
pi mcp add kanban --url https://kanban.example.com/mcp
pi mcp login kanban
```

### VS Code (Copilot)

In `~/.copilot/mcp-config.json`:

```json
{
  "mcpServers": {
    "kanban": {
      "type": "http",
      "url": "https://kanban.example.com/mcp",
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
Read https://kanban.example.com/agents.md and connect to my Kanban.
```

Or add the address as a remote MCP server (streamable HTTP). If the agent can't open
a browser, create a key in Settings and send it as `Authorization: Bearer <key>`.

An agent that runs elsewhere, such as Claude on the web, has to be able to reach
the address from the internet over HTTPS.

## Agents that work in a shell

They can use the [command line](cli.md) instead of MCP. Two pages of the app help
them, and need no sign-in:

- `/agents.md` tells any agent what this app is and how to connect.
- `/skill.md` is a small skill for the command line.

For Claude Code, save the skill like this:

```sh
mkdir -p ~/.claude/skills/kanban
curl -fsS https://kanban.example.com/skill.md -o ~/.claude/skills/kanban/SKILL.md
```

For VS Code:

```sh
mkdir -p ~/.copilot/skills/kanban
curl -fsS https://kanban.example.com/skill.md -o ~/.copilot/skills/kanban/SKILL.md
```

Codex, Gemini CLI, Grok Build, OpenCode and Pi all read this folder:

```sh
mkdir -p ~/.agents/skills/kanban
curl -fsS https://kanban.example.com/skill.md -o ~/.agents/skills/kanban/SKILL.md
```

## Scripts, through the API

The reference is at `/api` in the app, and describes the live stream of
changes as well.

```sh
curl https://kanban.example.com/api/v1/boards -H "Authorization: Bearer $KEY"
```
