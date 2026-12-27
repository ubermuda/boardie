// Demo runs Boardie as a public demo: one board that everybody shares. It lets
// visitors in without signing in, allows only what the demo needs, puts the
// board back every hour, and stops for the month when a lot was downloaded.
//
// "demo visitors" shows how many came, by day.
//
// Boardie itself is not changed. Each visitor is one of 1,000 people with a made-up name.
// None of them owns the install, so Boardie also refuses them its settings.
package main

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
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
	if len(os.Args) > 1 && os.Args[1] == "visitors" {
		days, err := readDays(text("DEMO_VISITORS_FILE", "/data/visitors.json"))
		if err == nil {
			err = show(os.Stdout, days, 30)
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if err := run(); err != nil {
		slog.Error("the demo stopped", "error", err)
		os.Exit(1)
	}
}

func run() error {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	kept := text("DEMO_TRAFFIC_FILE", "/data/traffic.json")
	if err := leaveRoot(kept); err != nil {
		return err
	}
	used, err := openTraffic(kept, float64(number("DEMO_TRAFFIC_CENTS", 200))/100)
	if err != nil {
		return err
	}
	people := openVisitors(text("DEMO_VISITORS_FILE", "/data/visitors.json"))
	b := &boardie{program: text("DEMO_BOARDIE", "/usr/local/bin/boardie"), dir: text("DEMO_DIR", "/tmp/boardie"), most: int(number("DEMO_NAMES", 1000))}
	if err := b.prepare(ctx); err != nil {
		return err
	}
	defer b.stop()
	f := newFilter(b, used, people, int(number("DEMO_VISITORS", 200)))
	f.home, f.also = os.Getenv("DEMO_HOME"), strings.Fields(os.Getenv("DEMO_ALSO"))
	f.uncounted = os.Getenv("DEMO_UNCOUNTED")
	b.back = func() {
		f.guests.back()
		f.live.back()
	}
	go f.live.run(ctx)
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
			if err := people.save(); err != nil {
				slog.Warn("saving the visitors failed", "error", err)
			}
		case err := <-b.died:
			return errors.Join(errors.New("boardie stopped by itself"), err, used.save(), people.save())
		case err := <-failed:
			return err
		case <-ctx.Done():
			srv.Close()
			return errors.Join(used.save(), people.save())
		}
	}
}

const nobody = 65532 // Boardie's own user in its image

// leaveRoot gives a file, what is left of saving it, and their folder to an ordinary user, and
// goes on as that user. A new Fly.io disk belongs to root, so the container has to start as root.
func leaveRoot(file string) error {
	if os.Geteuid() != 0 {
		return nil
	}
	for _, path := range []string{filepath.Dir(file), file, file + ".new"} {
		if err := os.Chown(path, nobody, nobody); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return errors.Join(syscall.Setgroups(nil), syscall.Setgid(nobody), syscall.Setuid(nobody))
}

// untilNext is the time until the clock shows a whole hour, or a whole number
// of any other period.
func untilNext(every time.Duration) time.Duration {
	now := time.Now()
	return now.Truncate(every).Add(every).Sub(now)
}
