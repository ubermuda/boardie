// How to connect each agent, for Settings. To add one, add an entry here and to
// docs/agents.md: a test compares the two. All of these sign in through the browser.
export interface Step { say: string; code: string }
export interface Harness { id: string; name: string; steps: (at: string) => Step[]; note?: string }

const terminal = 'Run this in a terminal. Your browser opens, and you approve it there.'
const json = (o: object) => JSON.stringify(o, null, 2)

export const harnesses: Harness[] = [
  { id: 'claude', name: 'Claude Code', steps: (at) => [{ say: terminal, code: `claude mcp add --transport http --scope user kanban ${at}/mcp\nclaude mcp login kanban` }] },
  { id: 'codex', name: 'Codex', steps: (at) => [{ say: terminal, code: `codex mcp add kanban --url ${at}/mcp` }] },
  { id: 'gemini', name: 'Gemini CLI', steps: (at) => [
    { say: 'Run this in a terminal.', code: `gemini mcp add --transport http --scope user kanban ${at}/mcp` },
    { say: 'Then start Gemini and type this. Your browser opens, and you approve it there.', code: '/mcp auth kanban' }] },
  { id: 'cursor', name: 'Grok Build (was Cursor)', steps: (at) => [{ say: 'Add this to ~/.cursor/mcp.json, then sign in when it asks.', code: json({ mcpServers: { kanban: { url: `${at}/mcp` } } }) }], note: 'If the file already lists other servers, add only the “kanban” part.' },
  { id: 'opencode', name: 'OpenCode', steps: (at) => [{ say: terminal, code: `opencode mcp add kanban --url ${at}/mcp\nopencode mcp auth kanban` }] },
  { id: 'pi', name: 'Pi', steps: (at) => [{ say: terminal, code: `pi mcp add kanban --url ${at}/mcp\npi mcp login kanban` }], note: 'Needs Pi 0.99 or newer. Update it with “pi update”.' },
  { id: 'vscode', name: 'VS Code (Copilot)', steps: (at) => [{ say: 'Add this to ~/.copilot/mcp-config.json, then sign in when it asks.', code: json({ mcpServers: { kanban: { type: 'http', url: `${at}/mcp`, tools: ['*'] } } }) }], note: 'If the file already lists other servers, add only the “kanban” part.' },
  { id: 'other', name: 'Another agent', steps: (at) => [
    { say: 'Tell it this. The page explains every way to connect.', code: `Read ${at}/agents.md and connect to my Kanban.` },
    { say: 'Or add this address yourself, as a remote MCP server (streamable HTTP).', code: at + '/mcp' }] },
]

// A small skill for agents that work in a shell. Most read the shared folder in .agents.
export const skill = (id: string, at: string): Step => {
  const dir = `~/.${{ claude: 'claude', vscode: 'copilot' }[id] ?? 'agents'}/skills/kanban`
  return { say: 'Then save this small skill, so that your agent knows the command.', code: `mkdir -p ${dir}\ncurl -fsS ${at}/skill.md -o ${dir}/SKILL.md` }
}
