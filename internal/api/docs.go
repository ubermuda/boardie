package api

import (
	"bytes"
	_ "embed"
	"html/template"
	"net/http"
	"slices"
	"strings"
	"sync"

	"github.com/danielgtaylor/huma/v2"
)

const apiIntro = `Everything a person can do on boards in the app can be done here, with JSON over HTTPS. The app itself uses the same calls.

Create a key in Settings, under Agents and scripts, and send it with every request:

    curl -H "Authorization: Bearer YOUR_KEY" https://your-address/api/v1/boards

- A key belongs to a person, and sees the boards that person sees. What it can do on each goes by what they can do there.
- IDs are UUIDs. You can choose the ID of what you create.
- Answers to changes carry a Boardie-Seq header: the sequence number of the event the change became.
- Send any name of up to 64 characters as Boardie-Client, and events caused by your changes repeat it as client.
- Errors have a status and a detail that says what went wrong in plain words.
- Past the request limit, calls answer 429 with a Retry-After header.`

var apiTags = []*huma.Tag{
	{Name: inBoards}, {Name: inLists}, {Name: inCards}, {Name: inArch, Description: "Cards, lists and boards can only be deleted once they are archived."},
	{Name: "Live updates"},
	{Name: inSharing, Description: "A board is private until it is shared."},
	{Name: inPeople, Description: "Everyone who uses this install. Changing anything is only for a person, not for keys."},
	{Name: inAgents, Description: "Your own. Only for a person, not for keys."},
	{Name: inSession, Description: "Used by the web app."},
	{Name: inUpdates, Description: "Only for a person, not for keys."},
	{Name: inSeats, Description: "Only for a hosted beta: several teams share the server, and it has a limit on how many people can come in. For everybody, without signing in."},
}

//go:embed docs.html
var docsHTML string

var docsPage = template.Must(template.New("docs").Funcs(template.FuncMap{
	"schema": schemaLines, "text": docText, "lower": strings.ToLower,
	"slug": func(s string) string { return strings.ReplaceAll(strings.ToLower(s), " ", "-") },
}).Parse(docsHTML))

type docsCall struct {
	*huma.Operation
	Method, Path string
}

type docsGroup struct {
	*huma.Tag
	Calls []docsCall
}

var renderDocs sync.Map // one page for each version

// docs is the reference, made from the same description as openapi.json.
func (s *Server) docs(w http.ResponseWriter, r *http.Request) {
	page, ok := renderDocs.Load(s)
	if !ok {
		api := s.huma.OpenAPI()
		var groups []docsGroup
		for _, t := range api.Tags {
			g := docsGroup{Tag: t}
			for path, item := range api.Paths {
				for method, op := range map[string]*huma.Operation{"GET": item.Get, "POST": item.Post, "PATCH": item.Patch, "PUT": item.Put, "DELETE": item.Delete} {
					if op != nil && slices.Contains(op.Tags, t.Name) {
						g.Calls = append(g.Calls, docsCall{op, method, path})
					}
				}
			}
			slices.SortFunc(g.Calls, func(a, b docsCall) int {
				if c := strings.Compare(a.Path, b.Path); c != 0 {
					return c
				}
				return strings.Compare(a.Method, b.Method)
			})
			groups = append(groups, g)
		}
		var b bytes.Buffer
		if err := docsPage.Execute(&b, map[string]any{"Info": api.Info, "Groups": groups, "Schemas": api.Components.Schemas.Map()}); err != nil {
			writeError(w, http.StatusInternalServerError, oops)
			warn("the API reference failed", err)
			return
		}
		page = b.Bytes()
		renderDocs.Store(s, page)
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'")
	w.Write(page.([]byte))
}

type schemaLine struct {
	Name, Type, Doc, Link string
	Required              bool
}

func refName(ref string) string { return ref[strings.LastIndex(ref, "/")+1:] }

// schemaLines lists the properties of an object, for a table.
func schemaLines(s *huma.Schema) []schemaLine {
	if s == nil {
		return nil
	}
	if s.Ref != "" || s.Type == "array" {
		t, link := typeName(s)
		return []schemaLine{{Type: t, Link: link}}
	}
	var out []schemaLine
	names := make([]string, 0, len(s.Properties))
	for n := range s.Properties {
		names = append(names, n)
	}
	slices.Sort(names)
	for _, n := range names {
		p := s.Properties[n]
		t, link := typeName(p)
		doc := p.Description
		if len(p.Enum) > 0 {
			var all []string
			for _, e := range p.Enum {
				if v, ok := e.(string); ok {
					all = append(all, v)
				}
			}
			doc = strings.TrimSpace(doc + " One of: " + strings.Join(all, ", ") + ".")
		}
		out = append(out, schemaLine{Name: n, Type: t, Link: link, Doc: doc, Required: slices.Contains(s.Required, n)})
	}
	return out
}

func typeName(s *huma.Schema) (name, link string) {
	switch {
	case s.Ref != "":
		n := refName(s.Ref)
		return n, "#" + n
	case s.Type == "array" && s.Items != nil:
		n, link := typeName(s.Items)
		return "list of " + n, link
	case s.Format != "":
		return s.Format, ""
	case s.Type == "":
		return "anything", ""
	}
	return s.Type, ""
}
