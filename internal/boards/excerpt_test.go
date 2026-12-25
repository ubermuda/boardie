package boards

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestExcerpt(t *testing.T) {
	for in, want := range map[string]string{
		"Looks good":                           "Looks good",
		"# Plan\n\n- [x] **Water** the _beds_": "Plan Water the beds",
		"> quoted\n\nSee [the list](https://example.com/a_b) and ![a photo](x.png)": "quoted See the list and a photo",
		"```go\nfmt.Println(1)\n```\nThat `works`.":                                 "fmt.Println(1) That works.",
		"snake_case_name is 2 * 3 * 4":                                              "snake_case_name is 2 * 3 * 4",
		"1. one\n2) two\n\n---\n\n#42 stays":                                        "one two #42 stays",
		"***":                                                                       "",
	} {
		if got := excerpt(in); got != want {
			t.Errorf("%q: got %q, want %q", in, got, want)
		}
	}
	for _, long := range []string{strings.Repeat("é ", 5000), strings.Repeat("寿", 3000)} {
		got := excerpt(long)
		if n := utf8.RuneCountInString(got); n > maxExcerpt+1 || !strings.HasSuffix(got, "…") || !utf8.ValidString(got) {
			t.Errorf("%d characters: %q", n, got)
		}
	}
}

func TestChangedPart(t *testing.T) {
	long := "The beds along the fence get water every morning before the sun is on them, "
	for _, c := range []struct{ was, now, want string }{
		{"", "All of it", "All of it"},
		{"One\n\nTwo", "One\n\nTwo\n\nThree", "Three"},
		{"One\n\nTwo\n\nThree", "One\n\nTwo and a half\n\nThree", "Two and a half Three"},
		{"One\n\nTwo", "One", ""},
		{long + "by hand.", long + "by hose.", "…hose."},
		{long + "à la main", long + "á la main", "…á la main"},
	} {
		if got := changedPart(c.was, c.now); got != c.want {
			t.Errorf("%q to %q: got %q, want %q", c.was, c.now, got, c.want)
		}
	}
}
