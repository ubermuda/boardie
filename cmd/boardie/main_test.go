package main

import "testing"

func TestPlain(t *testing.T) {
	for in, want := range map[string]string{
		"Zoë O’Neil 李 👩‍🔧":        "Zoë O’Neil 李 👩‍🔧",
		"\x1b[2JLin\nda\r\u009b":  "[2JLinda",
		"Lin\u202eda\u2066\u200f": "Linda",
		"Lin\u2028da\xff":         "Linda",
	} {
		if got := plain(in); got != want {
			t.Errorf("%q: %q, not %q", in, got, want)
		}
	}
}
