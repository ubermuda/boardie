package api

import (
	"context"
	"crypto/rand"
	"errors"
	"net/http"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"github.com/danielgtaylor/huma/v2"
	"github.com/go-chi/chi/v5"
	"golang.org/x/oauth2"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

const oidcCallback = "/auth/oidc/callback"

// oidcClient talks to the OpenID Connect provider. It finds the provider the
// first time it is needed, so the app starts even when the provider is down.
type oidcClient struct {
	mu       sync.Mutex
	provider *oidc.Provider
}

func (c *oidcClient) get(ctx context.Context, cfg config.OIDC, base string) (*oidc.Provider, *oauth2.Config, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.provider == nil {
		// The provider keeps this context to refresh its keys later.
		p, err := oidc.NewProvider(oidc.ClientContext(context.WithoutCancel(ctx), &http.Client{Timeout: 10 * time.Second}), cfg.Issuer)
		if err != nil {
			return nil, nil, err
		}
		c.provider = p
	}
	return c.provider, &oauth2.Config{
		ClientID: cfg.ClientID, ClientSecret: cfg.ClientSecret, RedirectURL: base + oidcCallback,
		Endpoint: c.provider.Endpoint(), Scopes: []string{oidc.ScopeOpenID},
	}, nil
}

func (s *Server) oidcRoutes(api huma.API, open func(huma.Operation) huma.Operation) {
	type start struct {
		URL string `json:"url" doc:"Send the browser here"`
	}
	add(api, open(operation("POST", "/oidc/start", "start-oidc", inSession, "Sign in with OpenID Connect", "")),
		func(ctx context.Context, in *struct {
			Body struct {
				Link bool `json:"link,omitempty" doc:"Link it to the account instead of signing in"`
			}
		}) (v start, err error) {
			if s.Config.OIDC.Issuer == "" {
				return v, core.NotFound("OpenID Connect isn’t set up.")
			}
			if in.Body.Link {
				if err := signedIn(ctx); err != nil {
					return v, err
				}
			}
			_, cfg, err := s.oidc.get(ctx, s.Config.OIDC, s.Config.URL)
			if err != nil {
				warn("the OpenID Connect provider doesn't answer", err)
				return v, core.Invalid("%s doesn’t answer. Try again later.", s.Config.OIDC.Name)
			}
			state, nonce, verifier := rand.Text(), rand.Text(), oauth2.GenerateVerifier()
			s.sessions.Put(ctx, "oidc.state", state)
			s.sessions.Put(ctx, "oidc.nonce", nonce)
			s.sessions.Put(ctx, "oidc.verifier", verifier)
			s.sessions.Put(ctx, "oidc.link", in.Body.Link)
			v.URL = cfg.AuthCodeURL(state, oidc.Nonce(nonce), oauth2.S256ChallengeOption(verifier))
			return v, nil
		})
	do(api, operation("DELETE", "/oidc", "unlink-oidc", inSession, "Unlink OpenID Connect", ""),
		func(ctx context.Context, _ *none) error {
			if err := signedIn(ctx); err != nil {
				return err
			}
			return s.Access.UnlinkOIDC(ctx)
		})
}

// MountOIDC adds the address the provider sends the browser back to.
func (s *Server) MountOIDC(r chi.Router) {
	r.With(s.Identify).Get(oidcCallback, func(w http.ResponseWriter, r *http.Request) {
		link := s.sessions.GetBool(r.Context(), "oidc.link")
		err := s.finishOIDC(r, link)
		to := "/"
		if link {
			to = "/settings/sign-in"
		} else if err != nil {
			to = "/sign-in"
		}
		if err != nil {
			problem := "failed"
			if core.KindOf(err) == core.KindUnauthorized {
				problem = "not-linked"
			}
			warn("signing in with OpenID Connect failed", err)
			to += "?oidc=" + problem
		}
		http.Redirect(w, r, to, http.StatusSeeOther)
	})
}

func (s *Server) finishOIDC(r *http.Request, link bool) error {
	ctx := r.Context()
	state := s.sessions.PopString(ctx, "oidc.state")
	nonce := s.sessions.PopString(ctx, "oidc.nonce")
	verifier := s.sessions.PopString(ctx, "oidc.verifier")
	s.sessions.Remove(ctx, "oidc.link")
	q := r.URL.Query()
	if state == "" || q.Get("state") != state {
		return errors.New("the state doesn't match, or it was used before")
	}
	if e := q.Get("error"); e != "" {
		return errors.New("the provider refused: " + e)
	}
	p, cfg, err := s.oidc.get(ctx, s.Config.OIDC, s.Config.URL)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	token, err := cfg.Exchange(ctx, q.Get("code"), oauth2.VerifierOption(verifier))
	if err != nil {
		return err
	}
	raw, _ := token.Extra("id_token").(string)
	id, err := p.Verifier(&oidc.Config{ClientID: cfg.ClientID}).Verify(ctx, raw)
	if err != nil {
		return err
	}
	if id.Nonce != nonce {
		return errors.New("the nonce doesn't match")
	}
	if link {
		if err := signedIn(ctx); err != nil {
			return err
		}
		return s.Access.LinkOIDC(ctx, id.Issuer, id.Subject)
	}
	a, err := s.Access.CheckOIDC(ctx, id.Issuer, id.Subject)
	if err != nil {
		return err
	}
	return s.startSession(ctx, a.OwnerID)
}
