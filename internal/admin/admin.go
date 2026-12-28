// Package admin is the page for whoever runs a hosted Boardie: seats, the waiting list, teams, and whether
// everything works. It is a program of its own (cmd/admin), so no other install has it. It never
// shows what is on a board. See ADR-026.
package admin

import (
	"bytes"
	"context"
	"embed"
	"errors"
	"fmt"
	"html/template"
	"io/fs"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
)

//go:embed files pages.html
var built embed.FS

// Server has no sign-in: whoever reaches it can use it. So it only listens where nobody else
// comes, and answers only to its own names.
type Server struct {
	app *app.App
	// hosts are the names that it can be opened with.
	hosts   []string
	pages   *template.Template
	health  checked
	sending sending
}

// New takes the names it can be opened with, besides those of the computer itself.
func New(a *app.App, hosts []string) (*Server, error) {
	if !a.Config.Teams {
		return nil, errors.New("this page is for a server with several teams, with BOARDIE_TEAMS=true")
	}
	s := &Server{app: a, hosts: append([]string{"localhost", "127.0.0.1", "::1"}, hosts...)}
	var err error
	s.pages, err = template.New("").Funcs(template.FuncMap{"icon": icon, "day": day, "since": since, "ended": ended, "mb": mb, "size": size, "percent": percent}).ParseFS(built, "pages.html")
	return s, err
}

func (s *Server) Handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /{$}", s.page("seats", s.seats))
	m.HandleFunc("POST /seats", s.change("seats", s.seats, s.addSeats))
	for path, do := range map[string]func(*http.Request) error{
		"/waiting/first": s.inviteFirst, "/waiting/{id}/invite": s.inviteWaiting, "/waiting/{id}/remove": s.removeWaiting,
		"/invitations": s.inviteAddress, "/invitations/{id}/again": s.sendAgain, "/invitations/{id}/withdraw": s.withdraw,
	} {
		m.HandleFunc("POST "+path, s.change("seats", s.seats, s.sending.alone(do)))
	}
	m.HandleFunc("GET /teams", s.page("teams", s.teams))
	m.HandleFunc("GET /teams/{owner}", s.page("team", s.team))
	m.HandleFunc("POST /teams/{owner}/pause", s.change("team", s.team, func(r *http.Request) error {
		t, err := s.find(r)
		if err != nil {
			return err
		}
		return s.app.Access.PauseTeam(r.Context(), t.Owner, strings.ReplaceAll(r.PostFormValue("message"), "\r\n", "\n"))
	}))
	m.HandleFunc("POST /teams/{owner}/resume", s.change("team", s.team, func(r *http.Request) error {
		t, err := s.find(r)
		if err != nil {
			return err
		}
		return s.app.Access.ResumeTeam(r.Context(), t.Owner)
	}))
	m.HandleFunc("GET /health", s.page("health", s.checks))
	files, _ := fs.Sub(built, "files")
	m.Handle("GET /files/", http.StripPrefix("/files/", http.FileServerFS(files)))
	// Another website that is open in the same browser could send a form here.
	same := http.NewCrossOriginProtection().Handler(m)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Nor can it take this address for its own name, and then read the answers.
		if !slices.Contains(s.hosts, name(r.Host)) {
			http.Error(w, "This page doesn’t open with this name. List it in BOARDIE_ADMIN_HOSTS.", http.StatusMisdirectedRequest)
			return
		}
		// Nor can it measure how long an answer takes, which says whether a name was found. A link
		// to a page still works.
		if from := r.Header.Get("Sec-Fetch-Site"); (from == "cross-site" || from == "same-site") && (r.Header.Get("Sec-Fetch-Mode") != "navigate" || r.URL.RawQuery != "") {
			http.Error(w, "This request came from another website.", http.StatusForbidden)
			return
		}
		h := w.Header()
		h.Set("Content-Security-Policy", "default-src 'none'; style-src 'self' 'unsafe-inline'; script-src 'self'; font-src 'self'; img-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "same-origin")
		h.Set("Cache-Control", "no-store")
		same.ServeHTTP(w, r)
	})
}

// tailnet is where Tailscale and some others have their private addresses.
var tailnet = netip.MustParsePrefix("100.64.0.0/10")

// Private returns an error for an address to listen on that others could reach. Anything but a
// browser can say that it opened the page with the right name.
func Private(listen string) error {
	host, _, err := net.SplitHostPort(listen)
	if err != nil {
		return err
	}
	if host == "localhost" {
		return nil
	}
	a, err := netip.ParseAddr(host)
	a = a.Unmap()
	if err != nil || !a.IsLoopback() && !a.IsPrivate() && !tailnet.Contains(a) {
		return fmt.Errorf("BOARDIE_ADMIN_LISTEN can’t be %s: this page has no sign-in, so it only listens on this computer, or on an IP address in a private network", listen)
	}
	return nil
}

func name(host string) string {
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return strings.ToLower(strings.Trim(host, "[]"))
}

// view is what a page needs.
type view struct {
	At, Title string
	// Problem is why what was asked for didn't work.
	Problem string
	Data    any
	// Wrong is how many things there are to look at under Health.
	Wrong int
}

type loader func(r *http.Request) (title string, data any, err error)

func (s *Server) page(at string, load loader) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) { s.show(w, r, at, load, nil) }
}

// change does something, and shows the page again: as it is now, or with why it didn't work.
func (s *Server) change(at string, load loader, do func(r *http.Request) error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
		if err := do(r); err != nil {
			s.show(w, r, at, load, err)
			return
		}
		to := "/"
		if o := r.PathValue("owner"); o != "" {
			to = "/teams/" + o
		}
		http.Redirect(w, r, to, http.StatusSeeOther)
	}
}

func (s *Server) show(w http.ResponseWriter, r *http.Request, at string, load loader, problem error) {
	status := http.StatusOK
	v := view{At: at}
	fail := func(err error) {
		var known *core.Error
		status, v.Problem = http.StatusInternalServerError, "Something went wrong. The log of this program says what."
		if errors.As(err, &known) {
			status, v.Problem = http.StatusBadRequest, known.Message
			if known.Kind == core.KindNotFound {
				status = http.StatusNotFound
			}
		} else {
			slog.Error("the page failed", "page", at, "error", err)
		}
	}
	if problem != nil {
		fail(problem)
	}
	var err error
	if v.Title, v.Data, err = load(r); err != nil {
		fail(err)
		at, v.Title = "problem", "Boardie beta"
	}
	v.Wrong = s.look(r.Context()).Wrong()
	var out bytes.Buffer
	if err := s.pages.ExecuteTemplate(&out, at, v); err != nil {
		slog.Error("the page failed", "page", at, "error", err)
		http.Error(w, "Something went wrong. The log of this program says what.", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(status)
	w.Write(out.Bytes())
}

// Seats

type seatsData struct {
	beta.Seats
	Limited bool
	invites
}

func (s *Server) seats(r *http.Request) (string, any, error) {
	v, err := s.app.Beta.Seats(r.Context())
	limited := core.KindOf(err) != core.KindNotFound
	if limited && err != nil {
		return "Seats", nil, err
	}
	i, err := s.invites(r, v)
	return "Seats", seatsData{v, limited, i}, err
}

const mostSeats = 1_000_000

func (s *Server) addSeats(r *http.Request) error {
	n, err := strconv.Atoi(r.PostFormValue("seats"))
	if err != nil || n < 1 || n > mostSeats {
		return core.Invalid("Enter how many seats to add, from 1 to %d.", mostSeats)
	}
	return s.app.Beta.SetSeats(r.Context(), func(was *int) (*int, error) {
		if was != nil {
			n += *was
		}
		if n > mostSeats {
			return nil, core.Invalid("There can’t be more than %d seats.", mostSeats)
		}
		return &n, nil
	})
}

// Teams

type team struct {
	access.Team
	Files, Text         int64 // bytes
	MostFiles, MostText int64 // MB, or 0 without a limit
	// Terms says whether people are asked to agree to some, and Accepted who did.
	Terms    bool
	Accepted map[core.ID]access.Accepted
}

func (t team) In() (n int) {
	for _, p := range t.People {
		if p.CanSignIn() {
			n++
		}
	}
	return n
}

// Nearly full, so that somebody has to do something soon.
func (t team) FilesFull() bool { return percent(t.Files, t.MostFiles) >= 95 }
func (t team) TextFull() bool  { return percent(t.Text, t.MostText) >= 95 }

// plain is what a shell reads as nothing but text. An email address can have a ; or a $ in it.
var plain = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._+@-]*$`)

// Command deletes the team, once it is run with --yes.
func (t team) Command() string {
	who := t.First().Email
	if !plain.MatchString(who) {
		who = string(t.Owner)
	}
	return "boardie delete-team " + who
}

// By is the name of whoever invited somebody.
func (t team) By(p access.Person) string {
	for _, q := range t.People {
		if p.By(q.ID) {
			return q.Name
		}
	}
	if p.InvitedBy != nil {
		return "Somebody who left"
	}
	return "You"
}

// Invites are those who can still come in.
func (t team) Invites() (all []access.Person) {
	for _, p := range t.People {
		if !p.CanSignIn() && p.InviteUntil != nil && p.InviteUntil.After(core.Now()) {
			all = append(all, p)
		}
	}
	return all
}

func (s *Server) measure(ctx context.Context, t access.Team) (v team, err error) {
	v = team{Team: t, MostFiles: s.app.Config.TeamFilesMB, MostText: s.app.Config.TeamTextMB}
	if v.Files, err = s.app.Files.Size(ctx, t.Owner); err != nil {
		return v, err
	}
	v.Text, err = s.app.DB.TextSize(ctx, t.Owner, limits.Row)
	return v, err
}

// perPage is how many teams show at once, because each has to be measured. It is the same for
// those who wait.
const perPage = 50

// part is how many of all to show, and how many more the next press shows.
func part(r *http.Request, all int) (show, more, next int) {
	show, _ = strconv.Atoi(r.FormValue("show"))
	show = min(max(show, perPage), all)
	return show, min(all-show, perPage), show + perPage
}

type teamsData struct {
	Teams               []team
	All, More, Next     int
	Find                string
	MostFiles, MostText int64
}

func (s *Server) teams(r *http.Request) (string, any, error) {
	all, err := s.app.Access.AllTeams(r.Context())
	if err != nil {
		return "", nil, err
	}
	d := teamsData{All: len(all), Find: strings.TrimSpace(r.FormValue("find")), MostFiles: s.app.Config.TeamFilesMB, MostText: s.app.Config.TeamTextMB}
	if d.Find != "" {
		find := strings.ToLower(d.Find)
		all = slices.DeleteFunc(all, func(t access.Team) bool {
			return !slices.ContainsFunc(t.People, func(p access.Person) bool {
				return strings.Contains(strings.ToLower(p.Name), find) || strings.Contains(strings.ToLower(p.Email), find)
			})
		})
	}
	var show int
	show, d.More, d.Next = part(r, len(all))
	for _, t := range all[:show] {
		v, err := s.measure(r.Context(), t)
		if err != nil {
			return "", nil, err
		}
		d.Teams = append(d.Teams, v)
	}
	return "Teams", d, nil
}

// find returns the team in the address.
func (s *Server) find(r *http.Request) (access.Team, error) {
	all, err := s.app.Access.AllTeams(r.Context())
	if err != nil {
		return access.Team{}, err
	}
	for _, t := range all {
		if string(t.Owner) == r.PathValue("owner") {
			return t, nil
		}
	}
	return access.Team{}, core.NotFound("There is no such team. It may have been deleted.")
}

func (s *Server) team(r *http.Request) (string, any, error) {
	t, err := s.find(r)
	if err != nil {
		return "", nil, err
	}
	v, err := s.measure(r.Context(), t)
	if err != nil {
		return "", nil, err
	}
	v.Accepted, err = s.accepted(r.Context())
	v.Terms = s.app.Config.Terms.Version != ""
	return t.First().Name + "’s team", v, err
}

// What the pages write

func icon(name string, size int) (template.HTML, error) {
	b, err := built.ReadFile(path.Join("files/icons", name+".svg"))
	if err != nil {
		return "", err
	}
	_, s, _ := strings.Cut(string(b), "<svg")
	_, s, _ = strings.Cut(s, ">")
	return template.HTML(fmt.Sprintf(`<svg width="%d" height="%d" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">%s`, size, size, strings.TrimSpace(s))), nil
}

func day(at any) string {
	var t time.Time
	switch v := at.(type) {
	case time.Time:
		t = v
	case *time.Time:
		if v == nil {
			return "Never"
		}
		t = *v
	}
	t = t.Local()
	now := time.Now()
	switch t.Format(time.DateOnly) {
	case now.Format(time.DateOnly):
		return "Today"
	case now.AddDate(0, 0, -1).Format(time.DateOnly):
		return "Yesterday"
	}
	if t.Year() != now.Year() {
		return t.Format("Jan 2, 2006")
	}
	return t.Format("Jan 2")
}

func ended(at time.Time) bool { return !at.After(core.Now()) }

// since is day inside a sentence.
func since(at any) string {
	switch d := day(at); d {
	case "Today", "Yesterday", "Never":
		return strings.ToLower(d)
	default:
		return d
	}
}

// mb is for what has a limit in MB. Anything at all is at least 1.
func mb(n int64) int64 { return (n + 1<<20 - 1) >> 20 }

func size(n int64) string {
	switch {
	case n >= 10<<30:
		return fmt.Sprintf("%d GB", n>>30)
	case n >= 1<<30:
		return fmt.Sprintf("%.1f GB", float64(n)/(1<<30))
	}
	return fmt.Sprintf("%d MB", mb(n))
}

// percent is how full something is, of a number of MB.
func percent(n, most int64) int64 {
	if most == 0 {
		return 0
	}
	return min(100, max(1, n*100/(most<<20)))
}
