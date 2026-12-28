package export

import (
	"fmt"
	"io"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// The JSON

type checklist struct {
	Name  string `json:"name"`
	Items []item `json:"items"`
}

type item struct {
	Text string `json:"text"`
	Done bool   `json:"done"`
}

type entry struct {
	boards.HistoryEntry
	Previous string `json:"previousDescription,omitempty"`
}

type card struct {
	boards.Card
	Description string           `json:"description"`
	Checklists  []checklist      `json:"checklists"`
	Links       []boards.Link    `json:"links"`
	Comments    []boards.Comment `json:"comments"`
	Files       []attached       `json:"files"`
	History     []entry          `json:"history"`
}

func startJSON(out io.Writer, b boards.Whole) error {
	lists := make([]boards.List, len(b.Lists))
	for i, l := range b.Lists {
		lists[i] = l.List
	}
	for _, part := range []struct {
		name string
		v    any
	}{{"board", b.Board}, {"people", b.People}, {"lists", lists}} {
		start := ",\n"
		if part.name == "board" {
			start = "{\n"
		}
		if _, err := fmt.Fprintf(out, "%s  %q: ", start, part.name); err != nil {
			return err
		}
		if err := encode(out, part.v, "  "); err != nil {
			return err
		}
	}
	_, err := io.WriteString(out, ",\n  \"cards\": [")
	return err
}

func cardJSON(c boards.WholeCard, files []attached) card {
	out := card{Card: c.Card, Description: c.Description, Checklists: checklists(c), Links: append([]boards.Link{}, c.Links...), Comments: append([]boards.Comment{}, c.Comments...), Files: append([]attached{}, files...), History: []entry{}}
	for _, h := range c.History {
		out.History = append(out.History, entry{h.HistoryEntry, h.Previous})
	}
	return out
}

func checklists(c boards.WholeCard) []checklist {
	all := []checklist{}
	for _, k := range c.Checklists {
		v := checklist{Name: k.Name, Items: []item{}}
		for _, i := range c.Items {
			if i.ChecklistID == k.ID {
				v.Items = append(v.Items, item{i.Text, i.Done})
			}
		}
		all = append(all, v)
	}
	return all
}

// The text, for people

func startText(out io.Writer, b boards.Whole) error {
	var people []string
	for _, p := range b.People {
		people = append(people, p.Name)
	}
	_, err := fmt.Fprintf(out, "# %s\n\n%sOn this board: %s\n", line(b.Name), archived(b.ArchivedAt), line(strings.Join(people, ", ")))
	return err
}

func listText(out io.Writer, l boards.List) error {
	_, err := fmt.Fprintf(out, "\n## %s\n\n%s", line(l.Name), archived(l.ArchivedAt))
	return err
}

func cardText(out io.Writer, c boards.WholeCard, files []attached) error {
	var b strings.Builder
	fmt.Fprintf(&b, "\n### %s %s\n\n%s", c.Code, line(c.Title), archived(c.ArchivedAt))
	if a := c.Assignee; a != nil {
		fmt.Fprintf(&b, "Assigned to %s.\n\n", line(called(*a)))
	}
	if c.Description != "" {
		fmt.Fprintf(&b, "%s\n\n", c.Description)
	}
	for _, k := range checklists(c) {
		fmt.Fprintf(&b, "**%s**\n\n", line(k.Name))
		for _, i := range k.Items {
			box := " "
			if i.Done {
				box = "x"
			}
			fmt.Fprintf(&b, "- [%s] %s\n", box, line(i.Text))
		}
		b.WriteString("\n")
	}
	for _, l := range c.Links {
		fmt.Fprintf(&b, "Link: [%s](<%s>)\n\n", line(l.Name), l.URL)
	}
	for _, m := range c.Comments {
		fmt.Fprintf(&b, "**%s**, %s:\n\n> %s\n\n", line(called(m.Author)), when(m.CreatedAt), strings.ReplaceAll(m.Text, "\n", "\n> "))
	}
	for _, f := range files {
		fmt.Fprintf(&b, "File: [%s](<%s>)\n\n", line(f.Name), f.File)
	}
	_, err := io.WriteString(out, b.String())
	return err
}

func called(a core.ActorRef) string {
	if a.For != "" {
		return a.Name + " for " + a.For
	}
	return a.Name
}

func when(t time.Time) string { return t.UTC().Format("2006-01-02 15:04 UTC") }

func archived(at *time.Time) string {
	if at == nil {
		return ""
	}
	return "Archived on " + when(*at) + ".\n\n"
}

func line(s string) string { return strings.Join(strings.Fields(s), " ") }

// Names of files

// clean makes a name that can be used on any computer, and stays in its folder.
func clean(s string) string {
	s = strings.Map(func(r rune) rune {
		switch {
		case strings.ContainsRune(`<>:"/\|?*`, r):
			return '-'
		case r < ' ' || r >= 0x7f && r < 0xa0 || r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069: // also what turns text around
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
	ext := path.Ext(s)
	if len([]rune(ext)) > 20 {
		ext = ""
	}
	name := []rune(strings.TrimSuffix(s, ext))
	s = strings.Trim(string(name[:min(len(name), 80)])+ext, " .")
	if base, _, _ := strings.Cut(strings.ToUpper(s), "."); s == "" || slices.Contains(reserved, strings.TrimSpace(base)) {
		return "_" + s
	}
	return s
}

// reserved are names that Windows keeps for itself.
var reserved = strings.Fields("CON PRN AUX NUL COM1 COM2 COM3 COM4 COM5 COM6 COM7 COM8 COM9 LPT1 LPT2 LPT3 LPT4 LPT5 LPT6 LPT7 LPT8 LPT9")

// names are those in a folder. Some computers can't tell capitals apart.
type names map[string]bool

func (n names) next(s string) string {
	s = clean(s)
	ext := path.Ext(s)
	for i, base := 2, strings.TrimSuffix(s, ext); n[strings.ToLower(s)]; i++ {
		s = fmt.Sprintf("%s (%d)%s", base, i, ext)
	}
	n[strings.ToLower(s)] = true
	return s
}
