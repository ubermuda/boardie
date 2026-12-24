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
