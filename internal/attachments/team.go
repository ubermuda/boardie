package attachments

import (
	"context"
	"errors"
	"io"
	"slices"
	"strings"

	"gocloud.dev/blob"
	"gocloud.dev/gcerrors"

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

// DeleteTeam deletes all files of a team whose boards are gone, at once and for good. That
// includes what they removed before, which would have waited in the trash.
func (s *Service) DeleteTeam(ctx context.Context, owner core.ID) error {
	for {
		cards, err := s.store.CardsGone(ctx, s.ofTeam(owner))
		if err != nil {
			return err
		}
		if len(cards) == 0 {
			break
		}
		for _, c := range cards {
			if err := s.store.DeleteCardAttachments(ctx, c); err != nil {
				return err
			}
		}
	}
	for _, prefix := range []string{s.ofTeam(owner), s.bin + s.ofTeam(owner)} {
		all, _, err := s.under(ctx, prefix)
		if err != nil {
			return err
		}
		for _, o := range all {
			if err := s.files.Delete(ctx, o.Key); err != nil && gcerrors.Code(err) != gcerrors.NotFound {
				return err
			}
		}
	}
	return nil
}

// under lists the files whose key starts with prefix, and what they take.
func (s *Service) under(ctx context.Context, prefix string) (all []*blob.ListObject, size int64, err error) {
	list := s.files.List(&blob.ListOptions{Prefix: prefix})
	for {
		o, err := s.next(ctx, list)
		if errors.Is(err, io.EOF) {
			return all, size, nil
		}
		if err != nil {
			return nil, 0, err
		}
		all, size = append(all, o), size+o.Size+perFile
	}
}

// trimTrash deletes the oldest files that a team removed, see limits.NewKept.
func (s *Service) trimTrash(ctx context.Context, owner core.ID, most int64) (left int64, err error) {
	all, left, err := s.under(ctx, s.bin+s.ofTeam(owner))
	if err != nil {
		return 0, err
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
