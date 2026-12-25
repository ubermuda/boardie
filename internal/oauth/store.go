// Package oauth lets AI agents connect without a key: the agent opens the
// person's browser, the person approves it there, and the agent gets tokens
// that work for MCP. The protocol itself is in authelia.com/provider/oauth2.
package oauth

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// The kinds of grants.
const (
	codes     = "code"
	exchanges = "pkce"
	accesses  = "access"
	refreshes = "refresh"
)

// Grant is a code or token given to an agent. Only its signature is kept.
type Grant struct {
	Kind      string
	Signature string
	RequestID string // the same for everything that came from one approval
	ClientID  string
	AgentID   core.ID
	Data      []byte
	Active    bool
	Expires   time.Time
}

// Document is a cached description of a program known by a web address.
type Document struct {
	ID, Domain string
	Record     []byte
	Expires    time.Time
}

// Store is what this module needs from a database. What isn't there gives a
// core not-found error.
type Store interface {
	SaveClient(ctx context.Context, id string, metadata []byte, at time.Time) error
	Client(ctx context.Context, id string) (metadata []byte, at time.Time, err error)
	ApproveClient(ctx context.Context, id string) error

	SaveRequest(ctx context.Context, id, query string, until time.Time) error
	Request(ctx context.Context, id string) (query string, err error)
	// EndRequest succeeds once.
	EndRequest(ctx context.Context, id string) error

	InsertGrant(ctx context.Context, g Grant) error
	Grant(ctx context.Context, kind, signature string) (Grant, error)
	UpdateGrant(ctx context.Context, kind, signature string, data []byte) error
	DeleteGrant(ctx context.Context, kind, signature string) error
	// UseGrant ends an active grant, for one caller only. When it isn't active
	// the error is not-found.
	UseGrant(ctx context.Context, kind, signature string) error
	// EndGrants makes all grants of an approval inactive, DeleteGrants removes them.
	// Removing any makes the feed say that access has to be checked again.
	EndGrants(ctx context.Context, kind, requestID string) error
	DeleteGrants(ctx context.Context, kind, requestID string) error
	// UseChallenge gives a conflict error when it was used before.
	UseChallenge(ctx context.Context, clientID, challenge string, until time.Time) error

	// These work outside of any transaction, because fetches are shared.
	SaveDocument(ctx context.Context, d Document) error
	Document(ctx context.Context, id string) ([]byte, error)
	DeleteDocument(ctx context.Context, id string) error
	PruneDocuments(ctx context.Context, before time.Time) error
	EndClient(ctx context.Context, clientID string) error // stops its refresh tokens
	CountDocuments(ctx context.Context, domain string) (int, error)
}
