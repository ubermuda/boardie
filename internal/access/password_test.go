package access

import (
	"context"
	"testing"

	"github.com/ubermuda/boardie/internal/core"
)

// A crowd of strangers waits, and doesn't keep out whoever signed in here before.
func TestStrangersDontKeepOthersOut(t *testing.T) {
	first, err := hashSlot(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	crowd, leave := context.WithCancel(t.Context())
	answers := make(chan error)
	for range cap(line) + 1 {
		go func() { _, err := hashSlot(crowd); answers <- err }()
	}
	if err := <-answers; core.KindOf(err) != core.KindTooMany { // the only one that doesn't wait
		t.Fatal(err)
	}
	known, err := hashSlot(WithFamiliar(t.Context(), "somebody"))
	if err != nil {
		t.Fatal(err)
	}
	known()
	leave()
	for range cap(line) {
		if err := <-answers; err != context.Canceled {
			t.Fatal(err)
		}
	}
	first()
	next, err := hashSlot(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	next()
}
