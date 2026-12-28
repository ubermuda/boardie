package postgres

import (
	"context"

	"github.com/ubermuda/boardie/internal/beta"
)

var _ beta.Store = (*DB)(nil)

func (d *DB) Seats(ctx context.Context) (beta.Seats, error) {
	r, err := d.q(ctx).Seats(ctx)
	return beta.Seats{Total: int(r.Total), Taken: int(r.Taken)}, translate(err, "limit")
}

func (d *DB) SetSeats(ctx context.Context, total int) error {
	return d.q(ctx).SetSeats(ctx, int32(total))
}

func (d *DB) RemoveSeats(ctx context.Context) error { return d.q(ctx).RemoveSeats(ctx) }
