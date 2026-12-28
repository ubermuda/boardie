package api

import (
	"bytes"
	_ "embed"
	"net/http"
	"text/template"

	"github.com/ubermuda/boardie/internal/build"
)

// The guide for agents is open to anyone, because an agent reads it before it has
// access. It holds nothing but this install's address and version.
//
//go:embed agents.md
var agentsGuide string

func (s *Server) agentsGuide() http.HandlerFunc {
	var b bytes.Buffer
	template.Must(template.New("guide").Parse(agentsGuide)).Execute(&b, struct {
		URL, Skill string
		Teams      bool
	}{s.Config.URL, build.File(s.Version, build.Commit, "skills/boardie/SKILL.md"), s.Config.Teams})
	return func(w http.ResponseWriter, _ *http.Request) {
		h := w.Header()
		h.Set("Content-Type", "text/markdown; charset=utf-8")
		h.Set("Cache-Control", "no-cache")
		h.Set("X-Content-Type-Options", "nosniff")
		w.Write(b.Bytes())
	}
}
