package api

import (
	"context"
	"crypto/rand"
	"errors"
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
	// What the browser goes by, also after somebody else was picked in it.
	sessionBrowser = "browser"
)

// Visitor is who a request comes from.
type Visitor struct {
	Actor  core.Actor    // empty when nobody
	Person access.Person // who is at the browser, empty for agents, scripts, and nobody
	// Known is who the browser remembers where everybody has to sign in, when they have no
	// way to yet. All they can do is add one.
	Known access.Person
	// Paused is set for somebody whose team is, and then Actor and Person are empty: nothing
	// works for them but what works for everybody.
	Paused *access.Pause
	// Held is that person. They can still get their data, see whilePaused.
	Held access.Person
	// Local says whether a browser is on the local network, and NotLocal why not.
	Local    bool
	NotLocal string
	// Failed is why a key was refused.
	Failed error
	// Browser is what a browser calls itself, such as Firefox on Windows.
	Browser string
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
		// Agents have no session, so no round either.
		if p := v.Person; p.ID != "" {
			ctx = access.WithRound(ctx, p)
		} else if v.Known.ID != "" {
			ctx = access.WithRound(ctx, v.Known)
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	}
	browser := s.sessions.LoadAndSave(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r = r.WithContext(access.WithBrowser(r.Context(), access.Browser{Key: s.sessions.GetString(r.Context(), sessionBrowser), Name: browserName(r.UserAgent())}))
		v, err := s.browser(r)
		if err != nil {
			s.sessions.ErrorFunc(w, r, err)
			return
		}
		if v.Person.ID != "" {
			s.remember(w, r, v.Person)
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
	v.Browser = browserName(r.UserAgent())
	id, round := core.ID(s.sessions.GetString(ctx, sessionPerson)), s.sessions.GetInt(ctx, sessionRound)
	if id == "" {
		return v, s.known(ctx, &v)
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
	if err != nil {
		return v, err
	}
	if !ok {
		if p.ID != "" && p.Round == round {
			v.Known = p
			return v, nil
		}
		return v, s.known(ctx, &v)
	}
	if v.Paused, err = s.Access.Paused(ctx, p.OwnerID); err != nil {
		return v, err
	}
	paused := v.Paused != nil
	if paused {
		v.Held = p
	} else {
		if err := s.Access.Active(ctx, p); err != nil {
			return v, err
		}
		v.Person, v.Actor = p, p.Actor()
	}
	token := s.sessions.Token(ctx)
	v.Still = func(context.Context) bool {
		// A fresh context, because the request's holds the session as it was.
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		ctx, err := s.sessions.Load(ctx, token)
		if err != nil || core.ID(s.sessions.GetString(ctx, sessionPerson)) != id || s.sessions.GetInt(ctx, sessionRound) != round {
			return false
		}
		if _, ok, err := in(ctx); err != nil || !ok {
			return false
		}
		pause, err := s.Access.Paused(ctx, p.OwnerID)
		return err == nil && (paused || pause == nil)
	}
	return v, nil
}

// known finds out who a browser belongs to when nobody is signed in there.
func (s *Server) known(ctx context.Context, v *Visitor) error {
	if s.sessions.GetString(ctx, sessionBrowser) == "" {
		return nil
	}
	if ok, err := s.trusts(ctx, *v); ok || err != nil {
		return err
	}
	p, ok, err := s.Access.Remembered(ctx)
	if ok {
		v.Known = p
	}
	return err
}

// asKnown is for adding a way to sign in, which somebody without one can also do where
// they don't get in. The access module decides whether the browser may.
func asKnown(ctx context.Context) (context.Context, error) {
	if p := visitor(ctx).Known; p.ID != "" {
		return core.WithActor(ctx, p.Actor()), nil
	}
	return ctx, person(ctx)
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

// Those marked known also work for somebody the browser remembers, who has no way to sign in.
var known = map[string]any{"known": true}

// Those marked held also work for somebody whose team is paused.
var held = map[string]any{"held": true}

// open marks a call as public.
func open(op huma.Operation) huma.Operation {
	op.Metadata = public
	op.Security = []map[string][]string{}
	return op
}

// remembered marks a call as known.
func remembered(op huma.Operation) huma.Operation {
	op.Metadata = known
	return op
}

// whilePaused marks a call as held. It is only for people to get their data out.
func whilePaused(op huma.Operation) huma.Operation {
	op.Metadata = held
	return op
}

// guard refuses everything that isn't public to those not signed in, and every
// change to agents with read-only access. The modules check again.
func (s *Server) guard(ctx huma.Context, next func(huma.Context)) {
	v := visitor(ctx.Context())
	err := v.Failed
	m := ctx.Operation().Metadata
	if v.Paused != nil && m["held"] != nil {
		v.Person, v.Actor = v.Held, v.Held.Actor()
		ctx = huma.WithContext(ctx, access.WithRound(core.WithActor(context.WithValue(ctx.Context(), visitorKey{}, v), v.Actor), v.Person))
	}
	if err == nil && v.Actor.OwnerID == "" && m["public"] == nil && (m["known"] == nil || v.Known.ID == "") {
		err = core.Unauthorized("Sign in, or use a valid key.")
		if v.Paused != nil {
			err = core.Forbidden("Your team is paused. Open Boardie again to see why.")
		}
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
	// What works without signing in is for browsers. A request with a key has no session.
	if m["public"] != nil && v.Actor.Automated() && ctx.Method() != http.MethodGet {
		huma.WriteErr(s.huma, ctx, http.StatusForbidden, "Only a person can do this.")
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

// The browser is trusted as this person from then on, so the caller has seen that they are
// them: they signed in, came with their invite, or are new.
func (s *Server) startSession(ctx context.Context, p access.Person) error {
	return s.begin(ctx, p, s.Access.Trust)
}

func (s *Server) begin(ctx context.Context, p access.Person, how func(context.Context, access.Person) error) error {
	if err := s.sessions.RenewToken(ctx); err != nil {
		return err
	}
	s.sessions.Put(ctx, sessionPerson, string(p.ID))
	s.sessions.Put(ctx, sessionRound, p.Round)
	if err := how(s.withBrowser(ctx), p); err != nil {
		return err
	}
	return s.Access.Active(ctx, p)
}

// withBrowser gives the browser something to go by, if it has nothing yet.
func (s *Server) withBrowser(ctx context.Context) context.Context {
	key := s.sessions.GetString(ctx, sessionBrowser)
	if key == "" {
		key = rand.Text()
		s.sessions.Put(ctx, sessionBrowser, key)
	}
	return access.WithBrowser(ctx, access.Browser{Key: key, Name: visitor(ctx).Browser})
}

// signOut leaves only what the browser goes by, when somebody without a password depends on it.
func (s *Server) signOut(ctx context.Context) error {
	if _, ok, err := s.Access.Remembered(ctx); err != nil || !ok {
		return errors.Join(err, s.sessions.Destroy(ctx))
	}
	for _, k := range s.sessions.Keys(ctx) {
		if k != sessionBrowser {
			s.sessions.Remove(ctx, k)
		}
	}
	return s.sessions.RenewToken(ctx)
}
