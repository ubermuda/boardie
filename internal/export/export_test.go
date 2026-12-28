package export

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"gocloud.dev/blob"
	"gocloud.dev/blob/memblob"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

func TestNames(t *testing.T) {
	for in, want := range map[string]string{
		"a.txt": "a.txt", "../../etc/passwd": "-..-etc-passwd", `C:\x`: "C--x", "con": "_con", "NUL.txt": "_NUL.txt", "Console": "Console",
		"": "_", "...": "_", "end. ": "end", "a\u202egnp.exe": "agnp.exe", "a\x00\nb": "ab", strings.Repeat("é", 300) + ".pdf": strings.Repeat("é", 80) + ".pdf",
	} {
		if got := clean(in); got != want {
			t.Errorf("%q became %q, not %q", in, got, want)
		}
	}
	all := names{}
	for _, want := range []string{"A.txt", "A (2).txt", "A (3).txt"} {
		if got := all.next("A.txt"); got != want {
			t.Errorf("got %q, want %q", got, want)
		}
	}
	if got := all.next("a (2).TXT"); got != "a (2) (2).TXT" {
		t.Error(got)
	}
}

// board has cards of which some are gone by the time they are read, and files that got lost.
type board struct{ files *blob.Bucket }

func (board) Mine(context.Context) ([]core.ID, error) { return []core.ID{"gone", "here"}, nil }
func (board) Whole(_ context.Context, id core.ID) (v boards.Whole, err error) {
	if id == "gone" {
		return v, core.NotFound("gone")
	}
	v.Code, v.Name = "X", "Here"
	v.Lists = []boards.WholeList{{Cards: []core.ID{"gone", "one", "two"}}}
	return v, nil
}
func (board) WholeCard(_ context.Context, id core.ID) (c boards.WholeCard, err error) {
	if id == "gone" {
		return c, core.NotFound("gone")
	}
	c.ID, c.Code = id, "X-"+string(id)
	return c, nil
}
func (board) OnCard(_ context.Context, id core.ID) ([]attachments.Attachment, error) {
	return []attachments.Attachment{{ID: id, Name: "a.txt"}}, nil
}
func (b board) Open(ctx context.Context, id core.ID, _ bool) (a attachments.Attachment, r *blob.Reader, err error) {
	r, err = b.files.NewReader(ctx, string(id), nil)
	return a, r, err
}

func TestWhatIsGoneIsLeftOut(t *testing.T) {
	files := memblob.OpenBucket(nil)
	defer files.Close()
	if err := files.WriteAll(t.Context(), "one", []byte("text"), nil); err != nil {
		t.Fatal(err)
	}
	b := board{files}
	yes := func(context.Context) bool { return true }
	var out bytes.Buffer
	if err := Write(t.Context(), &out, b, b, Account{}, yes); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "missing files.txt") {
		t.Error("it doesn't say which file is missing")
	}
	asked := &writer{still: func(context.Context) bool { return false }, asked: time.Now()}
	if err := asked.check(t.Context()); err != nil {
		t.Error(err)
	}
	asked.asked = time.Now().Add(-often - time.Second)
	if err := asked.check(t.Context()); !errors.Is(err, errEnded) {
		t.Error("it goes on after somebody lost access")
	}
}
