package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/alexedwards/scs/v2"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

var _ access.Store = (*DB)(nil)

func (d *DB) Account(ctx context.Context) (access.Account, error) {
	r, err := d.q(ctx).Account(ctx)
	return access.Account{
		OwnerID: r.OwnerID, Email: r.Email, PasswordHash: r.PasswordHash, LocalSignIn: access.LocalSignIn(r.LocalSignIn), HiddenIsLocal: r.HiddenIsLocal,
		OIDCIssuer: r.OidcIssuer, OIDCSubject: r.OidcSubject, CreatedAt: r.CreatedAt,
	}, translate(err, "account")
}

func (d *DB) InsertAccount(ctx context.Context, a access.Account) error {
	return translate(d.q(ctx).InsertAccount(ctx, db.InsertAccountParams{
		OwnerID: a.OwnerID, Email: a.Email, PasswordHash: a.PasswordHash, LocalSignIn: string(a.LocalSignIn), HiddenIsLocal: a.HiddenIsLocal,
		OidcIssuer: a.OIDCIssuer, OidcSubject: a.OIDCSubject, CreatedAt: a.CreatedAt,
	}), "account")
}

func (d *DB) UpdateAccount(ctx context.Context, a access.Account) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		return 1, q.UpdateAccount(ctx, db.UpdateAccountParams{
			Email: a.Email, PasswordHash: a.PasswordHash, LocalSignIn: string(a.LocalSignIn), HiddenIsLocal: a.HiddenIsLocal,
			OidcIssuer: a.OIDCIssuer, OidcSubject: a.OIDCSubject,
		})
	})
}

func (d *DB) EndSessions(ctx context.Context) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) { return q.EndSessions(ctx) })
}

func (d *DB) AddResetLink(ctx context.Context, hash []byte, until, now time.Time) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).PruneResetLinks(ctx, now); err != nil {
			return err
		}
		return d.q(ctx).AddResetLink(ctx, db.AddResetLinkParams{Hash: hash, Until: until})
	})
}

func (d *DB) HasResetLink(ctx context.Context, hash []byte, now time.Time) (bool, error) {
	return d.q(ctx).HasResetLink(ctx, db.HasResetLinkParams{Hash: hash, Now: now})
}

func (d *DB) DeleteResetLinks(ctx context.Context) error { return d.q(ctx).DeleteResetLinks(ctx) }

func (d *DB) Secret(ctx context.Context, name string, fresh []byte) ([]byte, error) {
	return d.q(ctx).Secret(ctx, db.SecretParams{Name: name, Value: fresh})
}

func agent(r db.Agent) access.Agent {
	return access.Agent{ID: r.ID, Name: r.Name, Color: r.Color, Icon: r.Icon, Kind: r.Kind, KeyEnding: r.KeyEnding, CreatedAt: r.CreatedAt, LastActiveAt: r.LastActiveAt, ReadOnly: r.ReadOnly, Paused: r.Paused}
}

func (d *DB) Agents(ctx context.Context, owner core.ID) ([]access.Agent, error) {
	rows, err := d.q(ctx).Agents(ctx, owner)
	return each(rows, err, agent)
}

func (d *DB) Agent(ctx context.Context, id core.ID) (core.ID, access.Agent, error) {
	r, err := d.q(ctx).Agent(ctx, id)
	return r.OwnerID, agent(r), translate(err, "agent or script")
}

func (d *DB) AgentByKey(ctx context.Context, keyHash []byte) (core.ID, access.Agent, error) {
	r, err := d.q(ctx).AgentByKey(ctx, keyHash)
	return r.OwnerID, agent(r), translate(err, "agent or script")
}

func (d *DB) InsertAgent(ctx context.Context, owner core.ID, a access.Agent, keyHash []byte) error {
	return translate(d.q(ctx).InsertAgent(ctx, db.InsertAgentParams{
		ID: a.ID, OwnerID: owner, Name: a.Name, Color: a.Color, Icon: a.Icon, Kind: a.Kind, KeyHash: keyHash, KeyEnding: a.KeyEnding, CreatedAt: a.CreatedAt, ReadOnly: a.ReadOnly,
	}), "agent or script")
}

func (d *DB) RenameAgent(ctx context.Context, id core.ID, name string) error {
	return d.q(ctx).RenameAgent(ctx, db.RenameAgentParams{ID: id, Name: name})
}

func (d *DB) SetAgentIcon(ctx context.Context, id core.ID, icon string) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).SetAgentIcon(ctx, db.SetAgentIconParams{ID: id, Icon: icon}); err != nil {
			return err
		}
		return d.q(ctx).SetCommentIcons(ctx, db.SetCommentIconsParams{AuthorAgent: &id, AuthorIcon: icon})
	})
}

func (d *DB) SetAgentReadOnly(ctx context.Context, id core.ID, readOnly bool) error {
	return d.q(ctx).SetAgentReadOnly(ctx, db.SetAgentReadOnlyParams{ID: id, ReadOnly: readOnly})
}

func (d *DB) SetAgentPaused(ctx context.Context, id core.ID, paused bool) error {
	return d.q(ctx).SetAgentPaused(ctx, db.SetAgentPausedParams{ID: id, Paused: paused})
}

func (d *DB) DeleteAgent(ctx context.Context, owner, id core.ID) error {
	n, err := d.q(ctx).DeleteAgent(ctx, db.DeleteAgentParams{OwnerID: owner, ID: id})
	if err == nil && n == 0 {
		return core.NotFound("That agent or script isn’t connected.")
	}
	return err
}

func (d *DB) TouchAgent(ctx context.Context, id core.ID, at time.Time) error {
	return d.q(ctx).TouchAgent(ctx, db.TouchAgentParams{ID: id, LastActiveAt: &at})
}

// Sessions keeps browser sessions, in the form the scs library expects.
type Sessions struct{ d *DB }

func (d *DB) Sessions() scs.CtxStore { return Sessions{d} }

func (s Sessions) FindCtx(ctx context.Context, token string) ([]byte, bool, error) {
	b, err := s.d.q(ctx).FindSession(ctx, db.FindSessionParams{Token: token, Now: time.Now()})
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	return b, err == nil, err
}

func (s Sessions) CommitCtx(ctx context.Context, token string, b []byte, expires time.Time) error {
	return s.d.q(ctx).SaveSession(ctx, db.SaveSessionParams{Token: token, Data: b, Expires: expires})
}

func (s Sessions) DeleteCtx(ctx context.Context, token string) error {
	return s.d.ending(ctx, func(q *db.Queries) (int64, error) { return q.DeleteSession(ctx, token) })
}

func (s Sessions) Find(token string) ([]byte, bool, error) {
	return s.FindCtx(context.Background(), token)
}

func (s Sessions) Commit(token string, b []byte, expires time.Time) error {
	return s.CommitCtx(context.Background(), token, b, expires)
}

func (s Sessions) Delete(token string) error { return s.DeleteCtx(context.Background(), token) }

// PruneSessions removes expired sessions.
func (d *DB) PruneSessions(ctx context.Context) error { return d.q(ctx).PruneSessions(ctx, time.Now()) }
