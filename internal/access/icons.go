package access

import (
	"context"
	"slices"
	"strings"
	"unicode"

	"github.com/ubermuda/boardie/internal/core"
)

// Icons are what an agent can have: its first letter, the app it is, or a
// picture for something else. The web app has a file for each, in
// web/src/faces.ts, and shows the letter for one it has no file for.
var Icons = []string{
	letter, "claude", "codex", "gemini", "grok", "cursor", "opencode", "pi", "copilot",
	"robot", "terminal", "code", "clock", "server", "database", "home", "mail", "wrench", "bug", "rocket", "sparkles",
}

const letter = "letter"

// iconOf tells which app something is from what it calls itself, such as
// "codex-mcp-client" or "Claude Code (boardie)". It is empty when it can't tell.
func iconOf(name string) string {
	words := wordsOf(name)
	has := func(w ...string) bool {
		return slices.ContainsFunc(w, func(x string) bool { return slices.Contains(words, x) })
	}
	switch {
	case has("codex"):
		return "codex"
	case has("claude"):
		return "claude"
	case has("gemini"):
		return "gemini"
	case has("grok"):
		return "grok"
	case has("cursor"):
		return "cursor"
	case has("opencode"):
		return "opencode"
	case has("copilot", "vscode") || strings.Contains(strings.Join(words, " "), "visual studio code"):
		return "copilot"
	case len(words) > 0 && words[0] == "pi":
		return "pi"
	}
	return ""
}

// iconOfName is for a name that a person gave. "Claude Code" is that app, but
// "Pi backups" may well run on a Raspberry Pi, so every word has to fit.
func iconOfName(name string) string {
	for _, w := range wordsOf(name) {
		if !strings.Contains(" agent build claude cli code codex copilot cursor desktop gemini github grok opencode pi studio visual vs vscode ", " "+w+" ") {
			return ""
		}
	}
	return iconOf(name)
}

func wordsOf(name string) []string {
	return strings.FieldsFunc(strings.ToLower(name), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// Meet notes which app an agent is, when it says so and nothing is known yet.
// What was chosen, or found before, stays. It is called for every request over
// MCP, so it does nothing in all but the first.
func (s *Service) Meet(ctx context.Context, app string) error {
	a, err := core.ActorFrom(ctx)
	icon := iconOf(app)
	if err != nil || !a.Automated() || a.Icon != "" || icon == "" {
		return err
	}
	// Boardie notes this itself, so an agent that can only read gets its icon too.
	a.ReadOnly = false
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		_, g, err := s.store.Agent(ctx, a.AgentID)
		if err != nil || g.Icon != "" {
			return err
		}
		g.Icon, a.Icon = icon, icon
		if err := s.store.SetAgentIcon(ctx, g.ID, icon); err != nil {
			return err
		}
		return core.Publish(ctx, s.journal, a, core.Event{Type: "agent.changed", To: []core.ID{a.PersonID}, Changes: []core.Change{core.Set("agent", g.ID, g)}})
	})
}
