// Package api is the HTTP side of the app: the JSON API that the web app,
// scripts and agents share, its live stream, and signing in.
package api

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/alexedwards/scs/v2"
	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"
	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/httprate"
	"github.com/klauspost/compress/gzhttp"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/gravatar"
	"github.com/ubermuda/boardie/internal/live"
	"github.com/ubermuda/boardie/internal/oauth"
	"github.com/ubermuda/boardie/internal/room"
	"github.com/ubermuda/boardie/internal/updates"
)

const Prefix = "/api/v1"

type Deps struct {
	Config      config.Config
	Version     string
	Network     access.Network
	Boards      *boards.Service
	Access      *access.Service
	Beta        *beta.Service
	OAuth       *oauth.Service
	Attachments *attachments.Service
	Updates     *updates.Service
	Gravatar    *gravatar.Service
	Hub         *live.Hub
	Signs       *live.Signs
	Journal     core.Journal
	Sessions    scs.CtxStore
	Ping        func(context.Context) error
	Stopping    context.Context // ends when the server is about to stop
	// BrowserSecret signs what tells browsers apart that signed in before.
	BrowserSecret []byte
}

type Server struct {
	Deps
	Heartbeat time.Duration // see heartbeat, tests can't wait that long
	sessions  *scs.SessionManager
	oidc      oidcClient
	proxies   proxies
	room      *room.Room
	requests  *httprate.RateLimiter
	persons   *httprate.RateLimiter // everything of one person, see limit
	turns     room.Lanes            // see turn
	arriving  room.Lanes
	streams   room.Lanes
	seats     seatCount // see beta.go
	exports   room.Lanes
	asking    *httprate.RateLimiter // agents that ask to connect
	huma      huma.API
}

func New(d Deps) *Server {
	s := &Server{Deps: d, Heartbeat: heartbeat, room: room.New()}
	m := scs.New()
	m.Store = d.Sessions
	m.HashTokenInStore = true
	m.Lifetime = sessionTime
	m.Cookie.Name = "boardie"
	if d.Config.Base != nil && d.Config.Base.Scheme == "https" {
		m.Cookie.Name = "__Host-boardie"
		m.Cookie.Secure = true
	}
	m.ErrorFunc = func(w http.ResponseWriter, r *http.Request, err error) {
		if !errors.Is(err, context.Canceled) {
			slog.Error("reading the session failed", "error", err)
		}
		writeError(w, http.StatusInternalServerError, oops)
	}
	s.sessions = m
	tooMany := httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many requests. Wait a moment and try again.")
	})
	s.requests = httprate.NewRateLimiter(d.Config.RequestsLimit, time.Minute, tooMany)
	s.persons = httprate.NewRateLimiter(4*d.Config.RequestsLimit, time.Minute, tooMany, httprate.WithResponseHeaders(httprate.ResponseHeaders{RetryAfter: "Retry-After"}))
	s.asking = httprate.NewRateLimiter(30, time.Minute, tooMany)
	s.turns = room.Lanes{Most: 32, Wait: 15 * time.Second, Full: core.Busy("You’re asking for too much at the same time. Wait a moment and try again.")}
	s.arriving = room.Lanes{Most: 32 << 20, Wait: s.turns.Wait, Full: s.turns.Full}
	s.streams = room.Lanes{Most: 200, Full: core.TooMany("You’re following the changes in too many places already. Close some of them.")}
	s.exports = room.Lanes{Most: 1, Full: core.TooMany("Your data is being downloaded already. Wait until that is done, then try again.")}
	s.watchSeats()
	return s
}

// Mount adds the API to a router.
func (s *Server) Mount(r chi.Router) {
	r.Get("/healthz", s.health)
	r.Group(func(r chi.Router) {
		r.Use(unkept, forOtherSites, s.Identify, s.limit, s.turn, s.room.Share, receipts, compressed)
		r.Options(waitingList, func(http.ResponseWriter, *http.Request) {}) // answered by forOtherSites
		s.register(r)
	})
	r.Get("/agents.md", s.agentsGuide())
	r.Get("/api", s.docs)
	r.Get("/api/", s.docs)
	r.Handle("/api/*", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "There is nothing at this address.")
	}))
}

// OpenAPI describes the API. It needs no running server.
func OpenAPI(version string) ([]byte, error) {
	s := &Server{Deps: Deps{Version: version}}
	s.register(chi.NewMux())
	return s.huma.OpenAPI().MarshalJSON()
}

func (s *Server) register(r chi.Router) {
	huma.DefaultArrayNullable = false
	c := huma.DefaultConfig("Boardie API", s.Version)
	c.CreateHooks = nil // no $schema links in answers
	c.DocsPath, c.SchemasPath = "", ""
	c.OpenAPIPath = "/api/openapi"
	c.Info.Description = apiIntro
	c.Tags = apiTags
	if s.Config.Teams {
		c.Tags = slices.DeleteFunc(slices.Clone(apiTags), func(t *huma.Tag) bool { return t.Name == inUpdates })
	}
	c.Components.SecuritySchemes = map[string]*huma.SecurityScheme{
		"key": {Type: "http", Scheme: "bearer", Description: "A key from Settings, under Agents and scripts."},
	}
	c.Security = []map[string][]string{{"key": {}}}
	s.huma = humachi.New(r, c)
	v1 := huma.NewGroup(s.huma, Prefix)
	v1.UseMiddleware(s.guard)
	s.boardRoutes(v1)
	s.attachmentRoutes(v1)
	s.eventRoutes(v1)
	s.accessRoutes(v1)
	s.peopleRoutes(v1)
	s.leavingRoutes(v1)
	s.agentRoutes(v1)
	s.approvalRoutes(v1)
	if !s.Config.Teams {
		s.installRoutes(v1)
	}
	s.betaRoutes(v1)
}

// operation describes one API call.
func operation(method, path, id, tag, summary, description string) huma.Operation {
	return huma.Operation{Method: method, Path: path, OperationID: id, Tags: []string{tag}, Summary: summary, Description: description}
}

type (
	none       struct{}
	out[T any] struct{ Body T }
	ByID       struct {
		ID core.ID `path:"id" format:"uuid"`
	}
	ByBoard struct {
		ID core.ID `path:"id" doc:"ID or code of the board" example:"HOME"`
	}
	ByCard struct {
		ID core.ID `path:"id" doc:"ID or code of the card" example:"HOME-42"`
	}
)

// add registers a call and turns the errors of the modules into answers.
func add[I, O any](api huma.API, op huma.Operation, fn func(context.Context, *I) (O, error)) {
	huma.Register(api, op, func(ctx context.Context, in *I) (*out[O], error) {
		v, err := fn(ctx, in)
		if err != nil {
			return nil, answer(err)
		}
		return &out[O]{v}, nil
	})
}

// do is add for calls that answer with nothing.
func do[I any](api huma.API, op huma.Operation, fn func(context.Context, *I) error) {
	op.DefaultStatus = http.StatusNoContent
	huma.Register(api, op, func(ctx context.Context, in *I) (*none, error) { return nil, answer(fn(ctx, in)) })
}

const oops = "Something went wrong on the server. Try again."

var statuses = map[core.ErrorKind]int{
	core.KindInvalid: http.StatusUnprocessableEntity, core.KindUnauthorized: http.StatusUnauthorized, core.KindForbidden: http.StatusForbidden,
	core.KindNotFound: http.StatusNotFound, core.KindConflict: http.StatusConflict, core.KindTooLarge: http.StatusRequestEntityTooLarge,
	core.KindUnavailable: http.StatusFailedDependency, core.KindBusy: http.StatusServiceUnavailable, core.KindTooMany: http.StatusTooManyRequests,
}

func answer(err error) error {
	if err == nil {
		return nil
	}
	// Only our own message, without what the database driver put around it.
	var known *core.Error
	if errors.As(err, &known) {
		return huma.NewError(statuses[known.Kind], known.Message)
	}
	if !errors.Is(err, context.Canceled) {
		slog.Error("a request failed", "error", err)
	}
	return huma.NewError(http.StatusInternalServerError, oops)
}

// The library answers 500 when it can't read what was sent. That is up to whoever sends it.
func init() {
	make := huma.NewError
	huma.NewError = func(status int, message string, errs ...error) huma.StatusError {
		if status == http.StatusInternalServerError && message == "cannot read request body" {
			status, message = http.StatusBadRequest, "The request ended early, or isn’t written the way HTTP asks for."
		}
		return make(status, message, errs...)
	}
}

func writeError(w http.ResponseWriter, status int, detail string) {
	w.Header().Set("Content-Type", "application/problem+json")
	w.WriteHeader(status)
	huma.DefaultJSONFormat.Marshal(w, &huma.ErrorModel{Status: status, Title: http.StatusText(status), Detail: detail})
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	if err := s.Ping(ctx); err != nil {
		writeError(w, http.StatusServiceUnavailable, "The database doesn’t answer.")
		return
	}
	w.Write([]byte("ok"))
}

// Page is what the pages of the web app go through. They come with data, so what goes for
// the API goes for them too.
func (s *Server) Page(next http.Handler) http.Handler {
	return s.Identify(s.limit(s.turn(s.room.Share(next))))
}

// limit counts requests for each agent, or as in clientKey. The router calls this once for
// every route, so the counter they share is made in New. What a person and all their agents
// and browsers ask for has a limit too, because one person can have any number of those.
func (s *Server) limit(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		key := s.clientKey(r)
		v := visitor(r.Context())
		if v.Actor.Automated() {
			key = string(v.Actor.AgentID)
		}
		if s.requests.RespondOnLimit(w, r, key) || v.Actor.PersonID != "" && s.persons.RespondOnLimit(w, r, string(v.Actor.PersonID)) {
			return
		}
		next.ServeHTTP(w, r)
	})
}

// answerTime is how long an answer may take, with the time that somebody reads it.
const answerTime = 2 * time.Minute

// turn lets each person have some requests under way at a time, because an answer is in memory
// until it is read. What somebody sends is in memory too, and counts by its size, so that a slow
// connection doesn't keep their other browsers waiting. Files aren't, and take as long as they
// need. Live updates have a limit of their own.
func (s *Server) turn(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		a, at := visitor(r.Context()).Actor, r.URL.Path
		if a.PersonID == "" || at == Prefix+"/events" || at == exportPath || strings.HasPrefix(at, Prefix+"/attachments/") || strings.HasSuffix(at, "/attachments") {
			next.ServeHTTP(w, r)
			return
		}
		lanes, n := &s.turns, int64(1)
		if r.ContentLength != 0 {
			lanes, n = &s.arriving, 1<<20 // the most that is read, when it doesn't say how much it is
			if r.ContentLength > 0 {
				n = min(max(r.ContentLength, 16<<10), n)
			}
		}
		leave, err := lanes.Enter(r.Context(), room.Whose(a), n)
		if err != nil {
			s.refuse(w, err)
			return
		}
		defer leave()
		http.NewResponseController(w).SetWriteDeadline(time.Now().Add(answerTime))
		next.ServeHTTP(w, r)
	})
}

func (s *Server) refuse(w http.ResponseWriter, err error) {
	if status := statuses[core.KindOf(err)]; status != 0 {
		w.Header().Set("Retry-After", "5")
		writeError(w, status, err.Error())
	}
}

// clientKey tells visitors apart: by browser when it signed in before, and by address
// otherwise.
func (s *Server) clientKey(r *http.Request) string {
	if id, ok := s.knownBrowser(r); ok {
		return "browser " + id
	}
	return s.addressKey(r)
}

// attemptKey is like clientKey, but by person. familiar is who that is, and empty when it goes
// by address. See browsers.go.
func (s *Server) attemptKey(r *http.Request) (key string, familiar core.ID) {
	if p := visitor(r.Context()).Person; p.CanSignIn() {
		return "person " + string(p.ID), p.ID
	}
	if id, ok := s.knownBrowser(r); ok && signedInBefore(id) != "" {
		return "person " + signedInBefore(id), core.ID(signedInBefore(id))
	}
	return s.addressKey(r), ""
}

func (s *Server) addressKey(r *http.Request) string {
	a, _ := s.Network.Client(r)
	return httprate.CanonicalizeIP(a.String())
}

const (
	seqHeader = "Boardie-Seq"
	// A program that names itself recognizes its own changes in the live stream.
	clientHeader = "Boardie-Client"
)

// receipts tells the caller which event its change became, so the web app
// knows when the live stream has caught up with it.
func receipts(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			next.ServeHTTP(w, r)
			return
		}
		ctx, receipt := core.WithReceipt(r.Context())
		if name := r.Header.Get(clientHeader); len(name) <= 64 {
			ctx = core.WithClient(ctx, name)
		}
		next.ServeHTTP(&receiptWriter{ResponseWriter: w, receipt: receipt}, r.WithContext(ctx))
	})
}

var gzip, _ = gzhttp.NewWrapper(gzhttp.MinSize(1024), gzhttp.CompressionLevel(4), gzhttp.ContentTypes([]string{"application/json", "text/html", "application/problem+json"}))

// unkept tells browsers, and what is in between, not to keep answers with somebody's data.
// Files say otherwise themselves.
func unkept(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func compressed(next http.Handler) http.Handler {
	zipped := gzip(next)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == Prefix+"/events" || r.URL.Path == seatsLive {
			next.ServeHTTP(w, r)
			return
		}
		zipped.ServeHTTP(w, r)
	})
}

// Secure adds the headers every answer needs.
func (s *Server) Secure(next http.Handler) http.Handler {
	// A browser remembers this for the host name on every port. With a port in the address,
	// something else on that name may well use plain http.
	base := s.Config.Base
	strict := base.Scheme == "https" && base.Port() == ""
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		if strict && strings.EqualFold(r.Host, base.Host) {
			h.Set("Strict-Transport-Security", "max-age=2592000") // 30 days from the last visit
		}
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "same-origin")
		h.Set("X-Frame-Options", "DENY")
		// Agents on the web may ask for approval in a popup, and must still
		// see it close.
		if r.URL.Path != "/approve" && r.URL.Path != "/oauth/authorize" {
			h.Set("Cross-Origin-Opener-Policy", "same-origin")
		}
		next.ServeHTTP(w, r)
	})
}

var bodyTime = 30 * time.Second

// InTime ends requests whose body takes too long to arrive. Uploads get all the time they
// need, as long as they keep moving.
func InTime(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.ContentLength != 0 {
			c := http.NewResponseController(w)
			c.SetReadDeadline(time.Now().Add(bodyTime))
			r.Body = &timed{ReadCloser: r.Body, c: c}
		}
		next.ServeHTTP(w, r)
	})
}

type timed struct {
	io.ReadCloser
	c *http.ResponseController
}

// Read removes the limit once everything is there, because it would also end a long answer.
func (t *timed) Read(b []byte) (int, error) {
	n, err := t.ReadCloser.Read(b)
	if err == io.EOF {
		t.c.SetReadDeadline(time.Time{})
	}
	return n, err
}

// Recover answers a crash in one request without stopping the server.
var Recover = middleware.Recoverer
