package api

import (
	"context"
	"net/http"
	"strings"
	"time"

	"github.com/danielgtaylor/huma/v2"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
)

const (
	sessionTime  = 180 * 24 * time.Hour
	sessionOwner = "owner"
)

// Visitor is who a request comes from.
type Visitor struct {
	Actor core.Actor // empty when nobody
	// SignedIn is false for someone let in by the local network setting, unless
	// there is no way to sign in. Then everyone on that network is the owner.
	SignedIn bool
	// Local is known for browsers that aren't signed in.
	Local bool
	// NotLocal is why Local is false, for browsers that aren't signed in.
	NotLocal string
	// Failed is why a key was refused.
	Failed error
	// Still checks that the visitor has not lost access since.
	Still func(context.Context) bool
}

type visitorKey struct{}

func visitor(ctx context.Context) Visitor {
	v, _ := ctx.Value(visitorKey{}).(Visitor)
	return v
}

// VisitorOf returns who a request that passed Identify comes from.
func VisitorOf(r *http.Request) Visitor { return visitor(r.Context()) }

var sameOrigin = http.NewCrossOriginProtection()

// Identify finds out who a request comes from. A key is judged on its own: one
// that doesn't work never falls back to a session or the local network.
func (s *Server) Identify(next http.Handler) http.Handler {
	proceed := func(w http.ResponseWriter, r *http.Request, v Visitor) {
		ctx := context.WithValue(r.Context(), visitorKey{}, v)
		if v.Actor.OwnerID != "" {
			ctx = core.WithActor(ctx, v.Actor)
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	}
	browser := s.sessions.LoadAndSave(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		v, err := s.browser(r)
		if err != nil {
			s.sessions.ErrorFunc(w, r, err)
			return
		}
		if s.sessions.GetString(r.Context(), sessionOwner) != "" {
			s.remember(w, r)
		}
		proceed(w, r, v)
	}))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if h := r.Header.Get("Authorization"); h != "" {
			key, _ := Bearer(h)
			// Agents that were approved in the browser have a token instead.
			check := s.Access.CheckKey
			if !access.IsKey(key) && s.OAuth != nil {
				check = s.OAuth.CheckAPI
			}
			actor, err := check(r.Context(), key)
			if err != nil && core.KindOf(err) == 0 {
				s.sessions.ErrorFunc(w, r, err)
				return
			}
			proceed(w, r, Visitor{Actor: actor, Failed: err, Still: func(ctx context.Context) bool {
				_, err := check(ctx, key)
				return err == nil
			}})
			return
		}
		if a, unknown := s.Network.UnknownProxy(r); unknown {
			s.proxies.warn(a)
		}
		// Other websites can't use the browser's session or place on the network.
		if sameOrigin.Check(r) != nil {
			writeError(w, http.StatusForbidden, "This request came from another website.")
			return
		}
		browser.ServeHTTP(w, r)
	})
}

// Bearer returns the key in an Authorization header.
func Bearer(header string) (string, bool) {
	scheme, key, ok := strings.Cut(header, " ")
	return strings.TrimSpace(key), ok && strings.EqualFold(scheme, "Bearer")
}

func (s *Server) browser(r *http.Request) (Visitor, error) {
	ctx := r.Context()
	if owner := s.sessions.GetString(ctx, sessionOwner); owner != "" {
		token := s.sessions.Token(ctx)
		return Visitor{Actor: access.Person(core.ID(owner)), SignedIn: true, Still: func(context.Context) bool {
			// A fresh context, because the request's holds the session as it was.
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			ctx, err := s.sessions.Load(ctx, token)
			return err == nil && s.sessions.GetString(ctx, sessionOwner) == owner
		}}, nil
	}
	local, reason := s.Network.Local(r)
	if !local && reason != access.HiddenAddress {
		return Visitor{NotLocal: reason}, nil
	}
	a, err := s.Access.Account(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return Visitor{Local: local, NotLocal: reason}, nil
	}
	in := func(a access.Account) bool { return a.LocalSignIn == access.Skip && (local || a.HiddenIsLocal) }
	if err != nil || !in(a) {
		return Visitor{NotLocal: reason}, err
	}
	return Visitor{Actor: access.Person(a.OwnerID), SignedIn: !a.CanSignIn(), Local: true, Still: func(ctx context.Context) bool {
		a, err := s.Access.Account(ctx)
		return err == nil && in(a)
	}}, nil
}

// Operations marked public work without signing in.
var public = map[string]any{"public": true}

// guard refuses everything that isn't public to those not signed in, and every
// change to agents with read-only access. The modules check again.
func (s *Server) guard(ctx huma.Context, next func(huma.Context)) {
	v := visitor(ctx.Context())
	err := v.Failed
	if err == nil && v.Actor.OwnerID == "" && ctx.Operation().Metadata["public"] == nil {
		err = core.Unauthorized("Sign in, or use a valid key.")
	}
	if err != nil {
		ctx.SetHeader("WWW-Authenticate", "Bearer")
		huma.WriteErr(s.huma, ctx, http.StatusUnauthorized, err.Error())
		return
	}
	// Only a GET is sure to change nothing.
	if err := v.Actor.MayChange(); err != nil && ctx.Method() != http.MethodGet {
		huma.WriteErr(s.huma, ctx, http.StatusForbidden, err.Error())
		return
	}
	next(ctx)
}

// signedIn refuses agents, scripts and people let in by the local network
// setting. Settings that give or take away access need it.
func signedIn(ctx context.Context) error {
	v := visitor(ctx)
	if v.Actor.Automated() {
		return core.Forbidden("Only a signed-in person can do this.")
	}
	if !v.SignedIn {
		return core.Unauthorized("Sign in to change this.")
	}
	return nil
}

func (s *Server) startSession(ctx context.Context, owner core.ID) error {
	if err := s.sessions.RenewToken(ctx); err != nil {
		return err
	}
	s.sessions.Put(ctx, sessionOwner, string(owner))
	return nil
}
