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

// The address of a board and that of a card look alike, and never mean both.
func TestAddresses(t *testing.T) {
	for ref, want := range map[string][2]bool{
		"HOME": {true, false}, "home": {true, false}, "R2": {true, false}, "HOME-42": {false, true}, "r2-7": {false, true},
		"HOME-": {}, "HOME-0": {}, "HOME-042": {}, "HOME-4-2": {}, "HOME-X": {}, "H": {}, "2HOME": {}, "": {}, "ABCDEF01-2345-4789-8abc-def012345678": {},
	} {
		if got := [2]bool{IsBoardCode(ref), IsCardCode(ref)}; got != want {
			t.Errorf("%q: %v, not %v", ref, got, want)
		}
	}
	if _, err := cleanCode("HOME-42"); err == nil {
		t.Error("a board can have a code that looks like a card")
	}
}
