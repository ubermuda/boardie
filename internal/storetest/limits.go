package storetest

import (
	"math"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// testTeamSizes is about what limits.Limit and limits.Kept go by.
func testTeamSizes(t *testing.T, f *fixture) {
	b := f.board(t)
	list := b.Lists[0].ID
	other := core.NewID()
	theirs := f.person(t, other, other, "Kim")
	text := func(owner core.ID) int64 {
		t.Helper()
		return must(f.db.TextSize(f.ctx, owner, 0))(t)
	}
	// grows checks how much something adds, not counting the lines in the history.
	grows := func(by int64, fn func()) {
		t.Helper()
		was := text(f.owner)
		all := func() (n int64) {
			for _, c := range must(f.db.CardsIn(f.ctx, list))(t) {
				for _, h := range must(f.db.History(f.ctx, c, "", 1000))(t) {
					n += int64(len(h.Text))
				}
			}
			return n
		}
		lines := all()
		fn()
		equal(t, text(f.owner)-was-(all()-lines), by)
	}
	before := text(other)
	var c boards.Card
	grows(3, func() { c = f.add(t, list, "abc") })
	first, second := strings.Repeat("é", 1000), "short"
	grows(2000, func() { must(f.s.UpdateCard(f.ctx, c.ID, boards.CardPatch{Description: &first}))(t) })
	// The one before stays with the history.
	grows(5, func() { must(f.s.UpdateCard(f.ctx, c.ID, boards.CardPatch{Description: &second}))(t) })
	grows(4, func() { must(f.s.CreateComment(f.ctx, c.ID, nil, "note"))(t) })
	grows(18+4, func() { must(f.s.CreateLink(f.ctx, c.ID, nil, "https://a.test/one", "page"))(t) })
	var k boards.Checklist
	grows(4, func() { k = must(f.s.CreateChecklist(f.ctx, c.ID, nil, "List"))(t) })
	grows(4, func() { must(f.s.CreateItem(f.ctx, k.ID, nil, "item"))(t) })
	grows(0, func() { ok(t, f.s.ArchiveCard(f.ctx, c.ID)) })
	equal(t, text(other), before)

	file := func(card core.ID, key string, size int64, preview bool) {
		ok(t, f.db.InsertAttachment(f.ctx, attachments.Attachment{ID: core.NewID(), CardID: card, Name: "a", Type: "b", Key: key, Size: size, HasPreview: preview, CreatedAt: core.Now()}))
	}
	file(c.ID, "mine/1", 100, false)
	file(c.ID, "mine/2", 200, true)
	equal(t, must(f.db.FilesSize(f.ctx, f.owner, 10, 1000))(t), 1320)
	equal(t, must(f.db.FilesSize(f.ctx, other, 10, 1000))(t), 0)
	equal(t, len(must(f.db.CardsGone(f.ctx, "mine/"))(t)), 0)
	ok(t, f.s.DeleteCard(f.ctx, c.ID))
	equal(t, must(f.db.FilesSize(f.ctx, f.owner, 10, 1000))(t), 0)
	equal(t, len(must(f.db.CardsGone(f.ctx, "mine/"))(t)), 1)
	equal(t, len(must(f.db.CardsGone(f.ctx, "min/"))(t)), 0)

	// Events
	must(f.s.CreateBoard(theirs, boards.NewBoard{Name: "Theirs"}))(t)
	kims := must(f.db.TrimEvents(f.ctx, other, math.MaxInt64, 0))(t)
	for range 20 {
		f.add(t, list, "abc")
	}
	last := must(f.db.LastSeq(f.ctx, f.owner))(t)
	all := must(f.db.TrimEvents(f.ctx, f.owner, math.MaxInt64, 100))(t)
	equal(t, must(f.db.TrimEvents(f.ctx, f.owner, all, 100))(t), all)
	left := must(f.db.TrimEvents(f.ctx, f.owner, all-1, 100))(t)
	if left > all/2 || left < all/4 {
		t.Fatal(left, all)
	}
	events, whole, err := f.db.Since(f.ctx, f.owner, last-3, 100, 1<<20)
	ok(t, err)
	equal(t, len(events), 3)
	equal(t, whole, true)
	_, whole, err = f.db.Since(f.ctx, f.owner, 1, 100, 1<<20)
	ok(t, err)
	equal(t, whole, false)
	// However small the limit is, the last one stays.
	must(f.db.TrimEvents(f.ctx, f.owner, 1, 100))(t)
	events, _, err = f.db.Since(f.ctx, f.owner, last-1, 100, 1<<20)
	ok(t, err)
	equal(t, len(events), 1)
	equal(t, must(f.db.TrimEvents(f.ctx, other, math.MaxInt64, 0))(t), kims)
}
