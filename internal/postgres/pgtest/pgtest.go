// Package pgtest gives tests a real PostgreSQL with an empty database each.
package pgtest

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/testcontainers/testcontainers-go"
	tcpostgres "github.com/testcontainers/testcontainers-go/modules/postgres"

	"github.com/ubermuda/boardie/internal/postgres"
)

var (
	once   sync.Once
	server string
	failed error
	n      atomic.Int64
)

func start() {
	// A server that runs already, for a computer without Docker.
	if server = os.Getenv("BOARDIE_TEST_POSTGRES_URL"); server != "" {
		return
	}
	image := os.Getenv("BOARDIE_TEST_POSTGRES")
	if image == "" {
		image = "postgres:18-alpine"
	}
	ctx := context.Background()
	run := func() (*tcpostgres.PostgresContainer, error) {
		return tcpostgres.Run(ctx, image,
			tcpostgres.WithUsername("postgres"), tcpostgres.WithPassword("test"), tcpostgres.BasicWaitStrategies(),
			testcontainers.WithCmdArgs("-c", "fsync=off", "-c", "max_connections=300"))
	}
	c, err := run()
	// Packages are tested at the same time and share a cleanup container. The
	// library fails when it finds that one half started by another package.
	for i := 0; i < 5 && err != nil && strings.Contains(err.Error(), "reaper"); i++ {
		time.Sleep(300 * time.Millisecond)
		c, err = run()
	}
	if err != nil {
		failed = err
		return
	}
	server, failed = c.ConnectionString(ctx, "sslmode=disable")
}

// URL returns the address of a new, empty database.
func URL(t testing.TB) string {
	t.Helper()
	once.Do(start)
	if failed != nil {
		t.Fatalf("starting PostgreSQL: %v", failed)
	}
	ctx := context.Background()
	c, err := pgx.Connect(ctx, server)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close(ctx)
	name := fmt.Sprintf("test%d_%d", os.Getpid(), n.Add(1))
	if _, err := c.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		t.Fatal(err)
	}
	u, err := url.Parse(server)
	if err != nil {
		t.Fatal(err)
	}
	u.Path = "/" + name
	return u.String()
}

// Open returns a new, empty and up to date database.
func Open(t testing.TB) *postgres.DB {
	t.Helper()
	d, err := postgres.Open(context.Background(), URL(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.Close)
	return d
}
