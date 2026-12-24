// How to connect each agent, for Settings. To add one, add an entry here and to
// docs/agents.md: a test compares the two. All of these sign in through the browser.
export interface Step { say: string; code: string }
export interface Harness { id: string; name: string; steps: (mcp: string) => Step[]; note?: string }

const terminal = 'Run this in a terminal. Your browser opens, and you approve it there.'
const json = (o: object) => JSON.stringify(o, null, 2)

export const harnesses: Harness[] = [
  { id: 'claude', name: 'Claude Code', steps: (mcp) => [{ say: terminal, code: `claude mcp add --transport http --scope user kanban ${mcp}\nclaude mcp login kanban` }] },
  { id: 'codex', name: 'Codex', steps: (mcp) => [{ say: terminal, code: `codex mcp add kanban --url ${mcp}` }] },
  { id: 'gemini', name: 'Gemini CLI', steps: (mcp) => [
    { say: 'Run this in a terminal.', code: `gemini mcp add --transport http --scope user kanban ${mcp}` },
    { say: 'Then start Gemini and type this. Your browser opens, and you approve it there.', code: '/mcp auth kanban' }] },
  { id: 'cursor', name: 'Grok Build (was Cursor)', steps: (mcp) => [{ say: 'Add this to ~/.cursor/mcp.json, then sign in when it asks.', code: json({ mcpServers: { kanban: { url: mcp } } }) }], note: 'If the file already lists other servers, add only the “kanban” part.' },
  { id: 'opencode', name: 'OpenCode', steps: (mcp) => [{ say: terminal, code: `opencode mcp add kanban --url ${mcp}\nopencode mcp auth kanban` }] },
  { id: 'pi', name: 'Pi', steps: (mcp) => [{ say: terminal, code: `pi mcp add kanban --url ${mcp}\npi mcp login kanban` }], note: 'Needs Pi 0.99 or newer. Update it with “pi update”.' },
  { id: 'vscode', name: 'VS Code (Copilot)', steps: (mcp) => [{ say: 'Add this to ~/.copilot/mcp-config.json, then sign in when it asks.', code: json({ mcpServers: { kanban: { type: 'http', url: mcp, tools: ['*'] } } }) }], note: 'If the file already lists other servers, add only the “kanban” part.' },
  { id: 'other', name: 'Another agent', steps: (mcp) => [{ say: 'Add this address as a remote MCP server (streamable HTTP).', code: mcp }], note: 'If it can’t sign in through a browser, create a key below and have it send “Authorization: Bearer” and the key.' },
]
