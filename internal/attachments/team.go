package attachments

import (
	"context"
	"errors"
	"io"
	"slices"
	"strings"

	"gocloud.dev/blob"

	"github.com/ubermuda/boardie/internal/core"
)

func (s *Service) ofTeam(owner core.ID) string { return s.own + string(owner) + "/" }

// teamOf returns whose file it is, or "" for one from before that was in the key.
func (s *Service) teamOf(key string) core.ID {
	rest, _ := strings.CutPrefix(key, s.own)
	owner, _, ok := strings.Cut(rest, "/")
	if !ok || rest == key {
		return ""
	}
	return core.ID(owner)
}

// Size is what the files of a team count for, also those of cards that were just deleted. Unlike
// measure, it changes nothing.
func (s *Service) Size(ctx context.Context, owner core.ID) (int64, error) {
	return s.store.FilesSize(ctx, owner, perFile, perPreview)
}

// measure returns what the files of a team take. Those of deleted cards go first, so there is
// room as soon as somebody deletes a card.
func (s *Service) measure(ctx context.Context, owner core.ID) (int64, error) {
	for {
		cards, err := s.store.CardsGone(ctx, s.ofTeam(owner))
		if err != nil {
			return 0, err
		}
		if len(cards) == 0 {
			return s.store.FilesSize(ctx, owner, perFile, perPreview)
		}
		for _, c := range cards {
			if err := s.dropFiles(ctx, c); err != nil {
				return 0, err
			}
		}
	}
}

// trimTrash deletes the oldest files that a team removed, see limits.NewKept.
func (s *Service) trimTrash(ctx context.Context, owner core.ID, most int64) (left int64, err error) {
	var all []*blob.ListObject
	list := s.files.List(&blob.ListOptions{Prefix: s.bin + s.ofTeam(owner)})
	for {
		o, err := s.next(ctx, list)
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return 0, err
		}
		all, left = append(all, o), left+o.Size+perFile
	}
	if left <= most {
		return left, nil
	}
	slices.SortFunc(all, func(a, b *blob.ListObject) int { return a.ModTime.Compare(b.ModTime) })
	for _, o := range all {
		if left <= most/2 {
			break
		}
		if err := s.files.Delete(ctx, o.Key); err != nil {
			return left, err
		}
		left -= o.Size + perFile
	}
	return left, nil
}
