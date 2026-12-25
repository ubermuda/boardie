// Demo runs Boardie as a public demo: one board that everybody shares. It lets
// visitors in without signing in, allows only what the demo needs, puts the
// board back every hour, and stops for the month when a lot was downloaded.
//
// Boardie itself is not changed. Visitors come in as an agent, so Boardie also
// refuses to show or change its settings and keys.
package main

import (
	"context"
	_ "embed"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"
)

func number(name string, def int64) int64 {
	if n, err := strconv.ParseInt(os.Getenv(name), 10, 64); err == nil && n > 0 {
		return n
	}
	return def
}

func text(name, def string) string {
	if s := os.Getenv(name); s != "" {
		return s
	}
	return def
}

func main() {
	if err := run(); err != nil {
		slog.Error("the demo stopped", "error", err)
		os.Exit(1)
	}
}

func run() error {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	used, err := openTraffic(text("DEMO_TRAFFIC_FILE", "/data/traffic.json"), number("DEMO_TRAFFIC_GB", 20)*1e9)
	if err != nil {
		return err
	}
	b := &boardie{program: text("DEMO_BOARDIE", "/usr/local/bin/boardie"), dir: text("DEMO_DIR", "/tmp/boardie")}
	if err := b.prepare(ctx); err != nil {
		return err
	}
	defer b.stop()
	f := newFilter(b, used, int(number("DEMO_VISITORS", 200)))
	srv := &http.Server{Addr: text("DEMO_LISTEN", ":8080"), Handler: f, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 20 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 16 << 10}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	slog.Info("the demo is ready", "listening", srv.Addr)

	every := time.Duration(number("DEMO_RESET_MINUTES", 60)) * time.Minute
	reset := time.NewTimer(untilNext(every))
	save := time.NewTicker(30 * time.Second)
	for {
		select {
		case <-reset.C:
			if err := b.reset(ctx); err != nil {
				return err
			}
			f.forget()
			slog.Info("the board is back as it was", "sentThisMonth", used.sent())
			reset.Reset(untilNext(every))
		case <-save.C:
			if err := used.save(); err != nil {
				slog.Warn("saving the traffic failed", "error", err)
			}
		case err := <-b.died:
			return errors.Join(errors.New("boardie stopped by itself"), err, used.save())
		case err := <-failed:
			return err
		case <-ctx.Done():
			srv.Close()
			return used.save()
		}
	}
}

// untilNext is the time until the clock shows a whole hour, or a whole number
// of any other period.
func untilNext(every time.Duration) time.Duration {
	now := time.Now()
	return now.Truncate(every).Add(every).Sub(now)
}
