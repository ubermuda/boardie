package build

import "testing"

func TestVersions(t *testing.T) {
	for v, want := range map[string][2]bool{
		"0.1.1": {true, true}, "0.2.0-beta.1": {true, true}, "0.1.1+3": {false, true}, "dev": {false, false}, "": {false, false},
	} {
		if got := [2]bool{IsRelease(v), Comparable(v)}; got != want {
			t.Errorf("%q: released and comparable are %v", v, got)
		}
	}
}

func TestFile(t *testing.T) {
	const at = "https://raw.githubusercontent.com/ubermuda/boardie/"
	for _, c := range [][3]string{{"1.2.3", "abc", "v1.2.3"}, {"1.2.3+4", "abc", "abc"}, {"dev", "", "main"}} {
		if got := File(c[0], c[1], "a/b.md"); got != at+c[2]+"/a/b.md" {
			t.Errorf("%v: %s", c, got)
		}
	}
}
