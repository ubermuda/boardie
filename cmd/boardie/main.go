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
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/sqlite"
	"github.com/ubermuda/boardie/internal/web"
)

const usage = `Usage: boardie [command]

  serve            run the server (default)
  reset-password [email]
                   print a link to choose a new password, for the owner or whoever has that email
  add-team <name>  print a link for the owner of a new team, with BOARDIE_TEAMS=true
  delete-team <email or ID>
                   see who is on a team, with BOARDIE_TEAMS=true. With --yes, delete it for good,
                   with all of its people, boards, and files
  pause-team <email> [message]
                   keep a team out until it is resumed. The email is of anybody on it, and all
                   of them see the message
  resume-team <email>
                   let a paused team in again
  seats [number]   for a hosted beta with BOARDIE_TEAMS=true: see how many people can be on the
                   server, or change that: 150, +50 for that many more, or none for no limit
  copy <address>   fill an empty database with everything from another one
  backup           write a copy of a SQLite database to standard output
  restore          replace a SQLite database with a copy from standard input
  assets           write the files for BOARDIE_ASSETS_URL to standard output, as a tar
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
		err = resetPassword(ctx, os.Args[2:])
	case "add-team":
		err = addTeam(ctx, os.Args[2:])
	case "delete-team":
		err = deleteTeam(ctx, os.Args[2:])
	case "pause-team":
		err = pauseTeam(ctx, os.Args[2:])
	case "resume-team":
		err = resumeTeam(ctx, os.Args[2:])
	case "seats":
		err = seats(ctx, os.Args[2:])
	case "copy":
		err = copyFrom(ctx, os.Args[2:])
	case "backup":
		err = backup(ctx)
	case "restore":
		err = restore(ctx)
	case "assets":
		err = web.WriteAssets(os.Stdout)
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
	release, err := database.Claim(ctx, c.Database)
	if err != nil {
		return err
	}
	defer release()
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

func resetPassword(ctx context.Context, args []string) error {
	if len(args) > 1 {
		return errors.New("give one email address, or none for the owner")
	}
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	link, err := a.Access.NewResetLink(ctx, strings.Join(args, ""))
	if err != nil {
		return err
	}
	fmt.Printf("Open this link to choose a new password. It works once, for one hour.\n\n%s\n", link)
	return nil
}

func addTeam(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return errors.New("give the name of the person who gets the link, such as: boardie add-team Linda")
	}
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	p, link, err := a.Access.AddTeam(ctx, strings.Join(args, " "))
	if err != nil {
		return err
	}
	fmt.Printf("Send this link to %s. It works once, for 7 days, and makes them the owner of a new team.\n\n%s\n", p.Name, link)
	return nil
}

func deleteTeam(ctx context.Context, args []string) error {
	rest := slices.DeleteFunc(slices.Clone(args), func(a string) bool { return a == "--yes" })
	if len(rest) != 1 || len(args)-len(rest) > 1 {
		return errors.New("give the email address of somebody on the team, or the ID of the team, such as: boardie delete-team linda@example.com")
	}
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	id, people, err := a.Access.Team(ctx, rest[0])
	if err != nil {
		return err
	}
	fmt.Printf("Team %s\n\n", id)
	for _, p := range people {
		line := plain(p.Name)
		if p.Email != "" {
			line += " <" + plain(p.Email) + ">"
		}
		if p.Owner() {
			line += ", the owner"
		}
		if p.Invited() {
			line += ", hasn’t come in yet"
		}
		fmt.Println("  " + line)
	}
	if len(rest) == len(args) {
		fmt.Println("\nNothing was deleted. Add --yes to delete these people and all of their boards and files. There is no way back, except a backup.")
		return nil
	}
	if err := a.Access.DeleteTeam(ctx, id); err != nil {
		return err
	}
	fmt.Println("\nThe team is deleted, with all of its boards and files.")
	return nil
}

// plain leaves out what a terminal acts on instead of showing it, because anybody chooses
// their own name, and could hide who else is on the team.
func plain(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.In(r, unicode.Bidi_Control, unicode.Zl, unicode.Zp) {
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
}

func pauseTeam(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return errors.New("give the email address of somebody on the team, such as: boardie pause-team linda@example.com")
	}
	return changeTeam(ctx, args[0], func(a *access.Service, owner core.ID) error {
		if err := a.PauseTeam(ctx, owner, strings.Join(args[1:], " ")); err != nil {
			return err
		}
		fmt.Printf("The team of %s is paused. Let them in again with: boardie resume-team %s\n", args[0], args[0])
		return nil
	})
}

func resumeTeam(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("give the email address of somebody on the team, such as: boardie resume-team linda@example.com")
	}
	return changeTeam(ctx, args[0], func(a *access.Service, owner core.ID) error {
		if err := a.ResumeTeam(ctx, owner); err != nil {
			return err
		}
		fmt.Printf("The team of %s can use Boardie.\n", args[0])
		return nil
	})
}

func changeTeam(ctx context.Context, email string, change func(a *access.Service, owner core.ID) error) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	owner, err := a.Access.TeamOf(ctx, email)
	if err != nil {
		return err
	}
	return change(a.Access, owner)
}

func copyFrom(ctx context.Context, args []string) error {
	if len(args) != 1 {
		return errors.New("give the address of the database to copy from, such as postgres://user:password@host/name or sqlite:/path/to/file")
	}
	c, err := config.Load()
	if err != nil {
		return err
	}
	from, err := database.OpenExisting(ctx, args[0])
	if err != nil {
		return fmt.Errorf("the database to copy from: %w", err)
	}
	defer from.Close()
	to, err := database.Open(ctx, c.Database)
	if err != nil {
		return fmt.Errorf("the database to copy to: %w", err)
	}
	defer to.Close()
	n, err := database.Copy(ctx, from, to)
	if err != nil {
		return err
	}
	fmt.Printf("Copied everything, %d rows. The other database is still there.\n", n)
	return nil
}

var errNotSQLite = errors.New("this is only for SQLite, use pg_dump and pg_restore for PostgreSQL")

func backup(ctx context.Context) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	if !strings.HasPrefix(c.Database, sqlite.Scheme) {
		return errNotSQLite
	}
	return sqlite.Backup(ctx, c.Database, os.Stdout)
}

func restore(ctx context.Context) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	if !strings.HasPrefix(c.Database, sqlite.Scheme) {
		return errNotSQLite
	}
	return sqlite.Restore(ctx, c.Database, os.Stdin)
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
