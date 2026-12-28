package api

import (
	"context"
	"fmt"
	"net/http"
	"reflect"
	"sync"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"
	"github.com/go-chi/httprate"

	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

// This file is only for a hosted beta, see internal/beta.

const (
	inSeats   = "Seats"
	seatsLive = Prefix + "/seats/live"
)

// Seats is what anybody may know about how full a server is.
type Seats struct {
	Seats int `json:"seats" doc:"How many people can be on this Boardie"`
	Left  int `json:"left" doc:"How many more can be invited now. An invite has a seat until it runs out"`
}

// seatCount counts once for all who watch, however many they are. A change only says that
// the count is old, so nothing is counted while nobody watches.
type seatCount struct {
	counting sync.Mutex
	last     beta.Seats
	at       time.Time
	of       <-chan struct{} // what changed was when last was counted
	heard    context.Context // the same for Hub.Access, which ends when changes may have been missed

	mu      sync.Mutex
	changed chan struct{} // closed at the next change

	watching room.Lanes // from one address
	crowd    room.Lanes // in all
}

func (s *Server) watchSeats() {
	s.seats.watching = room.Lanes{Most: 20, Full: s.streams.Full}
	s.seats.crowd = room.Lanes{Most: 1000, Full: core.Busy("Too many people are watching the spots. Ask for them once instead.")}
	s.seats.changed = make(chan struct{})
	s.Hub.On(func(_ context.Context, _ core.ID, e core.Event) {
		if beta.MovesSeats(e) {
			s.seats.stir()
		}
	})
	s.Hub.OnGap(s.seats.stir)
}

func (c *seatCount) stir() {
	c.mu.Lock()
	defer c.mu.Unlock()
	close(c.changed)
	c.changed = make(chan struct{})
}

// look returns the seats, and what ends when they may be different. It counts again when heard is
// another one, because changes may have been missed, and when the last time is long ago: "boardie
// seats" is another program, and with SQLite its changes aren't heard.
func (c *seatCount) look(ctx, heard context.Context, old time.Duration, count func(context.Context) (beta.Seats, error)) (beta.Seats, <-chan struct{}, error) {
	c.counting.Lock()
	defer c.counting.Unlock()
	c.mu.Lock()
	next := c.changed
	c.mu.Unlock()
	if c.of != next || c.heard != heard || time.Since(c.at) >= old {
		v, err := count(ctx)
		if err != nil {
			return v, next, err
		}
		c.last, c.at, c.of, c.heard = v, time.Now(), next, heard
	}
	return c.last, next, nil
}

// waitingList is where a page on another site can ask for a spot.
const waitingList = Prefix + "/waiting"

// forOtherSites lets a page on another site, such as the one people sign up on, read the seats,
// and send the address of somebody who wants one. They say nothing about anybody, and the
// browser sends no cookies along.
func forOtherSites(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if at := r.URL.Path; at == Prefix+"/seats" || at == seatsLive {
			w.Header().Set("Access-Control-Allow-Origin", "*")
		} else if at == waitingList {
			w.Header().Set("Access-Control-Allow-Origin", "*")
			w.Header().Set("Access-Control-Allow-Headers", "Content-Type")
			if r.Method == http.MethodOptions {
				w.Header().Set("Access-Control-Max-Age", "86400")
				w.WriteHeader(http.StatusNoContent)
				return
			}
			// It counts as a visit from nobody, whatever the browser sent.
			r.Header.Del("Cookie")
			r.Header.Del("Origin")
			r.Header.Del("Sec-Fetch-Site")
		}
		next.ServeHTTP(w, r)
	})
}

const seatsLiveDoc = `Follow the seats as [server-sent events](https://developer.mozilla.org/docs/Web/API/Server-sent_events).

- ` + "`seats`" + `: how many there are, and how many are left. It comes at once, and again after each change.
- ` + "`ping`" + `: nothing changed for 15 seconds.

It works without signing in, also from pages on other sites. When too many people watch, the answer is 503. The other address still works then.`

func (s *Server) betaRoutes(api huma.API) {
	open := func(op huma.Operation) huma.Operation {
		op.Metadata = public
		op.Security = []map[string][]string{}
		return op
	}
	add(api, open(operation("GET", "/seats", "get-seats", inSeats, "See how many seats are left", "How many people can still be invited. It works without signing in, also from pages on other sites. The answer is 404 when there is no limit.")),
		func(ctx context.Context, _ *none) (Seats, error) {
			v, err := s.Beta.Seats(ctx)
			return Seats{v.Total, v.Left()}, err
		})
	asks := httprate.NewRateLimiter(10, time.Hour, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Try again in an hour.")
	}))
	do(api, s.slow(open(operation("POST", "/waiting", "ask-for-seat", inSeats, "Ask for a seat", "Emails a link that puts the address on the waiting list. The answer is the same for every address. It works without signing in, also from pages on other sites. The answer is 404 when there is no limit on seats.")), asks),
		func(ctx context.Context, in *struct {
			Body struct {
				Email string `json:"email" maxLength:"254"`
			}
		}) error {
			return s.Beta.Ask(ctx, in.Body.Email)
		})
	type fromEmail struct {
		Body struct {
			Email string `json:"email" maxLength:"254"`
			Code  string `json:"code" maxLength:"100" doc:"From the link in the email"`
		}
	}
	do(api, open(operation("POST", "/waiting/confirm", "join-waiting-list", inSeats, "Put yourself on the waiting list", "With the code from the email. It takes no seat.")),
		func(ctx context.Context, in *fromEmail) error {
			return s.Beta.Confirm(ctx, in.Body.Email, in.Body.Code)
		})
	do(api, open(operation("POST", "/waiting/leave", "leave-waiting-list", inSeats, "Take yourself off the waiting list", "With the code from an email about the list. Your address is deleted.")),
		func(ctx context.Context, in *fromEmail) error { return s.Beta.Leave(ctx, in.Body.Email, in.Body.Code) })
	live := open(operation("GET", "/seats/live", "follow-seats", inSeats, "Follow the seats", seatsLiveDoc))
	live.Responses = map[string]*huma.Response{"200": {
		Description: "A stream that stays open",
		Content:     map[string]*huma.MediaType{"text/event-stream": {Schema: api.OpenAPI().Components.Schemas.Schema(reflect.TypeFor[Seats](), true, "Seats")}},
	}}
	// Whoever isn't signed in is told apart by address.
	type whose struct{}
	live.Middlewares = huma.Middlewares{func(ctx huma.Context, next func(huma.Context)) {
		r, _ := humachi.Unwrap(ctx)
		next(huma.WithValue(ctx, whose{}, s.clientKey(r)))
	}}
	huma.Register(api, live, func(ctx context.Context, _ *none) (*huma.StreamResponse, error) {
		if _, err := s.Beta.Seats(ctx); err != nil {
			return nil, answer(err)
		}
		leave, err := s.seats.watching.Enter(ctx, ctx.Value(whose{}).(string), 1)
		if err != nil {
			return nil, answer(err)
		}
		out, err := s.seats.crowd.Enter(ctx, "", 1)
		if err != nil {
			leave()
			return nil, answer(err)
		}
		return &huma.StreamResponse{Body: func(hc huma.Context) {
			defer leave()
			defer out()
			r, w := humachi.Unwrap(hc)
			s.streamSeats(r.Context(), w)
		}}, nil
	})
}

func (s *Server) streamSeats(ctx context.Context, w http.ResponseWriter) {
	ctx, stop := context.WithCancel(ctx)
	defer stop()
	defer context.AfterFunc(s.Stopping, stop)()
	out := http.NewResponseController(w)
	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("X-Accel-Buffering", "no") // nginx
	send := func(format string, args ...any) bool {
		out.SetWriteDeadline(time.Now().Add(heartbeat))
		_, err := fmt.Fprintf(w, format, args...)
		return err == nil && out.Flush() == nil
	}
	said := Seats{Seats: -1}
	beat := time.NewTicker(s.Heartbeat)
	defer beat.Stop()
	for quiet := false; ; {
		heard := s.Hub.Access()
		v, changed, err := s.seats.look(ctx, heard, s.Heartbeat, s.Beta.Seats)
		if err != nil {
			return // the reader asks again, and is told when there is no limit any more
		}
		if is := (Seats{v.Total, v.Left()}); is != said {
			if !send("event: seats\ndata: {\"seats\":%d,\"left\":%d}\n\n", is.Seats, is.Left) {
				return
			}
			said = is
		} else if quiet && !send("event: ping\ndata: {}\n\n") {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-changed:
			quiet = false
		case <-heard.Done():
			quiet = false
		case <-beat.C:
			quiet = true
		}
	}
}
