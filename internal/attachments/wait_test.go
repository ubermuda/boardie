package attachments

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"
	"time"

	"gocloud.dev/blob"
	"gocloud.dev/blob/driver"
	"gocloud.dev/gcerrors"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

// silent is a storage that never answers.
type silent struct{ driver.Bucket }

func (silent) ListPaged(ctx context.Context, _ *driver.ListOptions) (*driver.ListPage, error) {
	<-ctx.Done()
	return nil, ctx.Err()
}
func (silent) ErrorCode(error) gcerrors.ErrorCode { return gcerrors.Unknown }
func (silent) Close() error                       { return nil }

type noCards struct{ Store }

func (noCards) CardsWithAttachments(context.Context, core.ID) ([]core.ID, error) { return nil, nil }

func TestCleaningUpEndsWhenTheStorageDoesNotAnswer(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		files := blob.NewBucket(silent{})
		defer files.Close()
		s := &Service{store: noCards{}, files: files, own: under + "install/", bin: trash + "install/"}
		began := time.Now()
		if err := s.Sweep(t.Context()); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatal(err)
		}
		if took := time.Since(began); took > patience {
			t.Fatal(took)
		}
	})
}

// Somebody who adds many pictures at once doesn't keep others waiting for all of them.
func TestPicturesTakeTurns(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := &Service{turn: make(chan struct{}, 1), mine: room.Lanes{Most: 1, Wait: time.Hour}}
		var order []string
		open := func(who core.ID) {
			done, err := s.wait(core.WithActor(t.Context(), core.Actor{OwnerID: who, PersonID: who}))
			if err != nil {
				t.Error(err)
				return
			}
			time.Sleep(time.Second)
			order = append(order, string(who))
			done()
		}
		for range 5 {
			go open("ann")
		}
		synctest.Wait()
		go open("bob")
		time.Sleep(time.Minute)
		if len(order) != 6 || order[1] != "bob" && order[2] != "bob" {
			t.Fatal(order)
		}
	})
}
