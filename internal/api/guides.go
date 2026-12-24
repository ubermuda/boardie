package api

import (
	"bytes"
	_ "embed"
	"net/http"
	"text/template"
)

// The guides for agents are open to anyone, because an agent reads them before
// it has access. They hold nothing but this install's address.
var (
	//go:embed agents.md
	agentsGuide string
	//go:embed skill.md
	skillGuide string
)

func (s *Server) guide(text string) http.HandlerFunc {
	var b bytes.Buffer
	template.Must(template.New("guide").Parse(text)).Execute(&b, struct{ URL string }{s.Config.URL})
	return func(w http.ResponseWriter, _ *http.Request) {
		h := w.Header()
		h.Set("Content-Type", "text/markdown; charset=utf-8")
		h.Set("Cache-Control", "no-cache")
		h.Set("X-Content-Type-Options", "nosniff")
		w.Write(b.Bytes())
	}
}
