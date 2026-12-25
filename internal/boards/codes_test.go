package boards

import "testing"

func TestFreeCode(t *testing.T) {
	for name, want := range map[string]string{
		"Boardie": "BOARDIE", "Groceries": "GROC", "Home renovation": "HR", "Économie d’énergie": "ED", "It's fine": "IF",
		"2027 plans": "PLANS", "Plans 2027": "P2", "X": "BOARD", "Дом": "BOARD", "": "BOARD", "a b c d e f g": "ABCDE", "R2-D2": "RD", "Test: long lists": "TLL",
	} {
		if got := FreeCode(name, nil); got != want || !boardCode.MatchString(got) {
			t.Errorf("%q: %s, not %s", name, got, want)
		}
	}
	if got := FreeCode("Boardie", []string{"BOARDIE", "BOARDIE2"}); got != "BOARDIE3" {
		t.Error(got)
	}
	var used []string
	for range 1200 {
		c := FreeCode("Boardie", used)
		if !boardCode.MatchString(c) {
			t.Fatal(c)
		}
		used = append(used, c)
	}
}
