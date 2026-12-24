# Agents and scripts

Everything you can do on your boards, agents and scripts can do too, including
deleting. Only sign-in settings, and managing agents and scripts, need you. What they
do is marked "Automated" in a card's history.

## Agents, through MCP

The address is `KANBAN_URL` followed by `/mcp`. For Claude Code:

```sh
claude mcp add --transport http kanban https://kanban.example.com/mcp
```

The first time, the agent opens your browser and you approve it there. An agent
that can't open a browser can use a key: create one in Settings under "Agents and scripts",
and send it as `Authorization: Bearer <key>`. Disconnecting an agent in
Settings ends its access at once.

An agent that runs elsewhere, such as Claude on the web, has to be able to reach
the address from the internet over HTTPS.

## Scripts, through the API

The reference is at `/api` in the app, and describes the live stream of
changes as well.

```sh
curl https://kanban.example.com/api/v1/boards -H "Authorization: Bearer $KEY"
```
