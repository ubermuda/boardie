package api

import (
	"html/template"
	"regexp"
	"strings"
)

var (
	codeSpan = regexp.MustCompile("`([^`]+)`")
	link     = regexp.MustCompile(`\[([^\]]+)\]\((https?://[^)\s]+)\)`)
)

// docText shows the little Markdown our own descriptions use: paragraphs,
// lists, code and links.
func docText(s string) template.HTML {
	var b strings.Builder
	for _, block := range strings.Split(strings.TrimSpace(s), "\n\n") {
		if block == "" {
			continue
		}
		if strings.HasPrefix(block, "    ") {
			b.WriteString("<pre>" + template.HTMLEscapeString(strings.ReplaceAll(block[4:], "\n    ", "\n")) + "</pre>")
			continue
		}
		t := template.HTMLEscapeString(block)
		t = codeSpan.ReplaceAllString(t, "<code>$1</code>")
		t = link.ReplaceAllString(t, `<a href="$2">$1</a>`)
		if strings.HasPrefix(t, "- ") {
			b.WriteString("<ul><li>" + strings.ReplaceAll(t[2:], "\n- ", "</li><li>") + "</li></ul>")
			continue
		}
		b.WriteString("<p>" + t + "</p>")
	}
	return template.HTML(b.String())
}
