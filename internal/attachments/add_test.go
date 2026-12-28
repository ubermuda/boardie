package attachments

import (
	"bytes"
	"context"
	"errors"
	"testing"

	"gocloud.dev/blob/memblob"

	"github.com/ubermuda/boardie/internal/core"
)

// saves is a database whose answer can get lost, or that refuses the attachment.
type saves struct {
	Store
	Cards
	core.Transactor
	refuses, lost error
	begun         func()
}

func (s *saves) InstallID(context.Context) (core.ID, error)                       { return "install", nil }
func (s *saves) CheckCard(_ context.Context, id core.ID) (core.ID, error)         { return id, nil }
func (s *saves) InsertAttachment(context.Context, Attachment) error               { return s.refuses }
func (s *saves) FileAttached(context.Context, core.ID, string, core.Change) error { return nil }
func (s *saves) InTx(ctx context.Context, fn func(context.Context) error) error {
	s.begun()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err := fn(ctx); err != nil {
		return err
	}
	return s.lost
}

// The database can have the attachment even when it looks as if saving failed. Its file has
// to be there then.
func TestAFileStaysWhenItMayBeSaved(t *testing.T) {
	lost := errors.New("lost")
	for name, c := range map[string]struct {
		db    saves
		err   error
		stays bool
	}{
		"saved":                {saves{}, nil, true},
		"the answer got lost":  {saves{lost: lost}, lost, true},
		"the database says no": {saves{refuses: lost}, lost, false},
	} {
		t.Run(name, func(t *testing.T) {
			files := memblob.OpenBucket(nil)
			defer files.Close()
			// The sender goes away while it is saved.
			ctx, cancel := context.WithCancel(core.WithActor(t.Context(), core.Actor{OwnerID: "owner", PersonID: "owner"}))
			c.db.begun = cancel
			s, err := NewService(ctx, &c.db, &c.db, &c.db, files, 1, 0)
			if err != nil {
				t.Fatal(err)
			}
			a, err := s.Add(ctx, "card", nil, "a.txt", bytes.NewReader([]byte("hello")))
			if !errors.Is(err, c.err) {
				t.Fatal(err)
			}
			if there, err := files.Exists(t.Context(), a.Key); err != nil || there != c.stays {
				t.Fatal(there, err)
			}
		})
	}
}
