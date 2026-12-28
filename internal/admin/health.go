package admin

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	patience = 3 * time.Second
	// fresh is how long an answer is used again. Every page has a sign for something wrong.
	fresh = 10 * time.Second
	// low is how much of a disk has to be free, in percent.
	low = 10
)

// line is one thing that was looked at.
type line struct {
	Name       string
	OK         bool
	Text, More string
}

type report struct {
	Lines []line
	// Disk is nil when the files aren't in a folder here.
	Disk *disk
}

type disk struct {
	Used, All, Free int64
	OK              bool
	// Full is what it would take if every team used all it can.
	Full  int64
	Teams int
}

func (d disk) Percent() int64 { return d.Used * 100 / max(d.All, 1) }

func (r report) Wrong() (n int) {
	for _, l := range r.Lines {
		if !l.OK {
			n++
		}
	}
	if r.Disk != nil && !r.Disk.OK {
		n++
	}
	return n
}

type checked struct {
	mu sync.Mutex
	at time.Time
	is report
}

// look checks everything, unless it just did.
func (s *Server) look(ctx context.Context) report {
	s.health.mu.Lock()
	defer s.health.mu.Unlock()
	if time.Since(s.health.at) > fresh {
		// Whoever asked may leave, and the next one gets the same answer.
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*patience)
		defer cancel()
		s.health.is = report{Lines: []line{s.boardie(ctx), s.database(ctx)}, Disk: s.disk(ctx)}
		s.health.at = time.Now()
	}
	return s.health.is
}

func (s *Server) checks(r *http.Request) (string, any, error) {
	return "Health", s.look(r.Context()), nil
}

// boardie asks the server at its public address, as everybody does.
func (s *Server) boardie(ctx context.Context) line {
	l := line{Name: "Boardie", Text: "Doesn’t answer at " + s.app.Config.URL}
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.app.Config.URL+"/api/v1/session", nil)
	if err != nil {
		return l
	}
	start := time.Now()
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return l
	}
	defer res.Body.Close()
	var is struct{ Version string }
	if err := json.NewDecoder(http.MaxBytesReader(nil, res.Body, 64<<10)).Decode(&is); err != nil || res.StatusCode != http.StatusOK {
		l.Text = "Answers with an error at " + s.app.Config.URL
		return l
	}
	l.OK, l.Text, l.More = true, "Answers in "+took(start), "Version "+is.Version
	return l
}

func (s *Server) database(ctx context.Context) line {
	l := line{Name: "Database", Text: "Doesn’t answer"}
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	start := time.Now()
	if s.app.DB.Ping(ctx) != nil {
		return l
	}
	l.OK, l.Text = true, "Answers in "+took(start)
	if n, err := s.app.DB.Size(ctx); err == nil {
		l.More = size(n)
	}
	return l
}

func took(since time.Time) string {
	return fmt.Sprintf("%d ms", max(time.Since(since).Milliseconds(), 1))
}

func (s *Server) disk(ctx context.Context) *disk {
	c := s.app.Config
	if strings.Contains(c.Files, "://") {
		return nil
	}
	var at syscall.Statfs_t
	if err := syscall.Statfs(c.Files, &at); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return &disk{}
	}
	block := int64(at.Bsize)
	d := &disk{Free: int64(at.Bavail) * block, Used: int64(at.Blocks-at.Bfree) * block}
	d.All = d.Used + d.Free // without what only the system can use
	d.OK = d.Free*100 >= d.All*low
	if c.TeamFilesMB > 0 && c.TeamTextMB > 0 {
		if teams, err := s.app.Access.AllTeams(ctx); err == nil && len(teams) > 0 {
			// Twice, for the trash and what is kept of the events. See ADR-020.
			d.Teams, d.Full = len(teams), 2*int64(len(teams))*(c.TeamFilesMB+c.TeamTextMB)<<20
		}
	}
	return d
}
