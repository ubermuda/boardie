// The command line tool, which is installed as boardie. The server is in cmd/boardie.
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/ubermuda/boardie/internal/cli"
)

// version is set when building a release.
var version = "dev"

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	code := cli.Run(ctx, version, os.Args[1:], os.Stdin, os.Stdout, os.Stderr)
	cancel()
	os.Exit(code)
}
