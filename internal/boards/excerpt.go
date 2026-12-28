package boards

import (
	"regexp"
	"strings"
	"unicode/utf8"
)

const (
	maxExcerpt = 140
	// Enough of a long text to make an excerpt from, also with a lot of formatting.
	maxRead = 2000
)

var (
	linkMark  = regexp.MustCompile(`!?\[([^\]\n]*)\]\([^)\s]*(?:\s+"[^"\n]*")?\)`)
	fenceMark = regexp.MustCompile("(?m)^\\s*(?:```|~~~).*$")
	ruleMark  = regexp.MustCompile(`(?m)^\s*(?:[-*_]\s*){3,}$`)
	lineMark  = regexp.MustCompile(`(?m)^[ \t]*(?:>[ \t]?)*(?:#{1,6}[ \t]+|[-*+][ \t]+(?:\[[ xX]\][ \t]+)?|\d{1,9}[.)][ \t]+)?`)
	boldMark  = regexp.MustCompile("\\*\\*|__|~~|`")
	// Snake_case and 2 * 3 keep theirs.
	softMark = regexp.MustCompile(`(^|[\s(“"'])[*_]([^\s*_](?:[^*_\n]*[^\s*_])?)[*_]($|[\s).,:;!?”"'])`)
)

// excerpt is the start of a text on one line, without its Markdown.
func excerpt(text string) string { return excerptOf(text, maxExcerpt) }

// excerptOf is the same with a length of its own.
func excerptOf(text string, most int) string {
	cut := len(text) > maxRead
	if cut {
		text = strings.ToValidUTF8(text[:maxRead], "")
	}
	text = fenceMark.ReplaceAllString(text, "")
	text = ruleMark.ReplaceAllString(text, "")
	text = lineMark.ReplaceAllString(text, "")
	text = linkMark.ReplaceAllString(text, "$1")
	text = boldMark.ReplaceAllString(text, "")
	text = softMark.ReplaceAllString(text, "$1$2$3")
	r := []rune(strings.Join(strings.Fields(text), " "))
	if len(r) > most {
		r, cut = r[:most], true
	}
	if cut && len(r) > 0 {
		return strings.TrimRight(string(r), " ,.;:") + "…"
	}
	return string(r)
}

// changedPart is an excerpt that starts at the first thing that is new in a
// text. It is empty when something was only taken out.
func changedPart(was, now string) string {
	start := 0
	for start < len(was) && start < len(now) && was[start] == now[start] {
		start++
	}
	end := 0
	for end < len(was)-start && end < len(now)-start && was[len(was)-1-end] == now[len(now)-1-end] {
		end++
	}
	if strings.TrimSpace(now[start:len(now)-end]) == "" {
		return ""
	}
	// What was added can begin with the end of the line before it.
	for start < len(now) && (now[start] == '\n' || now[start] == '\r') {
		start++
	}
	// The line it is in tells more, unless that is long.
	line := strings.LastIndexByte(now[:start], '\n') + 1
	if start-line <= 40 {
		return excerpt(now[line:])
	}
	for start > line && !utf8.RuneStart(now[start]) {
		start--
	}
	if space := strings.LastIndexAny(now[line:start], " \t"); space >= 0 {
		start = line + space + 1
	}
	return "…" + excerpt(now[start:])
}
