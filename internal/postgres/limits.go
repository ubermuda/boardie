package postgres

import (
	"context"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/postgres/db"
)

var _ limits.Store = (*DB)(nil)

func (d *DB) TextSize(ctx context.Context, owner core.ID, row int64) (int64, error) {
	return d.q(ctx).TextSize(ctx, db.TextSizeParams{OwnerID: owner, Row: row})
}

func (d *DB) TrimEvents(ctx context.Context, owner core.ID, most, row int64) (int64, error) {
	size, err := d.q(ctx).EventsSize(ctx, db.EventsSizeParams{OwnerID: owner, Row: row})
	if err != nil || size <= most {
		return size, err
	}
	if err := d.q(ctx).TrimEvents(ctx, db.TrimEventsParams{OwnerID: owner, Row: row, Keep: most / 2}); err != nil {
		return size, err
	}
	return d.q(ctx).EventsSize(ctx, db.EventsSizeParams{OwnerID: owner, Row: row})
}
