package api

import (
	"context"

	"github.com/danielgtaylor/huma/v2"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/updates"
)

const inUpdates = "New versions"

// person lets in whoever uses the web app, and no agents or scripts.
func person(ctx context.Context) error {
	if visitor(ctx).Actor.Automated() {
		return core.Forbidden("Only a person can do this.")
	}
	return nil
}

func (s *Server) updateRoutes(api huma.API) {
	add(api, operation("GET", "/updates", "get-updates", inUpdates, "See what is known about new versions", ""),
		func(ctx context.Context, _ *none) (v updates.Updates, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			return s.Updates.Get(ctx)
		})
	add(api, operation("PATCH", "/updates", "update-updates", inUpdates, "Turn the daily check on or off", ""),
		func(ctx context.Context, in *struct {
			Body struct {
				Daily bool `json:"daily"`
			}
		}) (v updates.Updates, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			return s.Updates.SetDaily(ctx, in.Body.Daily)
		})
	add(api, operation("POST", "/updates/check", "check-for-updates", inUpdates, "Ask GitHub for the latest release", "Sends nothing about this install."),
		func(ctx context.Context, _ *none) (v updates.Updates, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			return s.Updates.Check(ctx)
		})
	do(api, operation("POST", "/updates/dismiss", "dismiss-update", inUpdates, "Hide the message about a version", ""),
		func(ctx context.Context, in *struct {
			Body struct {
				Version string `json:"version" maxLength:"100"`
			}
		}) error {
			if err := person(ctx); err != nil {
				return err
			}
			return s.Updates.Dismiss(ctx, in.Body.Version)
		})
}
