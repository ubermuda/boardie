package sqlite

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/oauth"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

var _ oauth.Store = (*DB)(nil)

// SaveClient also makes room by removing old ones that were never approved.
func (d *DB) SaveClient(ctx context.Context, id string, metadata []byte, at time.Time) error {
	q := d.q(ctx)
	if err := q.InsertOAuthClient(ctx, db.InsertOAuthClientParams{ID: id, Metadata: metadata, CreatedAt: at}); err != nil {
		return err
	}
	return q.PruneOAuthClients(ctx, at.AddDate(0, 0, -30))
}

func (d *DB) Client(ctx context.Context, id string) ([]byte, time.Time, error) {
	r, err := d.q(ctx).OAuthClient(ctx, id)
	return r.Metadata, r.CreatedAt, translate(err, "client")
}

func (d *DB) ApproveClient(ctx context.Context, id string) error {
	return d.q(ctx).ApproveOAuthClient(ctx, id)
}

// SaveRequest also makes room by removing old ones.
func (d *DB) SaveRequest(ctx context.Context, id, query string, until time.Time) error {
	q := d.q(ctx)
	if err := q.InsertOAuthRequest(ctx, db.InsertOAuthRequestParams{ID: id, Query: query, ExpiresAt: until}); err != nil {
		return err
	}
	return q.PruneOAuthRequests(ctx, time.Now())
}

func (d *DB) Request(ctx context.Context, id string) (string, error) {
	q, err := d.q(ctx).OAuthRequest(ctx, db.OAuthRequestParams{ID: id, Now: time.Now()})
	return q, translate(err, "request")
}

func (d *DB) EndRequest(ctx context.Context, id string) error {
	return found(d.q(ctx).DeleteOAuthRequest(ctx, db.DeleteOAuthRequestParams{ID: id, Now: time.Now()}))
}

// found gives a not-found error when nothing was changed.
func found(n int64, err error) error {
	if err == nil && n == 0 {
		return core.NotFound("That doesn’t exist.")
	}
	return err
}

func (d *DB) InsertGrant(ctx context.Context, g oauth.Grant) error {
	return d.q(ctx).InsertOAuthGrant(ctx, db.InsertOAuthGrantParams{
		Kind: g.Kind, Signature: g.Signature, RequestID: g.RequestID, ClientID: g.ClientID, AgentID: g.AgentID,
		Data: g.Data, ExpiresAt: g.Expires,
	})
}

func (d *DB) Grant(ctx context.Context, kind, signature string) (oauth.Grant, error) {
	r, err := d.q(ctx).OAuthGrant(ctx, db.OAuthGrantParams{Kind: kind, Signature: signature})
	return oauth.Grant{
		Kind: r.Kind, Signature: r.Signature, RequestID: r.RequestID, ClientID: r.ClientID, AgentID: r.AgentID,
		Data: r.Data, Active: r.Active, Expires: r.ExpiresAt,
	}, translate(err, "grant")
}

func (d *DB) UpdateGrant(ctx context.Context, kind, signature string, data []byte) error {
	return found(d.q(ctx).UpdateOAuthGrant(ctx, db.UpdateOAuthGrantParams{Kind: kind, Signature: signature, Data: data}))
}

func (d *DB) DeleteGrant(ctx context.Context, kind, signature string) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		return q.DeleteOAuthGrant(ctx, db.DeleteOAuthGrantParams{Kind: kind, Signature: signature})
	})
}

func (d *DB) UseGrant(ctx context.Context, kind, signature string) error {
	return found(d.q(ctx).UseOAuthGrant(ctx, db.UseOAuthGrantParams{Kind: kind, Signature: signature}))
}

func (d *DB) EndGrants(ctx context.Context, kind, requestID string) error {
	return d.q(ctx).EndOAuthGrants(ctx, db.EndOAuthGrantsParams{Kind: kind, RequestID: requestID})
}

func (d *DB) DeleteGrants(ctx context.Context, kind, requestID string) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		return q.DeleteOAuthGrants(ctx, db.DeleteOAuthGrantsParams{Kind: kind, RequestID: requestID})
	})
}

func (d *DB) UseChallenge(ctx context.Context, clientID, challenge string, until time.Time) error {
	n, err := d.q(ctx).UseOAuthChallenge(ctx, db.UseOAuthChallengeParams{ClientID: clientID, Challenge: challenge, ExpiresAt: until, Now: time.Now()})
	if err == nil && n == 0 {
		return core.Conflict("That challenge was used before.")
	}
	return err
}

func (d *DB) SaveDocument(ctx context.Context, doc oauth.Document) error {
	return d.q(ctx).SaveOAuthDocument(ctx, db.SaveOAuthDocumentParams{ID: doc.ID, Domain: doc.Domain, Record: doc.Record, ExpiresAt: doc.Expires})
}

func (d *DB) Document(ctx context.Context, id string) ([]byte, error) {
	b, err := d.q(ctx).OAuthDocument(ctx, id)
	return b, translate(err, "document")
}

func (d *DB) DeleteDocument(ctx context.Context, id string) error {
	return d.q(ctx).DeleteOAuthDocument(ctx, id)
}

func (d *DB) PruneDocuments(ctx context.Context, before time.Time) error {
	return d.q(ctx).PruneOAuthDocuments(ctx, before)
}

func (d *DB) EndClient(ctx context.Context, clientID string) error {
	return d.q(ctx).EndOAuthClient(ctx, clientID)
}

func (d *DB) CountDocuments(ctx context.Context, domain string) (int, error) {
	n, err := d.q(ctx).CountOAuthDocuments(ctx, domain)
	return int(n), err
}

// PruneOAuth removes what has expired.
func (d *DB) PruneOAuth(ctx context.Context) error {
	q, now := d.q(ctx), time.Now()
	for _, fn := range []func(context.Context, time.Time) error{q.PruneOAuthGrants, q.PruneOAuthRequests, q.PruneOAuthChallenges} {
		if err := fn(ctx, now); err != nil {
			return err
		}
	}
	return q.PruneOAuthClients(ctx, now.AddDate(0, 0, -30))
}
