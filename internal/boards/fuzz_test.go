package boards

import (
	"strings"
	"testing"
	"unicode/utf8"
)

// Without -fuzz these only run what is listed here. See fuzz/README.md.

func FuzzExcerpt(f *testing.F) {
	for _, s := range []string{"", "# Head\n\n- [ ] one **bold** _it_\n- two [link](https://x.y \"t\")", "```\nfence\n```", "> > 1. __a__ ~~b~~", "![](", strings.Repeat("**é** ", 500), "a\u2028b\x00c", "\n\n---\n***"} {
		f.Add(s, "one "+s+" two")
	}
	f.Fuzz(func(t *testing.T, was, now string) {
		if !utf8.ValidString(was) || !utf8.ValidString(now) {
			t.Skip("the API makes these valid first")
		}
		for _, s := range []string{excerpt(now), changedPart(was, now)} {
			// One more for each … at the start and the end.
			if !utf8.ValidString(s) || utf8.RuneCountInString(s) > maxExcerpt+2 || strings.ContainsAny(s, "\r\n") {
				t.Errorf("%q isn't a short line", s)
			}
		}
	})
}

func FuzzCode(f *testing.F) {
	for _, s := range []string{"", "Home renovation", "a", "É à la carte", "2024 plan", "it's", "日本語", "Supercalifragilistic", "ﬁne ǅ"} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, name string) {
		code := FreeCode(name, nil)
		other := FreeCode(name, []string{code})
		if !boardCode.MatchString(code) || !boardCode.MatchString(other) || code == other {
			t.Errorf("%q gives the codes %q and %q", name, code, other)
		}
	})
}
