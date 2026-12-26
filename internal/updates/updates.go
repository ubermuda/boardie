// Package updates finds out whether there is a newer release of the app. It
// only tells: it never downloads or installs anything. It asks when somebody
// clicks the button, or once a day when that is turned on.
package updates

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"sync"
	"time"

	"golang.org/x/mod/semver"

	"github.com/ubermuda/boardie/internal/core"
)

const (
	day   = 24 * time.Hour
	fresh = time.Minute // clicking again sooner gives the same answer
)

// Release is a published version.
type Release struct {
	Version     string    `json:"version" doc:"Such as 1.2.3"`
	URL         string    `json:"url" doc:"Its page on GitHub"`
	Notes       string    `json:"notes" doc:"What is new, in Markdown, without the list of pull requests that GitHub adds. Can be empty."`
	PublishedAt time.Time `json:"publishedAt"`
}

// State is what the database keeps.
type State struct {
	Daily     bool
	CheckedAt *time.Time
	Latest    *Release // nil when nothing has been released, or nobody has asked yet
	Dismissed string   // the version the person has seen the message about
}

// Updates is what people see.
type Updates struct {
	Daily     bool       `json:"daily" doc:"Look once a day"`
	CheckedAt *time.Time `json:"checkedAt,omitempty" doc:"The last time GitHub answered"`
	Latest    *Release   `json:"latest,omitempty" doc:"The latest release. Absent when there is none."`
	Newer     bool       `json:"newer" doc:"The latest release is newer than this version. Always false when it isn’t known which release this version is based on."`
}

// Notice is the message about a new version.
type Notice struct {
	Version string `json:"version"`
	URL     string `json:"url"`
}

type Store interface {
	Updates(context.Context) (State, error)
	SaveUpdates(context.Context, State) error
}

type Service struct {
	store   Store
	tx      core.Transactor
	journal core.Journal
	owner   func(context.Context) (core.ID, error)
	version string // empty when it isn't known which release this is based on
	url     string
	http    *http.Client
	asking  sync.Mutex
	wake    chan struct{}
}

// New takes the version that is running, or nothing when it isn't known
// which release it is based on, and the address that answers with the latest release.
func New(store Store, tx core.Transactor, journal core.Journal, owner func(context.Context) (core.ID, error), version, url string) *Service {
	return &Service{
		store: store, tx: tx, journal: journal, owner: owner, version: version, url: url,
		http: &http.Client{Timeout: 10 * time.Second}, wake: make(chan struct{}, 1),
	}
}

func (s *Service) newer(r *Release) bool {
	return r != nil && s.version != "" && semver.Compare("v"+r.Version, "v"+s.version) > 0
}

func (s *Service) view(st State) Updates {
	return Updates{Daily: st.Daily, CheckedAt: st.CheckedAt, Latest: st.Latest, Newer: s.newer(st.Latest)}
}

func (s *Service) notice(st State) *Notice {
	if !st.Daily || !s.newer(st.Latest) || st.Latest.Version == st.Dismissed {
		return nil
	}
	return &Notice{Version: st.Latest.Version, URL: st.Latest.URL}
}

func (s *Service) Get(ctx context.Context) (Updates, error) {
	st, err := s.store.Updates(ctx)
	return s.view(st), err
}

// Notice returns nil when there is nothing to tell.
func (s *Service) Notice(ctx context.Context) (*Notice, error) {
	st, err := s.store.Updates(ctx)
	return s.notice(st), err
}

// Check asks now. Whoever asks sees the answer, so there is no message after it.
func (s *Service) Check(ctx context.Context) (Updates, error) {
	return s.check(ctx, true)
}

func (s *Service) check(ctx context.Context, seen bool) (Updates, error) {
	s.asking.Lock()
	defer s.asking.Unlock()
	st, err := s.store.Updates(ctx)
	if err != nil {
		return Updates{}, err
	}
	latest, at := st.Latest, st.CheckedAt
	if at == nil || time.Since(*at) > fresh {
		if latest, err = s.ask(ctx); err != nil {
			return Updates{}, err
		}
		now := core.Now()
		at = &now
	}
	return s.change(ctx, func(st *State) {
		st.Latest, st.CheckedAt = latest, at
		if seen && latest != nil {
			st.Dismissed = latest.Version
		}
	})
}

// SetDaily turns the daily check on or off. The first one follows right away.
func (s *Service) SetDaily(ctx context.Context, on bool) (Updates, error) {
	u, err := s.change(ctx, func(st *State) { st.Daily = on })
	if err == nil && on {
		select {
		case s.wake <- struct{}{}:
		default:
		}
	}
	return u, err
}

// Dismiss hides the message about a version for good, in every browser.
func (s *Service) Dismiss(ctx context.Context, version string) error {
	_, err := s.change(ctx, func(st *State) { st.Dismissed = version })
	return err
}

// change saves something, and tells the open pages when the message changes.
func (s *Service) change(ctx context.Context, fn func(*State)) (u Updates, err error) {
	owner, err := s.owner(ctx)
	if err != nil {
		return u, err
	}
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, owner); err != nil {
			return err
		}
		st, err := s.store.Updates(ctx)
		if err != nil {
			return err
		}
		was := s.notice(st)
		fn(&st)
		u = s.view(st)
		if err := s.store.SaveUpdates(ctx, st); err != nil {
			return err
		}
		is := s.notice(st)
		if was == nil && is == nil || was != nil && is != nil && *was == *is {
			return nil
		}
		c := core.Gone("update", owner)
		if is != nil {
			c = core.Set("update", owner, is)
		}
		return core.Publish(ctx, s.journal, core.Actor{OwnerID: owner, Name: "Boardie"}, core.Event{Type: "update.changed", To: []core.ID{owner}, Changes: []core.Change{c}})
	})
	return u, err
}

var errSilent = core.Unavailable("GitHub can’t be reached. Check the server’s internet connection, or try again later.")

// ask makes the only request this app makes without somebody asking each time. It says
// nothing about the install, not even its version.
func (s *Service) ask(ctx context.Context) (*Release, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "boardie")
	res, err := s.http.Do(req)
	if err != nil {
		slog.Info("looking for a new version failed", "error", err)
		return nil, errSilent
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusNotFound { // nothing has been released
		return nil, nil
	}
	r, err := read(res)
	if err != nil {
		slog.Warn("looking for a new version failed", "error", err)
		return nil, core.Unavailable("GitHub gave no useful answer. Try again later.")
	}
	return r, nil
}

func read(res *http.Response) (*Release, error) {
	if res.StatusCode != http.StatusOK {
		return nil, errors.New(res.Status)
	}
	var v struct {
		Tag         string    `json:"tag_name"`
		URL         string    `json:"html_url"`
		Body        string    `json:"body"`
		PublishedAt time.Time `json:"published_at"`
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&v); err != nil {
		return nil, err
	}
	if !semver.IsValid(v.Tag) || !strings.HasPrefix(v.URL, "https://") {
		return nil, fmt.Errorf("not a release: %q at %q", v.Tag, v.URL)
	}
	// Below this mark GitHub lists every pull request, which is only for its own page.
	notes, _, _ := strings.Cut(v.Body, "<!-- Release notes generated")
	return &Release{Version: v.Tag[1:], URL: v.URL, Notes: strings.TrimSpace(notes), PublishedAt: v.PublishedAt}, nil
}

// Run looks once a day while that is turned on, until ctx ends. When it
// fails, it tries again an hour later.
func (s *Service) Run(ctx context.Context) {
	for {
		if st, err := s.store.Updates(ctx); err == nil && st.Daily && (st.CheckedAt == nil || time.Since(*st.CheckedAt) >= day) {
			s.check(ctx, false)
		}
		select {
		case <-ctx.Done():
			return
		case <-s.wake:
		case <-time.After(time.Hour):
		}
	}
}
