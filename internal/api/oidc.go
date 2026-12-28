package api

import (
	"context"
	"crypto/rand"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"github.com/danielgtaylor/huma/v2"
	"github.com/go-chi/chi/v5"
	"github.com/go-chi/httprate"
	"golang.org/x/oauth2"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

const oidcCallback = "/auth/oidc/callback"

// oidcClient talks to the OpenID Connect provider. It only does when somebody
// signs in, so the app starts even when the provider is down.
type oidcClient struct{ provider atomic.Pointer[oidc.Provider] }

// find asks the provider for its addresses, which also shows whether it is there.
func (c *oidcClient) find(ctx context.Context, cfg config.OIDC) (*oidc.Provider, error) {
	// The provider keeps this context to refresh its keys later.
	p, err := oidc.NewProvider(oidc.ClientContext(context.WithoutCancel(ctx), &http.Client{Timeout: 10 * time.Second}), cfg.Issuer)
	if err == nil {
		c.provider.Store(p)
	}
	return p, err
}

// last is the provider as it was last found.
func (c *oidcClient) last(ctx context.Context, cfg config.OIDC) (*oidc.Provider, error) {
	if p := c.provider.Load(); p != nil {
		return p, nil
	}
	return c.find(ctx, cfg)
}

func (s *Server) oauth2(p *oidc.Provider) *oauth2.Config {
	c := s.Config.OIDC
	return &oauth2.Config{
		ClientID: c.ClientID, ClientSecret: c.ClientSecret, RedirectURL: s.Config.URL + oidcCallback,
		Endpoint: p.Endpoint(), Scopes: []string{oidc.ScopeOpenID},
	}
}

// oidcLinked says whether somebody is linked to the provider that is set up now.
func (s *Server) oidcLinked(p access.Person) bool {
	return p.OIDCSubject != "" && p.OIDCIssuer == s.Config.OIDC.Issuer
}

func (s *Server) oidcRoutes(api huma.API) {
	type start struct {
		URL string `json:"url" doc:"Send the browser here"`
	}
	tries := httprate.NewRateLimiter(30, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	add(api, s.slow(open(operation("POST", "/oidc/start", "start-oidc", inSession, "Sign in with OpenID Connect", "")), tries),
		func(ctx context.Context, in *struct {
			Body struct {
				Link   bool   `json:"link,omitempty" doc:"Link it to yourself instead of signing in"`
				Invite string `json:"invite,omitempty" maxLength:"100" doc:"The code of an invite to come in with"`
				Name   string `json:"name,omitempty" maxLength:"200" doc:"With an invite: your name"`
				Color  string `json:"color,omitempty" maxLength:"20" doc:"With an invite: your color"`
				Terms  string `json:"terms,omitempty" maxLength:"100" doc:"With an invite: the version of the terms they agree to"`
				Next   string `json:"next,omitempty" maxLength:"1000" doc:"The page of the app to open after signing in, such as /settings"`
			}
		}) (v start, err error) {
			if s.Config.OIDC.Issuer == "" {
				return v, core.NotFound("OpenID Connect isn’t set up.")
			}
			if in.Body.Link {
				known, err := asKnown(ctx)
				if err != nil {
					return v, err
				}
				if err := s.Access.MayLink(known); err != nil {
					return v, err
				}
			}
			p, err := s.oidc.find(ctx, s.Config.OIDC)
			if wrong := (*oidc.IssuerMismatchError)(nil); errors.As(err, &wrong) {
				warn("BOARDIE_OIDC_ISSUER has to be exactly what the provider calls itself", err)
				if s.Config.Teams {
					// Whoever reads this can't change it.
					return v, core.Invalid("Signing in with %s doesn’t work right now. Try again later.", s.Config.OIDC.Name)
				}
				return v, core.Invalid("The address set for %s isn’t exactly the one it gives for itself, so signing in with it can’t work. The server’s log shows both.", s.Config.OIDC.Name)
			}
			if err != nil {
				warn("the OpenID Connect provider doesn't answer", err)
				return v, core.Invalid("%s doesn’t answer. Try again later.", s.Config.OIDC.Name)
			}
			// Anybody can start this, so it isn't kept as long as a session. Signing in starts a new one.
			if len(s.sessions.Keys(ctx)) == 0 {
				s.sessions.SetDeadline(ctx, time.Now().Add(oidcTime).UTC())
			}
			state, nonce, verifier := rand.Text(), rand.Text(), oauth2.GenerateVerifier()
			s.sessions.Put(ctx, "oidc.state", state)
			s.sessions.Put(ctx, "oidc.nonce", nonce)
			s.sessions.Put(ctx, "oidc.verifier", verifier)
			s.sessions.Put(ctx, "oidc.link", in.Body.Link)
			s.sessions.Put(ctx, "oidc.next", in.Body.Next)
			s.sessions.Put(ctx, "oidc.invite", in.Body.Invite)
			s.sessions.Put(ctx, "oidc.name", in.Body.Name)
			s.sessions.Put(ctx, "oidc.color", in.Body.Color)
			s.sessions.Put(ctx, "oidc.terms", in.Body.Terms)
			v.URL = s.oauth2(p).AuthCodeURL(state, oidc.Nonce(nonce), oauth2.S256ChallengeOption(verifier))
			return v, nil
		})
	do(api, operation("DELETE", "/oidc", "unlink-oidc", inSession, "Unlink OpenID Connect", "Signs out every other browser. Without a password you only get in on the local network from then on."),
		func(ctx context.Context, _ *none) error {
			if err := person(ctx); err != nil {
				return err
			}
			p, err := s.Access.UnlinkOIDC(ctx)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})
}

// oidcTime is how long somebody has to sign in at the provider.
const oidcTime = time.Hour

// MountOIDC adds the address the provider sends the browser back to.
func (s *Server) MountOIDC(r chi.Router) {
	r.With(s.Identify).Get(oidcCallback, func(w http.ResponseWriter, r *http.Request) {
		link, next := s.sessions.GetBool(r.Context(), "oidc.link"), s.sessions.PopString(r.Context(), "oidc.next")
		invite := s.sessions.PopString(r.Context(), "oidc.invite")
		err := s.finishOIDC(r, link, invite)
		if !strings.HasPrefix(next, "/") || strings.HasPrefix(next, "//") || strings.ContainsAny(next, "\\\t\r\n") {
			next = "" // only pages of this app
		}
		to := "/"
		if link {
			to = "/settings/you"
			if err == nil {
				to += "?oidc=connected"
			}
		} else if err != nil && invite != "" {
			to = "/join/" + url.PathEscape(invite)
		} else if err != nil {
			to = "/sign-in"
		} else if next != "" {
			to = next
		}
		if err != nil {
			problem := "failed"
			if core.KindOf(err) == core.KindUnauthorized {
				problem = "not-linked"
			}
			if core.KindOf(err) == core.KindConflict {
				problem = "taken"
			}
			warn("signing in with OpenID Connect failed", err)
			to += "?oidc=" + problem
			if next != "" && !link {
				to += "&next=" + url.QueryEscape(next) // for another try
			}
		}
		http.Redirect(w, r, to, http.StatusSeeOther)
	})
}

func (s *Server) finishOIDC(r *http.Request, link bool, invite string) error {
	ctx := r.Context()
	state := s.sessions.PopString(ctx, "oidc.state")
	nonce := s.sessions.PopString(ctx, "oidc.nonce")
	verifier := s.sessions.PopString(ctx, "oidc.verifier")
	name, color, terms := s.sessions.PopString(ctx, "oidc.name"), s.sessions.PopString(ctx, "oidc.color"), s.sessions.PopString(ctx, "oidc.terms")
	s.sessions.Remove(ctx, "oidc.link")
	q := r.URL.Query()
	if state == "" || q.Get("state") != state {
		return errors.New("the state doesn't match, or it was used before")
	}
	if e := q.Get("error"); e != "" {
		return errors.New("the provider refused: " + e)
	}
	provider, err := s.oidc.last(ctx, s.Config.OIDC)
	if err != nil {
		return err
	}
	cfg := s.oauth2(provider)
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	token, err := cfg.Exchange(ctx, q.Get("code"), oauth2.VerifierOption(verifier))
	if err != nil {
		return err
	}
	raw, _ := token.Extra("id_token").(string)
	id, err := provider.Verifier(&oidc.Config{ClientID: cfg.ClientID}).Verify(ctx, raw)
	if err != nil {
		return err
	}
	if id.Nonce != nonce {
		return errors.New("the nonce doesn't match")
	}
	if invite != "" {
		p, err := s.Access.Join(ctx, invite, access.Joining{Face: access.Face{Name: name, Color: color}, Terms: terms, OIDCIssuer: s.Config.OIDC.Issuer, Subject: id.Subject})
		if err != nil {
			return err
		}
		return s.startSession(ctx, p)
	}
	if link {
		ctx, err := asKnown(ctx)
		if err != nil {
			return err
		}
		p, err := s.Access.LinkOIDC(ctx, s.Config.OIDC.Issuer, id.Subject)
		if err != nil {
			return err
		}
		// Without a password, this is what makes signing in needed from now on.
		return s.startSession(ctx, p)
	}
	p, err := s.Access.CheckOIDC(ctx, s.Config.OIDC.Issuer, id.Subject)
	if err != nil {
		return err
	}
	return s.startSession(ctx, p)
}
