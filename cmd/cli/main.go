// The command line tool, which is installed as boardie. The server is in cmd/boardie.
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/cli"
)

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	code := cli.Run(ctx, build.String(), os.Args[1:], os.Stdin, os.Stdout, os.Stderr)
	cancel()
	os.Exit(code)
}
