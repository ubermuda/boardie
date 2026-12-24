package postgres

import (
	"context"
	"encoding/json"

	"github.com/ubermuda/boardie/internal/postgres/db"
	"github.com/ubermuda/boardie/internal/updates"
)

var _ updates.Store = (*DB)(nil)

func (d *DB) Updates(ctx context.Context) (updates.State, error) {
	r, err := d.q(ctx).Updates(ctx)
	s := updates.State{Daily: r.Daily, CheckedAt: r.CheckedAt, Dismissed: r.Dismissed}
	if err == nil && r.Latest != nil {
		err = json.Unmarshal(r.Latest, &s.Latest)
	}
	return s, err
}

func (d *DB) SaveUpdates(ctx context.Context, s updates.State) error {
	var latest []byte
	if s.Latest != nil {
		var err error
		if latest, err = json.Marshal(s.Latest); err != nil {
			return err
		}
	}
	return d.q(ctx).SaveUpdates(ctx, db.SaveUpdatesParams{Daily: s.Daily, CheckedAt: s.CheckedAt, Latest: latest, Dismissed: s.Dismissed})
}
