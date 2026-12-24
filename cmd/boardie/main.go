// Boardie is a small, fast, self-hosted kanban board.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
)

const usage = `Usage: boardie [command]

  serve            run the server (default)
  reset-password   print a link to choose a new password
  health           check that a running server answers
  openapi          print the API description
  version          print the version

Settings come from the environment. BOARDIE_URL and BOARDIE_DATABASE_URL are required.
`

func main() {
	command := "serve"
	if len(os.Args) > 1 {
		command = os.Args[1]
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	var err error
	switch command {
	case "serve":
		err = serve(ctx)
	case "reset-password":
		err = resetPassword(ctx)
	case "health":
		err = health(ctx)
	case "openapi":
		var b []byte
		if b, err = api.OpenAPI(build.Version); err == nil {
			_, err = os.Stdout.Write(append(b, '\n'))
		}
	case "version":
		fmt.Println(build.String())
	default:
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "boardie:", err)
		os.Exit(1)
	}
}

func serve(ctx context.Context) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	go a.Run(ctx)
	srv := &http.Server{Addr: c.Listen, Handler: a.Handler, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	slog.Info("ready", "address", c.URL, "listening", c.Listen, "version", build.String())
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	a.Stop()
	end, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(end); !errors.Is(err, context.DeadlineExceeded) {
		return err
	}
	return nil
}

func resetPassword(ctx context.Context) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	link, err := a.Access.NewResetLink(ctx)
	if err != nil {
		return err
	}
	fmt.Printf("Open this link to choose a new password. It works once, for one hour.\n\n%s\n", link)
	return nil
}

func health(ctx context.Context) error {
	listen := os.Getenv(config.Prefix + "LISTEN")
	if listen == "" {
		listen = ":8080"
	}
	_, port, err := net.SplitHostPort(listen)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://127.0.0.1:"+port+"/healthz", nil)
	if err != nil {
		return err
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("the server answered %s", res.Status)
	}
	return nil
}
