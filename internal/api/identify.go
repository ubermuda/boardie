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
	sessionTime = 180 * 24 * time.Hour
	// What a session keeps: the ID of the person, whose key is from when there was only the
	// owner, and their round.
	sessionPerson = "owner"
	sessionRound  = "round"
)

// Visitor is who a request comes from.
type Visitor struct {
	Actor  core.Actor    // empty when nobody
	Person access.Person // who is at the browser, empty for agents, scripts, and nobody
	// Local says whether a browser is on the local network, and NotLocal why not.
	Local    bool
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

var sameOrigin = http.NewCrossOriginProtection()

// Identify finds out who a request comes from. A key is judged on its own: one
// that doesn't work never falls back to a session.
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
		if v.Person.ID != "" {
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

func (s *Server) browser(r *http.Request) (v Visitor, err error) {
	ctx := r.Context()
	v.Local, v.NotLocal = s.Network.Local(r)
	id, round := core.ID(s.sessions.GetString(ctx, sessionPerson)), s.sessions.GetInt(ctx, sessionRound)
	if id == "" {
		return v, nil
	}
	in := func(ctx context.Context) (access.Person, bool, error) {
		p, err := s.Access.Person(ctx, id)
		if core.KindOf(err) == core.KindNotFound || err == nil && p.Round != round {
			return p, false, nil
		}
		if err != nil || p.CanSignIn() {
			return p, err == nil, err
		}
		ok, err := s.trusts(ctx, v)
		return p, ok, err
	}
	p, ok, err := in(ctx)
	if err != nil || !ok {
		return v, err
	}
	if err := s.Access.Active(ctx, p); err != nil {
		return v, err
	}
	token := s.sessions.Token(ctx)
	v.Person, v.Actor = p, p.Actor()
	v.Still = func(context.Context) bool {
		// A fresh context, because the request's holds the session as it was.
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		ctx, err := s.sessions.Load(ctx, token)
		if err != nil || core.ID(s.sessions.GetString(ctx, sessionPerson)) != id || s.sessions.GetInt(ctx, sessionRound) != round {
			return false
		}
		_, ok, err := in(ctx)
		return err == nil && ok
	}
	return v, nil
}

// trusts says whether people can pick who they are where a visit comes from.
func (s *Server) trusts(ctx context.Context, v Visitor) (bool, error) {
	if !v.Local && v.NotLocal != access.HiddenAddress {
		return false, nil
	}
	a, err := s.Access.Account(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return false, nil
	}
	return err == nil && a.LocalSignIn == access.Skip && (v.Local || a.HiddenIsLocal), err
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
		status := statuses[core.KindOf(err)]
		if status == http.StatusUnauthorized {
			ctx.SetHeader("WWW-Authenticate", "Bearer")
		}
		huma.WriteErr(s.huma, ctx, status, err.Error())
		return
	}
	// Only a GET is sure to change nothing.
	if err := v.Actor.MayChange(); err != nil && ctx.Method() != http.MethodGet {
		huma.WriteErr(s.huma, ctx, http.StatusForbidden, err.Error())
		return
	}
	next(ctx)
}

// person refuses agents and scripts. What gives or takes away access needs it.
func person(ctx context.Context) error {
	a := visitor(ctx).Actor
	if a.PersonID == "" {
		return core.Unauthorized("Sign in first.")
	}
	if a.Automated() {
		return core.Forbidden("Only a person can do this.")
	}
	return nil
}

// owner refuses everyone but the owner. What is about the whole install needs it.
func owner(ctx context.Context) error {
	if err := person(ctx); err != nil {
		return err
	}
	if !visitor(ctx).Person.Owner() {
		return core.Forbidden("Only the owner of this Boardie can do this.")
	}
	return nil
}

func (s *Server) startSession(ctx context.Context, p access.Person) error {
	if err := s.sessions.RenewToken(ctx); err != nil {
		return err
	}
	s.sessions.Put(ctx, sessionPerson, string(p.ID))
	s.sessions.Put(ctx, sessionRound, p.Round)
	return s.Access.Active(ctx, p)
}
