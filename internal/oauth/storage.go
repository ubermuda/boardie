package oauth

import (
	"context"
	"encoding/json"
	"time"

	"authelia.com/provider/oauth2"

	"github.com/ubermuda/boardie/internal/core"
)

// storage connects the OAuth library to our Store.
type storage struct{ Store }

// missing is what the library expects when something isn't there.
func missing(err error) error {
	// What can't be saved can't be there either.
	if k := core.KindOf(err); k == core.KindNotFound || k == core.KindInvalid {
		return oauth2.ErrNotFound
	}
	return err
}

func (s *storage) GetClient(ctx context.Context, id string) (oauth2.Client, error) {
	raw, at, err := s.Client(ctx, id)
	if err != nil {
		return nil, missing(err)
	}
	var m oauth2.ClientRegistrationMetadata
	if err := json.Unmarshal(raw, &m); err != nil {
		return nil, err
	}
	return newClient(ctx, id, &m, at)
}

// Programs register at our own endpoint, and none has a secret.
func (*storage) CreateClient(context.Context, oauth2.Client) error { return oauth2.ErrInvalidRequest }
func (*storage) UpdateClient(context.Context, string, oauth2.Client) error {
	return oauth2.ErrInvalidRequest
}
func (*storage) DeleteClient(context.Context, string) error { return oauth2.ErrInvalidRequest }
func (*storage) ClientAssertionJWTValid(context.Context, string, string) error {
	return oauth2.ErrInvalidClient
}
func (*storage) SetClientAssertionJWT(context.Context, string, string, time.Time) error {
	return oauth2.ErrInvalidClient
}

var grantTypes = []string{"authorization_code", "refresh_token"}

func encode(r oauth2.Requester) ([]byte, error) {
	return json.Marshal(&oauth2.Request{
		ID: r.GetID(), RequestedAt: r.GetRequestedAt(), Form: r.GetRequestForm(), Session: r.GetSession(),
		RequestedScope: r.GetRequestedScopes(), GrantedScope: r.GetGrantedScopes(),
		RequestedAudience: r.GetRequestedAudience(), GrantedAudience: r.GetGrantedAudience(),
		RequestedResource: r.GetRequestedResource(), GrantedResource: r.GetGrantedResource(),
	})
}

var lasts = map[string]struct {
	token  oauth2.TokenType
	atMost time.Duration
}{
	codes: {oauth2.AuthorizeCode, codeTime}, exchanges: {oauth2.AuthorizeCode, codeTime},
	accesses: {oauth2.AccessToken, accessTime}, refreshes: {oauth2.RefreshToken, refreshTime},
}

func (s *storage) insert(ctx context.Context, kind, signature string, r oauth2.Requester) error {
	data, err := encode(r)
	if err != nil {
		return err
	}
	l := lasts[kind]
	expires := r.GetSession().GetExpiresAt(l.token)
	if expires.IsZero() {
		expires = time.Now().Add(l.atMost)
	}
	if kind == codes || kind == exchanges {
		// Kept a while, so that a code used twice is noticed.
		expires = expires.Add(time.Hour)
	}
	return s.InsertGrant(ctx, Grant{
		Kind: kind, Signature: signature, RequestID: r.GetID(), ClientID: r.GetClient().GetID(),
		AgentID: core.ID(r.GetSession().GetSubject()), Data: data, Expires: expires,
	})
}

func (s *storage) find(ctx context.Context, kind, signature string, session oauth2.Session) (oauth2.Requester, bool, error) {
	g, err := s.Grant(ctx, kind, signature)
	if err != nil {
		return nil, false, missing(err)
	}
	if session == nil {
		session = &oauth2.DefaultSession{}
	}
	r := oauth2.NewRequest()
	r.Session = session
	if err := json.Unmarshal(g.Data, r); err != nil {
		return nil, false, err
	}
	// All clients can do the same, so there is no need to read this one.
	r.Client = &oauth2.DefaultClient{ID: g.ClientID, Public: true, GrantTypes: grantTypes, ResponseTypes: []string{"code"}}
	return r, g.Active, nil
}

func (s *storage) CreateAuthorizeCodeSession(ctx context.Context, signature string, r oauth2.Requester) error {
	return s.insert(ctx, codes, signature, r)
}

func (s *storage) GetAuthorizeCodeSession(ctx context.Context, signature string, session oauth2.Session) (oauth2.Requester, error) {
	r, active, err := s.find(ctx, codes, signature, session)
	if err == nil && !active {
		err = oauth2.ErrInvalidatedAuthorizeCode
	}
	return r, err
}

func (s *storage) InvalidateAuthorizeCodeSession(ctx context.Context, signature string) error {
	err := s.UseGrant(ctx, codes, signature)
	if core.KindOf(err) == core.KindNotFound {
		return oauth2.ErrInvalidatedAuthorizeCode
	}
	return err
}

func (s *storage) CreatePKCERequestSession(ctx context.Context, signature string, r oauth2.Requester) error {
	return s.insert(ctx, exchanges, signature, r)
}

func (s *storage) GetPKCERequestSession(ctx context.Context, signature string, session oauth2.Session) (oauth2.Requester, error) {
	r, _, err := s.find(ctx, exchanges, signature, session)
	return r, err
}

func (s *storage) DeletePKCERequestSession(ctx context.Context, signature string) error {
	return s.DeleteGrant(ctx, exchanges, signature)
}

func (s *storage) SetPKCEChallengeUsed(ctx context.Context, clientID, challenge string, until time.Time) error {
	err := s.UseChallenge(ctx, clientID, challenge, until)
	if core.KindOf(err) == core.KindConflict {
		return oauth2.ErrPKCEChallengeReused
	}
	return err
}

func (s *storage) CreateAccessTokenSession(ctx context.Context, signature string, r oauth2.Requester) error {
	return s.insert(ctx, accesses, signature, r)
}

func (s *storage) GetAccessTokenSession(ctx context.Context, signature string, session oauth2.Session) (oauth2.Requester, error) {
	r, _, err := s.find(ctx, accesses, signature, session)
	return r, err
}

func (s *storage) DeleteAccessTokenSession(ctx context.Context, signature string) error {
	return s.DeleteGrant(ctx, accesses, signature)
}

func (s *storage) RevokeAccessToken(ctx context.Context, requestID string) error {
	return s.DeleteGrants(ctx, accesses, requestID)
}

func (s *storage) CreateRefreshTokenSession(ctx context.Context, signature, _ string, r oauth2.Requester) error {
	return s.insert(ctx, refreshes, signature, r)
}

func (s *storage) GetRefreshTokenSession(ctx context.Context, signature string, session oauth2.Session) (oauth2.Requester, error) {
	r, active, err := s.find(ctx, refreshes, signature, session)
	if err == nil && !active {
		err = oauth2.ErrInactiveToken
	}
	return r, err
}

func (s *storage) DeleteRefreshTokenSession(ctx context.Context, signature string) error {
	return s.DeleteGrant(ctx, refreshes, signature)
}

func (s *storage) UpdateRefreshTokenSession(ctx context.Context, signature string, r oauth2.Requester) error {
	data, err := encode(r)
	if err != nil {
		return err
	}
	return missing(s.UpdateGrant(ctx, refreshes, signature, data))
}

func (s *storage) RotateRefreshToken(ctx context.Context, requestID, signature string) error {
	err := s.UseGrant(ctx, refreshes, signature)
	if core.KindOf(err) == core.KindNotFound {
		return oauth2.ErrInactiveToken
	}
	if err != nil {
		return err
	}
	return s.RevokeAccessToken(ctx, requestID)
}

func (s *storage) RevokeRefreshToken(ctx context.Context, requestID string) error {
	return s.EndGrants(ctx, refreshes, requestID)
}

// Documents

func (s *storage) GetClientIDMetadataDocument(ctx context.Context, id string) (*oauth2.ClientIDMetadataDocumentRecord, error) {
	b, err := s.Document(ctx, id)
	if err != nil {
		return nil, missing(err)
	}
	var r oauth2.ClientIDMetadataDocumentRecord
	return &r, json.Unmarshal(b, &r)
}

func (s *storage) SetClientIDMetadataDocument(ctx context.Context, r *oauth2.ClientIDMetadataDocumentRecord) error {
	b, err := json.Marshal(r)
	if err != nil {
		return err
	}
	return s.SaveDocument(ctx, Document{ID: r.ID, Domain: r.Domain, Record: b, Expires: r.ExpiresAt})
}

func (s *storage) DeleteClientIDMetadataDocument(ctx context.Context, id string) error {
	return s.DeleteDocument(ctx, id)
}

func (s *storage) DeleteExpiredClientIDMetadataDocuments(ctx context.Context, before time.Time) error {
	return s.PruneDocuments(ctx, before)
}

func (s *storage) CountClientIDMetadataDocuments(ctx context.Context, domain string) (int, error) {
	return s.CountDocuments(ctx, domain)
}

// Called when the address now describes another program.
func (s *storage) RevokeClientIDMetadataDocumentRefreshTokens(ctx context.Context, id string) error {
	return s.EndClient(ctx, id)
}
