package boards

import (
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/core"
)

func TestAddress(t *testing.T) {
	for in, want := range map[string]string{
		"https://example.com": "https://example.com", " http://a/b?c#d\n": "http://a/b?c#d", "HTTPS://Example.com/A": "https://Example.com/A",
		"codex://threads/0198c0de-0000-7000-8000-000000000000": "codex://threads/0198c0de-0000-7000-8000-000000000000",
		"https://example.com/\"><b>":                           "https://example.com/%22%3E%3Cb%3E",
	} {
		if u, err := address(in); err != nil || u.String() != want {
			t.Errorf("%q: %v %v", in, u, err)
		}
	}
	for _, in := range []string{
		"", " ", "example.com", "//example.com", "/b/HOME", "https://", "https:example.com", "https://:80", "https://sam:secret@example.com", "https://a b.com", "https://a/\x00", "https://a/\n/b",
		"javascript:alert(1)", "data:text/html,x", "file:///etc/passwd", "mailto:sam@example.com", "claude://claude.ai/new?q=x",
		"codex://threads/new", "codex://threads/0198c0de-0000-7000-8000-000000000000?prompt=x", "codex://threads/0198c0de-0000-7000-8000-000000000000#x", "codex://threads/0198c0de-0000-7000-8000-000000000000/2", "codex://threads/", "codex://settings", "codex://plugins/1", "codex://a@threads/0198c0de-0000-7000-8000-000000000000", "codex:threads/1",
		"https://example.com/" + strings.Repeat("a", 2000),
	} {
		if u, err := address(in); core.KindOf(err) != core.KindInvalid {
			t.Errorf("%q: %v %v", in, u, err)
		}
	}
}
