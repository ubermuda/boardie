// Package app puts the modules together into one server.
package app

import (
	"context"
	"encoding/hex"
	"log/slog"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/live"
	"github.com/ubermuda/boardie/internal/mail"
	"github.com/ubermuda/boardie/internal/mcpserver"
	"github.com/ubermuda/boardie/internal/oauth"
	"github.com/ubermuda/boardie/internal/updates"
	"github.com/ubermuda/boardie/internal/web"
)

const keepEvents = 7 * 24 * time.Hour

type App struct {
	Config  config.Config
	DB      database.DB
	Boards  *boards.Service
	Access  *access.Service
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
	a.Boards = boards.NewService(d, d, d)
	a.Access = access.NewService(d, d, d, mailer, c.URL)
	files, err := attachments.OpenFiles(ctx, c.Files)
	if err != nil {
		d.Close()
		return nil, err
	}
	if a.Files, err = attachments.NewService(ctx, d, d, a.Boards, files, c.MaxUploadMB); err != nil {
		d.Close()
		return nil, err
	}
	a.Hub = live.NewHub(d, d)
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
	a.Updates = updates.New(d, d, d, func(ctx context.Context) (core.ID, error) {
		acc, err := a.Access.Account(ctx)
		return acc.OwnerID, err
	}, running, c.Releases)
	stopping, stop := context.WithCancel(context.Background())
	a.stop = stop
	var hidden netip.Addr
	if !c.OnlyLocal {
		hidden = gateway()
	}
	a.API = api.New(api.Deps{
		Config: c, Version: version, Boards: a.Boards, Access: a.Access, OAuth: grants, Attachments: a.Files, Updates: a.Updates, Hub: a.Hub, Journal: d,
		Network:  access.Network{Base: c.Base, Proxies: c.Proxies, Gateway: hidden},
		Sessions: d.Sessions(), Ping: d.Ping, Stopping: stopping, BrowserSecret: browsers,
	})
	r := chi.NewRouter()
	r.Use(api.Recover, a.API.Secure, api.InTime)
	a.API.Mount(r)
	a.API.MountOIDC(r)
	a.API.MountMCP(r, mcpserver.New(a.Boards, a.Files, a.Access, c.URL, version))
	web.New(a.API).Mount(r)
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

// gateway finds the default gateway on Linux. In a container, connections
// that seem to come from it may come from anywhere.
func gateway() netip.Addr {
	b, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return netip.Addr{}
	}
	for _, line := range strings.Split(string(b), "\n") {
		f := strings.Fields(line)
		if len(f) < 3 || f[1] != "00000000" {
			continue
		}
		if ip, err := hex.DecodeString(f[2]); err == nil && len(ip) == 4 {
			return netip.AddrFrom4([4]byte{ip[3], ip[2], ip[1], ip[0]})
		}
	}
	return netip.Addr{}
}
