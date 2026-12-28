// Package export writes everything that a person can see to one zip, for them to keep. It
// reads one card at a time, because all of it together can be too much to hold in memory.
package export

import (
	"archive/zip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"time"

	"gocloud.dev/blob"
	"gocloud.dev/gcerrors"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

type Boards interface {
	Mine(ctx context.Context) ([]core.ID, error)
	Whole(ctx context.Context, id core.ID) (boards.Whole, error)
	WholeCard(ctx context.Context, id core.ID) (boards.WholeCard, error)
}

type Files interface {
	OnCard(ctx context.Context, card core.ID) ([]attachments.Attachment, error)
	Open(ctx context.Context, id core.ID, preview bool) (attachments.Attachment, *blob.Reader, error)
}

// Account is what Boardie knows about somebody, besides what is on boards.
type Account struct {
	ExportedAt   time.Time      `json:"exportedAt"`
	From         string         `json:"from"`
	ID           core.ID        `json:"id"`
	Name         string         `json:"name"`
	Color        string         `json:"color"`
	Email        string         `json:"email,omitempty"`
	Password     bool           `json:"password"`
	OIDC         string         `json:"openIdConnect,omitempty"`
	Owner        bool           `json:"owner"`
	CreatedAt    time.Time      `json:"createdAt"`
	LastActiveAt *time.Time     `json:"lastActiveAt,omitempty"`
	Terms        []Agreed       `json:"acceptedTerms,omitempty"`
	Invited      []Invited      `json:"invited"`
	Agents       []access.Agent `json:"agentsAndScripts"`
	Picture      []byte         `json:"-"`
}

// Agreed is a version of the terms that they agreed to.
type Agreed struct {
	Version string    `json:"version"`
	At      time.Time `json:"at"`
}

type Invited struct {
	Name      string    `json:"name"`
	InvitedAt time.Time `json:"invitedAt"`
}

// errEnded is for somebody who lost access while it was written.
var errEnded = errors.New("whoever asked for their data has no access any more")

// often is how long somebody can have lost access before it stops.
const often = 5 * time.Second

type writer struct {
	Boards
	Files
	zip   *zip.Writer
	still func(context.Context) bool
	asked time.Time
	gone  []string // files that aren't there any more
}

// Write writes the zip. After an error it isn't complete, and can't be opened. still says
// whether the person has access.
func Write(ctx context.Context, to io.Writer, b Boards, f Files, a Account, still func(context.Context) bool) error {
	w := &writer{Boards: b, Files: f, zip: zip.NewWriter(to), still: still, asked: time.Now()}
	if err := w.json(ctx, "account.json", a); err != nil {
		return err
	}
	if a.Picture != nil {
		out, err := w.file("picture.jpg", zip.Store, a.ExportedAt)
		if err != nil {
			return err
		}
		if _, err := out.Write(a.Picture); err != nil {
			return err
		}
	}
	all, err := w.Mine(ctx)
	if err != nil {
		return err
	}
	for _, id := range all {
		// What was deleted since, or isn't theirs any more, is left out.
		if err := w.board(ctx, id); err != nil && core.KindOf(err) != core.KindNotFound {
			return err
		}
	}
	if len(w.gone) > 0 {
		out, err := w.file("missing files.txt", zip.Deflate, a.ExportedAt)
		if err != nil {
			return err
		}
		for _, name := range w.gone {
			if _, err := fmt.Fprintln(out, name); err != nil {
				return err
			}
		}
	}
	return w.zip.Close()
}

func (w *writer) check(ctx context.Context) error {
	if time.Since(w.asked) > often {
		if !w.still(ctx) {
			return errEnded
		}
		w.asked = time.Now()
	}
	return ctx.Err()
}

func (w *writer) file(name string, how uint16, at time.Time) (io.Writer, error) {
	return w.zip.CreateHeader(&zip.FileHeader{Name: name, Method: how, Modified: at})
}

func (w *writer) json(ctx context.Context, name string, v any) error {
	out, err := w.file(name, zip.Deflate, core.Now())
	if err != nil {
		return err
	}
	return encode(out, v, "")
}

func encode(out io.Writer, v any, indent string) error {
	e := json.NewEncoder(out)
	e.SetEscapeHTML(false)
	e.SetIndent(indent, "  ")
	return e.Encode(v)
}

// attached is a file, and where it is in the zip.
type attached struct {
	ID        core.ID   `json:"id"`
	Name      string    `json:"name"`
	Size      int64     `json:"size"`
	Type      string    `json:"type"`
	CreatedAt time.Time `json:"createdAt"`
	File      string    `json:"file"`
}

func (w *writer) board(ctx context.Context, id core.ID) error {
	b, err := w.Whole(ctx, id)
	if err != nil {
		return err
	}
	folder := clean(b.Code+" "+b.Name) + "/"
	names, files := names{}, map[core.ID][]attached{}

	out, err := w.file(folder+"board.json", zip.Deflate, core.Now())
	if err != nil {
		return err
	}
	if err := startJSON(out, b); err != nil {
		return err
	}
	first := true
	err = w.cards(ctx, b, func(_ boards.List, c boards.WholeCard) error {
		on, err := w.OnCard(ctx, c.ID)
		if err != nil {
			return err
		}
		for _, f := range on {
			files[c.ID] = append(files[c.ID], attached{ID: f.ID, Name: f.Name, Size: f.Size, Type: f.Type, CreatedAt: f.CreatedAt, File: "files/" + names.next(c.Code+" "+f.Name)})
		}
		if !first {
			if _, err := io.WriteString(out, ","); err != nil {
				return err
			}
		}
		first = false
		return encode(out, cardJSON(c, files[c.ID]), "    ")
	})
	if err != nil {
		return err
	}
	if _, err := io.WriteString(out, "  ]\n}\n"); err != nil {
		return err
	}

	// A second time, because a zip has one file after the other.
	if out, err = w.file(folder+"board.md", zip.Deflate, core.Now()); err != nil {
		return err
	}
	if err := startText(out, b); err != nil {
		return err
	}
	var in core.ID
	err = w.cards(ctx, b, func(l boards.List, c boards.WholeCard) error {
		if in != l.ID {
			in = l.ID
			if err := listText(out, l); err != nil {
				return err
			}
		}
		return cardText(out, c, files[c.ID])
	})
	if err != nil {
		return err
	}

	for _, l := range b.Lists {
		for _, c := range l.Cards {
			for _, f := range files[c] {
				if err := w.copy(ctx, folder+f.File, f); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

// cards goes through those that are still there.
func (w *writer) cards(ctx context.Context, b boards.Whole, do func(boards.List, boards.WholeCard) error) error {
	one := func(l boards.List, id core.ID) error {
		if err := w.check(ctx); err != nil {
			return err
		}
		part, end := room.Part(ctx)
		defer end()
		c, err := w.WholeCard(part, id)
		if err == nil {
			err = do(l, c)
		}
		if core.KindOf(err) == core.KindNotFound {
			return nil
		}
		return err
	}
	for _, l := range b.Lists {
		for _, id := range l.Cards {
			if err := one(l.List, id); err != nil {
				return err
			}
		}
	}
	return nil
}

func (w *writer) copy(ctx context.Context, name string, f attached) error {
	if err := w.check(ctx); err != nil {
		return err
	}
	_, from, err := w.Open(ctx, f.ID, false)
	if core.KindOf(err) == core.KindNotFound || gcerrors.Code(err) == gcerrors.NotFound {
		w.gone = append(w.gone, name)
		return nil
	}
	if err != nil {
		return err
	}
	defer from.Close()
	// Most files are pictures and such, which don't get smaller.
	out, err := w.file(name, zip.Store, f.CreatedAt)
	if err == nil {
		_, err = io.Copy(out, from)
	}
	return err
}
