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
	"gocloud.dev/gcerrors"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/room"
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
	// CardsGone lists some cards that no longer exist, but still have files whose key starts
	// with prefix.
	CardsGone(ctx context.Context, prefix string) ([]core.ID, error)
	// FilesSize adds up the files on all cards of a team, with some bytes more for each file
	// and each preview.
	FilesSize(ctx context.Context, owner core.ID, file, preview int64) (int64, error)
	// InstallID is never the same in two databases, unless one is a backup of the other.
	InstallID(ctx context.Context) (core.ID, error)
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
	own   string // what the keys of files from this install start with
	bin   string // where they go when nothing uses them any more
	most  int64  // bytes
	turn  chan struct{}
	mine  room.Lanes    // so that nobody has more than one picture waiting for a turn
	team  *limits.Limit // for all files of a team
	trash *limits.Kept  // and for what they removed
}

// NewService takes the most for one file, and for all files of a team. 0 is no limit for those.
func NewService(ctx context.Context, store Store, tx core.Transactor, cards Cards, files *blob.Bucket, mostMB, teamMB int64) (*Service, error) {
	id, err := store.InstallID(ctx)
	if err != nil {
		return nil, err
	}
	s := &Service{
		store: store, tx: tx, cards: cards, files: files, most: mostMB << 20, turn: make(chan struct{}, 1), mine: room.Lanes{Most: 1, Wait: 10 * time.Minute, Full: core.Busy("The server is busy with other pictures. Try again in a moment.")},
		own: under + string(id) + "/", bin: trash + string(id) + "/",
	}
	full := core.TooLarge("There is no room for this file. All files together can take %s. Remove some first.", limits.MB(teamMB))
	s.team, s.trash = limits.New(teamMB<<20, full, s.measure), limits.NewKept(teamMB<<20, s.trimTrash)
	return s, nil
}

// The files of an install are in attachments/<its ID>/<owner>/. Another database, such as an
// empty or an old one, can be started with the same files. It has another ID, so it
// leaves alone what it doesn't know. The owner tells whose a file is
// once its card is gone, and is missing in older keys. Files from before 0.13 have no ID in their key, and
// nobody knows whose they are, so they only go together with their attachment.
//
// Nothing is deleted at once: it waits in trash/<ID of who put it there>/<key>.
const (
	under = "attachments/"
	trash = "trash/"

	keepFresh = 24 * time.Hour      // for a file that nothing uses yet
	keepTrash = 30 * 24 * time.Hour // for a file that nothing uses any more

	// What a file and a preview take besides the size of the file. The disk gives out blocks
	// of 4 KB, and most previews are smaller than this.
	perFile    = 4 << 10
	perPreview = 32 << 10
)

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
	actor, err := core.ActorFrom(ctx)
	if err != nil {
		return a, err
	}
	a = Attachment{CardID: card, Name: cleanName(name), Size: size, CreatedAt: core.Now(), Key: s.ofTeam(actor.OwnerID) + string(core.NewID())}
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
	takes := size + perFile
	if IsPicture(a.Type) {
		takes += perPreview
	}
	done, err := s.team.Take(ctx, actor.OwnerID, takes)
	if err != nil {
		return a, err
	}
	kept := false
	defer func() {
		done(kept)
		if !kept {
			s.undo(ctx, a)
		}
	}()
	if err = s.files.Upload(ctx, a.Key, file, &blob.WriterOptions{ContentType: a.Type}); err != nil {
		return a, err
	}
	if a.HasPreview, err = s.makePreview(ctx, a, file); err != nil {
		return a, err
	}
	// The file is there, so this no longer ends when the sender goes away.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	return a, s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.cards.FileAttached(ctx, card, a.Name, core.Set("attachment", a.ID, a)); err != nil {
			return err
		}
		if err := s.store.InsertAttachment(ctx, a); err != nil {
			return err
		}
		// From here on the database can have it, even if its answer gets lost. When it
		// doesn't, Sweep finds the file.
		kept = true
		return nil
	})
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

// undo deletes the files of an attachment that was never saved.
func (s *Service) undo(ctx context.Context, a Attachment) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	s.files.Delete(ctx, a.Key)
	s.files.Delete(ctx, previewKey(a.Key))
}

// remove puts the stored files in the trash. The attachment is gone already, so a
// failure is only logged.
func (s *Service) remove(ctx context.Context, a Attachment) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	keys := []string{a.Key}
	if a.HasPreview {
		keys = append(keys, previewKey(a.Key))
	}
	for _, k := range keys {
		if err := s.move(ctx, k, s.bin+k); err != nil {
			slog.Warn("putting a file in the trash failed", "file", k, "error", err)
		}
	}
	if owner := s.teamOf(a.Key); owner != "" {
		if err := s.trash.Added(ctx, owner, a.Size+int64(len(keys))*perFile); err != nil {
			slog.Warn("removing old files from the trash failed", "error", err)
		}
	}
}

// move is a copy, so the file counts as new in its new place. One that isn't there is
// no error.
func (s *Service) move(ctx context.Context, from, to string) error {
	err := s.files.Copy(ctx, to, from, nil)
	if err == nil {
		err = s.files.Delete(ctx, from)
	}
	if gcerrors.Code(err) == gcerrors.NotFound {
		return nil
	}
	return err
}

// Sweep removes attachments of deleted cards, and files that nothing uses. New
// files are left alone, because they may still be on their way to a card. Files in the
// trash come back when they are used after all, which happens after a backup of the
// database is restored.
func (s *Service) Sweep(ctx context.Context) error {
	if err := s.sweepCards(ctx); err != nil {
		return err
	}
	now := time.Now()
	err := s.eachFile(ctx, s.own, func(o *blob.ListObject, used bool) error {
		if used || !o.ModTime.Before(now.Add(-keepFresh)) {
			return nil
		}
		slog.Info("nothing uses a file, so it goes in the trash", "file", o.Key)
		ctx, cancel := context.WithTimeout(ctx, patience)
		defer cancel()
		return s.move(ctx, o.Key, s.bin+o.Key)
	})
	if err != nil {
		return err
	}
	return s.eachFile(ctx, trash, func(o *blob.ListObject, used bool) error {
		ctx, cancel := context.WithTimeout(ctx, patience)
		defer cancel()
		switch {
		case used:
			slog.Info("a file is used again, so it comes back from the trash", "file", o.Key)
			return s.move(ctx, o.Key, original(o.Key))
		case strings.HasPrefix(o.Key, s.bin) && o.ModTime.Before(now.Add(-keepTrash)):
			return s.files.Delete(ctx, o.Key)
		}
		return nil
	})
}

func (s *Service) sweepCards(ctx context.Context) error {
	after := core.ID("00000000-0000-0000-0000-000000000000")
	for {
		cards, err := s.store.CardsWithAttachments(ctx, after)
		if err != nil || len(cards) == 0 {
			return err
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
			if err := s.dropFiles(ctx, c); err != nil {
				return err
			}
		}
	}
}

// dropFiles removes the attachments of a deleted card.
func (s *Service) dropFiles(ctx context.Context, card core.ID) error {
	gone, err := s.store.Attachments(ctx, card)
	if err != nil {
		return err
	}
	if err := s.store.DeleteCardAttachments(ctx, card); err != nil {
		return err
	}
	for _, a := range gone {
		s.remove(ctx, a)
	}
	return nil
}

// original is the key that a file had before it went in the trash.
func original(key string) string {
	if in, ok := strings.CutPrefix(key, trash); ok {
		_, key, _ = strings.Cut(in, "/")
	}
	return key
}

// next is the next file of a list, unless the storage takes too long.
func (s *Service) next(ctx context.Context, list *blob.ListIterator) (*blob.ListObject, error) {
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	return list.Next(ctx)
}

// patience is how long cleaning up waits for the storage to do one thing. One that never
// answers would stop it until a restart.
const patience = 5 * time.Minute

// eachFile goes through the files whose key starts with prefix, and says whether an
// attachment uses each of them.
func (s *Service) eachFile(ctx context.Context, prefix string, do func(o *blob.ListObject, used bool) error) error {
	list := s.files.List(&blob.ListOptions{Prefix: prefix})
	for {
		var batch []*blob.ListObject
		var keys []string
		for len(batch) < 200 {
			o, err := s.next(ctx, list)
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				return err
			}
			batch, keys = append(batch, o), append(keys, strings.TrimSuffix(original(o.Key), ".preview.jpg"))
		}
		if len(batch) == 0 {
			return nil
		}
		used, err := s.store.UsedFileKeys(ctx, keys)
		if err != nil {
			return err
		}
		for i, o := range batch {
			if err := do(o, slices.Contains(used, keys[i])); err != nil {
				return err
			}
		}
	}
}
