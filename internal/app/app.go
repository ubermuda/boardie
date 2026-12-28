// Package app puts the modules together into one server.
package app

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/netip"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/gravatar"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/live"
	"github.com/ubermuda/boardie/internal/mail"
	"github.com/ubermuda/boardie/internal/mcpserver"
	"github.com/ubermuda/boardie/internal/oauth"
	"github.com/ubermuda/boardie/internal/titles"
	"github.com/ubermuda/boardie/internal/updates"
	"github.com/ubermuda/boardie/internal/web"
)

const keepEvents = 7 * 24 * time.Hour

type App struct {
	Config  config.Config
	DB      database.DB
	Boards  *boards.Service
	Access  *access.Service
	Beta    *beta.Service
	Files   *attachments.Service
	Updates *updates.Service
	Hub     *live.Hub
	API     *api.Server
	Handler http.Handler
	stop    context.CancelFunc
	started []func(context.Context)
}

// New connects to the database, brings it up to date, and builds the server.
func New(ctx context.Context, c config.Config, version string) (*App, error) {
	d, err := database.Open(ctx, c.Database)
	if err != nil {
		return nil, err
	}
	a := &App{Config: c, DB: d}
	var mailer access.Mailer
	if c.SMTP.Host != "" {
		if mailer, err = mail.New(c.SMTP, c.URL); err != nil {
			d.Close()
			return nil, err
		}
	}
	signs := live.NewSigns()
	journal := limits.Journal(d, d, c.TeamTextMB<<20)
	text := limits.New(c.TeamTextMB<<20, core.TooLarge("There is no room for this. All boards together can have %s of text. Archive and delete some cards first.", limits.MB(c.TeamTextMB)),
		func(ctx context.Context, owner core.ID) (int64, error) { return d.TextSize(ctx, owner, limits.Row) })
	a.Boards = boards.NewService(d, d, journal, signs)
	a.Boards.Text, a.Boards.MostPeople, a.Boards.Titles = text, c.BoardPeople, titles.New(c.LinkTitles, c.Base.Hostname())
	a.Access = access.NewService(d, d, journal, a.Boards, mailer, c.URL)
	a.Access.Issuer, a.Access.Teams, a.Access.Text = c.OIDC.Issuer, c.Teams, text
	a.Access.Terms = access.Terms{Version: c.Terms.Version, URL: c.Terms.URL, Privacy: c.Terms.PrivacyURL}
	a.Beta = beta.NewService(d, d, journal, c.Teams, c.BetaInvitesEach)
	a.Beta.Access, a.Beta.Mailer, a.Beta.URL = a.Access, mailer, c.URL
	a.Access.Door = a.Beta
	if err := a.Access.Fits(ctx); err != nil {
		d.Close()
		return nil, err
	}
	files, err := attachments.OpenFiles(ctx, c.Files)
	if err != nil {
		d.Close()
		return nil, err
	}
	if a.Files, err = attachments.NewService(ctx, d, d, a.Boards, files, c.MaxUploadMB, c.TeamFilesMB); err != nil {
		d.Close()
		return nil, err
	}
	a.Access.Files = a.Files
	a.Hub = live.NewHub(d, d)
	a.Hub.On(signs.Handle)
	signs.Tell(a.Hub.Nudge)
	grants, err := oauth.New(ctx, d, d, a.Access, c.URL)
	if err != nil {
		d.Close()
		return nil, err
	}
	browsers, err := a.Access.Secret(ctx, "browsers")
	if err != nil {
		d.Close()
		return nil, err
	}
	running := version
	if !build.Comparable(version) {
		running = ""
	}
	a.Updates = updates.New(d, d, journal, func(ctx context.Context) (core.ID, error) {
		acc, err := a.Access.Account(ctx)
		return acc.OwnerID, err
	}, running, c.Releases)
	stopping, stop := context.WithCancel(context.Background())
	a.stop = stop
	var hidden []netip.Addr
	if !c.OnlyLocal {
		hidden = gateways()
	}
	a.API = api.New(api.Deps{
		Config: c, Version: version, Boards: a.Boards, Access: a.Access, Beta: a.Beta, OAuth: grants, Attachments: a.Files, Updates: a.Updates, Gravatar: gravatar.New(c.Gravatar), Hub: a.Hub, Signs: signs, Journal: d,
		Network:  access.Network{Base: c.Base, Proxies: c.Proxies, Gateways: hidden},
		Sessions: d.Sessions(), Ping: d.Ping, Stopping: stopping, BrowserSecret: browsers,
	})
	r := chi.NewRouter()
	r.Use(api.Recover, a.API.Secure, api.InTime)
	a.API.Mount(r)
	a.API.MountOIDC(r)
	a.API.MountMCP(r, mcpserver.New(a.Boards, a.Files, a.Access, c.URL, version))
	site := web.New(a.API)
	site.Mount(r)
	a.started = append(a.started, site.Run)
	a.Handler = r
	return a, nil
}

// Run does the work behind the scenes until ctx ends.
func (a *App) Run(ctx context.Context) {
	for _, fn := range a.started {
		go fn(ctx)
	}
	go a.tidy(ctx)
	go a.Updates.Run(ctx)
	a.Hub.Run(ctx)
}

func (a *App) tidy(ctx context.Context) {
	for {
		if err := a.DB.Prune(ctx, time.Now().Add(-keepEvents)); err != nil && ctx.Err() == nil {
			slog.Warn("removing old events failed", "error", err)
		}
		if err := a.DB.PruneSessions(ctx); err != nil && ctx.Err() == nil {
			slog.Warn("removing old sessions failed", "error", err)
		}
		if err := a.DB.PruneOAuth(ctx); err != nil && ctx.Err() == nil {
			slog.Warn("removing old approvals failed", "error", err)
		}
		if err := errors.Join(a.Access.Tidy(ctx), a.Beta.Tidy(ctx)); err != nil && ctx.Err() == nil {
			slog.Warn("removing old invites failed", "error", err)
		}
		if err := a.Files.Sweep(ctx); err != nil && ctx.Err() == nil {
			slog.Warn("cleaning up attachments failed", "error", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(6 * time.Hour):
		}
	}
}

// Stop ends the live streams, so the server can finish what it is doing.
func (a *App) Stop() { a.stop() }

func (a *App) Close() {
	a.stop()
	a.DB.Close()
}
