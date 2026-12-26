// Package attachments keeps the files that are on cards, in a folder or in S3.
package attachments

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"gocloud.dev/blob"

	"github.com/ubermuda/boardie/internal/core"
)

// Attachment is a file on a card.
type Attachment struct {
	ID         core.ID   `json:"id"`
	CardID     core.ID   `json:"cardId"`
	Name       string    `json:"name"`
	Size       int64     `json:"size" doc:"In bytes"`
	Type       string    `json:"type" doc:"Media type, found by looking at the file"`
	HasPreview bool      `json:"hasPreview" doc:"It is an image with a small version"`
	CreatedAt  time.Time `json:"createdAt"`
	Key        string    `json:"-"` // where the file is kept
}

// Store is what this module needs from a database.
type Store interface {
	Attachments(ctx context.Context, card core.ID) ([]Attachment, error)
	// Attachment returns a core not-found error when there is none.
	Attachment(ctx context.Context, id core.ID) (Attachment, error)
	InsertAttachment(ctx context.Context, a Attachment) error
	DeleteAttachment(ctx context.Context, id core.ID) error

	// CardsWithAttachments lists some cards at a time, in the order of their IDs.
	CardsWithAttachments(ctx context.Context, after core.ID) ([]core.ID, error)
	DeleteCardAttachments(ctx context.Context, card core.ID) error
	UsedFileKeys(ctx context.Context, keys []string) ([]string, error)
}

// Cards is what this module needs from the boards.
type Cards interface {
	OwnsCard(ctx context.Context, ref core.ID) (core.ID, error)
	CheckCard(ctx context.Context, ref core.ID) (core.ID, error)
	FileAttached(ctx context.Context, card core.ID, name string, change core.Change) error
	FileRemoved(ctx context.Context, card core.ID, name string, change core.Change) error
	ExistingCards(ctx context.Context, ids []core.ID) ([]core.ID, error)
}

type Service struct {
	store Store
	tx    core.Transactor
	cards Cards
	files *blob.Bucket
	most  int64 // bytes
	turn  chan struct{}
}

func NewService(store Store, tx core.Transactor, cards Cards, files *blob.Bucket, mostMB int64) *Service {
	return &Service{store: store, tx: tx, cards: cards, files: files, most: mostMB << 20, turn: make(chan struct{}, 1)}
}

// Only this module's files are under here, so nothing else is ever cleaned up.
const under = "attachments/"

func previewKey(key string) string { return key + ".preview.jpg" }

func (s *Service) OnCard(ctx context.Context, card core.ID) ([]Attachment, error) {
	id, err := s.cards.OwnsCard(ctx, card)
	if err != nil {
		return nil, err
	}
	return s.store.Attachments(ctx, id)
}

// cleanName keeps the last part of a path, without anything that can't be
// shown.
func cleanName(name string) string {
	name = filepath.Base(strings.ReplaceAll(name, `\`, "/"))
	name = strings.Join(strings.FieldsFunc(name, func(r rune) bool { return r < ' ' || r == 0x7f }), " ")
	if name = strings.TrimSpace(strings.ToValidUTF8(name, "")); name == "" || name == "." || name == "/" {
		return "file"
	}
	if r := []rune(name); len(r) > 200 {
		ext := []rune(filepath.Ext(name))
		if len(ext) > 20 {
			ext = nil
		}
		return string(r[:200-len(ext)]) + string(ext)
	}
	return name
}

// Add puts a file on a card.
func (s *Service) Add(ctx context.Context, card core.ID, id *core.ID, name string, file io.ReadSeeker) (a Attachment, err error) {
	size, err := file.Seek(0, io.SeekEnd)
	if err != nil {
		return a, err
	}
	if size > s.most {
		return a, core.TooLarge("That file is over the %d MB limit.", s.most>>20)
	}
	if card, err = s.cards.CheckCard(ctx, card); err != nil {
		return a, err
	}
	a = Attachment{CardID: card, Name: cleanName(name), Size: size, CreatedAt: core.Now(), Key: under + string(core.NewID())}
	if a.ID, err = core.OrNew(id); err != nil {
		return a, err
	}
	head := make([]byte, 512)
	if _, err = file.Seek(0, io.SeekStart); err != nil {
		return a, err
	}
	n, err := io.ReadFull(file, head)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
		return a, err
	}
	a.Type = http.DetectContentType(head[:n])
	if _, err = file.Seek(0, io.SeekStart); err != nil {
		return a, err
	}
	kept := false
	defer func() {
		if !kept {
			s.remove(ctx, a)
		}
	}()
	if err = s.files.Upload(ctx, a.Key, file, &blob.WriterOptions{ContentType: a.Type}); err != nil {
		return a, err
	}
	if a.HasPreview, err = s.makePreview(ctx, a, file); err != nil {
		return a, err
	}
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.cards.FileAttached(ctx, card, a.Name, core.Set("attachment", a.ID, a)); err != nil {
			return err
		}
		return s.store.InsertAttachment(ctx, a)
	})
	kept = err == nil
	return a, err
}

func (s *Service) Delete(ctx context.Context, id core.ID) error {
	var a Attachment
	err := s.tx.InTx(ctx, func(ctx context.Context) (err error) {
		if a, err = s.find(ctx, id); err != nil {
			return err
		}
		if err := s.cards.FileRemoved(ctx, a.CardID, a.Name, core.Gone("attachment", a.ID)); err != nil {
			return err
		}
		return s.store.DeleteAttachment(ctx, a.ID)
	})
	if err == nil {
		s.remove(ctx, a)
	}
	return err
}

// find returns an attachment the actor can see.
func (s *Service) find(ctx context.Context, id core.ID) (Attachment, error) {
	a, err := s.store.Attachment(ctx, id)
	if err != nil {
		return a, err
	}
	if _, err := s.cards.OwnsCard(ctx, a.CardID); err != nil {
		if core.KindOf(err) == core.KindNotFound {
			err = core.NotFound("That attachment doesn’t exist.")
		}
		return Attachment{}, err
	}
	return a, nil
}

// Open returns a file, or its preview. The caller closes it.
func (s *Service) Open(ctx context.Context, id core.ID, preview bool) (Attachment, *blob.Reader, error) {
	a, err := s.find(ctx, id)
	if err != nil {
		return a, nil, err
	}
	key := a.Key
	if preview {
		if !a.HasPreview {
			return a, nil, core.NotFound("That file has no preview.")
		}
		key = previewKey(a.Key)
	}
	r, err := s.files.NewReader(ctx, key, nil)
	return a, r, err
}

// remove deletes the stored files. What it misses, Sweep finds later.
func (s *Service) remove(ctx context.Context, a Attachment) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	s.files.Delete(ctx, a.Key)
	if a.HasPreview {
		s.files.Delete(ctx, previewKey(a.Key))
	}
}

// Sweep removes attachments of deleted cards, and files that nothing uses. New
// files are left alone, because they may still be on their way to a card.
func (s *Service) Sweep(ctx context.Context) error {
	after := core.ID("00000000-0000-0000-0000-000000000000")
	for {
		cards, err := s.store.CardsWithAttachments(ctx, after)
		if err != nil {
			return err
		}
		if len(cards) == 0 {
			break
		}
		after = cards[len(cards)-1]
		there, err := s.cards.ExistingCards(ctx, cards)
		if err != nil {
			return err
		}
		for _, c := range cards {
			if slices.Contains(there, c) {
				continue
			}
			gone, err := s.store.Attachments(ctx, c)
			if err != nil {
				return err
			}
			if err := s.store.DeleteCardAttachments(ctx, c); err != nil {
				return err
			}
			for _, a := range gone {
				s.remove(ctx, a)
			}
		}
	}
	return s.sweepFiles(ctx, time.Now().Add(-24*time.Hour))
}

func (s *Service) sweepFiles(ctx context.Context, before time.Time) error {
	list := s.files.List(&blob.ListOptions{Prefix: under})
	var batch []string
	flush := func() error {
		if len(batch) == 0 {
			return nil
		}
		keys := make([]string, len(batch))
		for i, k := range batch {
			keys[i] = strings.TrimSuffix(k, ".preview.jpg")
		}
		used, err := s.store.UsedFileKeys(ctx, keys)
		if err != nil {
			return err
		}
		for i, k := range batch {
			if !slices.Contains(used, keys[i]) {
				if err := s.files.Delete(ctx, k); err != nil {
					return err
				}
				slog.Info("removed a file that nothing used", "file", k)
			}
		}
		batch = batch[:0]
		return nil
	}
	for {
		o, err := list.Next(ctx)
		if errors.Is(err, io.EOF) {
			return flush()
		}
		if err != nil {
			return err
		}
		if !o.ModTime.Before(before) {
			continue
		}
		if batch = append(batch, o.Key); len(batch) == 200 {
			if err := flush(); err != nil {
				return err
			}
		}
	}
}
