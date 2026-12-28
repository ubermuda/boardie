package postgres

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/postgres/db"
)

var _ beta.Store = (*DB)(nil)

func (d *DB) Seats(ctx context.Context, now time.Time) (beta.Seats, error) {
	r, err := d.q(ctx).Seats(ctx, &now)
	return beta.Seats{Total: int(r.Total), In: int(r.Joined), Invited: int(r.Invited)}, translate(err, "limit")
}

func (d *DB) SetSeats(ctx context.Context, total int) error {
	return d.q(ctx).SetSeats(ctx, int32(total))
}

func (d *DB) RemoveSeats(ctx context.Context) error { return d.q(ctx).RemoveSeats(ctx) }

func waiting(r db.Waiting) beta.Waiting { return beta.Waiting{ID: r.ID, Email: r.Email, At: r.At} }

func (d *DB) Waiting(ctx context.Context) ([]beta.Waiting, error) {
	rows, err := d.q(ctx).Waiting(ctx)
	return each(rows, err, waiting)
}

func (d *DB) WaitingByEmail(ctx context.Context, email string) (beta.Waiting, error) {
	r, err := d.q(ctx).WaitingByEmail(ctx, email)
	return waiting(r), translate(err, "address")
}

func (d *DB) AddWaiting(ctx context.Context, w beta.Waiting) error {
	return d.q(ctx).AddWaiting(ctx, db.AddWaitingParams{ID: w.ID, Email: w.Email, At: w.At})
}

func (d *DB) RemoveWaiting(ctx context.Context, id core.ID) error {
	return d.q(ctx).RemoveWaiting(ctx, id)
}

func (d *DB) RemoveOldWaiting(ctx context.Context, before time.Time) error {
	return d.q(ctx).RemoveOldWaiting(ctx, before)
}

func (d *DB) InvitedTeams(ctx context.Context) ([]access.Person, error) {
	rows, err := d.q(ctx).InvitedTeams(ctx)
	return each(rows, err, person)
}
