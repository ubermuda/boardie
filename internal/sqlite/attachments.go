package sqlite

import (
	"context"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

var _ attachments.Store = (*DB)(nil)

func attachment(r db.Attachment) attachments.Attachment {
	return attachments.Attachment{
		ID: r.ID, CardID: r.CardID, Name: r.Name, Size: r.Size, Type: r.Type, HasPreview: r.HasPreview, CreatedAt: r.CreatedAt, Key: r.FileKey,
	}
}

func (d *DB) Attachments(ctx context.Context, card core.ID) ([]attachments.Attachment, error) {
	rows, err := d.q(ctx).Attachments(ctx, card)
	return each(rows, err, attachment)
}

func (d *DB) Attachment(ctx context.Context, id core.ID) (attachments.Attachment, error) {
	r, err := d.q(ctx).Attachment(ctx, id)
	return attachment(r), translate(err, "attachment")
}

func (d *DB) InsertAttachment(ctx context.Context, a attachments.Attachment) error {
	return translate(d.q(ctx).InsertAttachment(ctx, db.InsertAttachmentParams{
		ID: a.ID, CardID: a.CardID, Name: a.Name, Size: a.Size, Type: a.Type, HasPreview: a.HasPreview, FileKey: a.Key, CreatedAt: a.CreatedAt,
	}), "attachment")
}

func (d *DB) DeleteAttachment(ctx context.Context, id core.ID) error {
	n, err := d.q(ctx).DeleteAttachment(ctx, id)
	if err == nil && n == 0 {
		return core.NotFound("That attachment doesn’t exist.")
	}
	return err
}

func (d *DB) CardsWithAttachments(ctx context.Context, after core.ID) ([]core.ID, error) {
	return d.q(ctx).CardsWithAttachments(ctx, after)
}

func (d *DB) DeleteCardAttachments(ctx context.Context, card core.ID) error {
	return d.q(ctx).DeleteCardAttachments(ctx, card)
}

func (d *DB) UsedFileKeys(ctx context.Context, keys []string) ([]string, error) {
	return d.q(ctx).UsedFileKeys(ctx, keys)
}

func (d *DB) FilesSize(ctx context.Context, owner core.ID, file, preview int64) (int64, error) {
	return d.q(ctx).FilesSize(ctx, db.FilesSizeParams{OwnerID: owner, File: file, Preview: preview})
}

func (d *DB) CardsGone(ctx context.Context, prefix string) ([]core.ID, error) {
	return d.q(ctx).CardsGone(ctx, db.CardsGoneParams{First: prefix, Last: prefix + "\U0010FFFF"})
}

func (d *DB) InstallID(ctx context.Context) (core.ID, error) { return d.q(ctx).InstallID(ctx) }
