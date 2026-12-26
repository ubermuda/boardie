package access

import (
	"testing"
	"testing/synctest"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

func TestTimeBetweenResetEmails(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := &Service{mailedAt: map[core.ID]time.Time{}}
		if _, ok := s.mayMail(""); !ok {
			t.Fatal("the first one is sent")
		}
		time.Sleep(resetPause - time.Second)
		if _, ok := s.mayMail(""); ok {
			t.Fatal("too soon")
		}
		time.Sleep(time.Second)
		undo, ok := s.mayMail("")
		if !ok {
			t.Fatal("asking too soon must not make the wait longer")
		}
		undo()
		if _, ok := s.mayMail(""); !ok {
			t.Fatal("one that couldn't be sent doesn't count")
		}
	})
}
