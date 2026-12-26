package boards

import (
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

func TestRecent(t *testing.T) {
	now := time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC)
	var all []Card
	for _, c := range []struct {
		id   string
		days int
	}{{"new", 1}, {"old", 9}, {"mid", 3}, {"oldest", 20}} {
		all = append(all, Card{ID: core.ID(c.id), InListSince: now.AddDate(0, 0, -c.days)})
	}
	for _, c := range []struct {
		last int
		days bool
		want string
	}{
		{0, false, "new old mid oldest "}, {2, false, "new mid "}, {4, false, "new old mid oldest "}, {9, false, "new old mid oldest "},
		{0, true, "new old mid oldest "}, {4, true, "new mid "}, {1, true, ""},
	} {
		got := ""
		for _, x := range (List{ShowLast: c.last, ShowDays: c.days}).Recent(all, now) {
			got += string(x.ID) + " "
		}
		if got != c.want {
			t.Errorf("last %d, days %v: got %q, want %q", c.last, c.days, got, c.want)
		}
	}
	if len(all) != 4 || all[1].ID != "old" {
		t.Error("it changed the cards it was given")
	}
}
