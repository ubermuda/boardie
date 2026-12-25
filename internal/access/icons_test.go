package access

import "testing"

func TestIconOf(t *testing.T) {
	for name, want := range map[string]string{
		"claude-code": "claude", "Claude Code (boardie)": "claude", "claude-ai": "claude", "codex-mcp-client": "codex", "openai-mcp (Codex)": "codex",
		"gemini-cli-mcp-client": "gemini", "Gemini CLI MCP Client": "gemini", "cursor-vscode": "cursor", "Grok Build": "grok", "opencode": "opencode",
		"pi-coding-agent": "pi", "Pi": "pi", "Visual Studio Code": "copilot", "github-copilot-cli": "copilot",
		"mcp": "", "Raspberry Pi": "", "Pipeline": "", "Precursor": "", "Boardie CLI": "", "": "",
	} {
		if got := iconOf(name); got != want {
			t.Errorf("%q: got %q, want %q", name, got, want)
		}
	}
	for name, want := range map[string]string{"Claude Code": "claude", "codex": "codex", "VS Code": "", "Pi": "pi", "Pi backups": "", "Claude reports": "", "Backup script": ""} {
		if got := iconOfName(name); got != want {
			t.Errorf("name %q: got %q, want %q", name, got, want)
		}
	}
}
