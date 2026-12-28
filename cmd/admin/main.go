// Admin is the page for whoever runs a hosted Boardie. It isn't part of the image, and has the
// same settings as the server, whose database it opens. See ADR-025.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/ubermuda/boardie/internal/admin"
	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "admin:", err)
		os.Exit(1)
	}
}

func run() error {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	s, err := admin.New(a, strings.FieldsFunc(strings.ToLower(os.Getenv("BOARDIE_ADMIN_HOSTS")), func(r rune) bool { return r == ',' || r == ' ' }))
	if err != nil {
		return err
	}
	listen := os.Getenv("BOARDIE_ADMIN_LISTEN")
	if listen == "" {
		listen = "127.0.0.1:8099"
	}
	if err := admin.Private(listen); err != nil {
		return err
	}
	srv := &http.Server{Addr: listen, Handler: s.Handler(), ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 20 * time.Second, IdleTimeout: time.Minute}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	slog.Info("ready", "listening", listen, "version", build.String())
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	end, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := srv.Shutdown(end); !errors.Is(err, context.DeadlineExceeded) {
		return err
	}
	return nil
}
