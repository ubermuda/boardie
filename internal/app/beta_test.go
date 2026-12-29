package app_test

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

type seats struct{ Seats, Left int }

func same[T comparable](t *testing.T, got, want T) {
	t.Helper()
	if got != want {
		t.Fatalf("%+v instead of %+v", got, want)
	}
}

func (in *install) seats(total int) {
	in.t.Helper()
	if in.other != nil {
		if _, err := in.command(in.app.Config, "seats", strconv.Itoa(total)); err != nil {
			in.t.Fatal(err)
		}
		return
	}
	if err := in.app.Beta.SetSeats(in.t.Context(), func(*int) (*int, error) { return &total, nil }); err != nil {
		in.t.Fatal(err)
	}
}

func (in *install) left() seats {
	in.t.Helper()
	var v seats
	in.from(outside).ok("GET", "/api/v1/seats", nil, &v)
	return v
}

// link makes the invite of a new team, and returns its code.
func (in *install) link(name string) string {
	in.t.Helper()
	link, err := in.addTeam(name)
	if err != nil {
		in.t.Fatal(err)
	}
	return link[strings.LastIndex(link, "/")+1:]
}

func TestSeats(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.BetaInvitesEach = 1 })
	stranger := in.from(outside)
	stranger.fails(404, "GET", "/api/v1/seats", nil)
	stranger.fails(404, "GET", "/api/v1/seats/live", nil)
	in.seats(3)
	same(t, in.left(), seats{3, 3})
	ann := in.newTeam("Ann")
	same(t, in.left(), seats{3, 2})

	// An invite takes a seat, which coming in keeps.
	bo, code := ann.invite("Bo")
	same(t, in.left(), seats{3, 1})
	ann.fails(409, "POST", "/api/v1/invites", obj{"name": "Cy"})
	in.come(code, "Bo")
	same(t, in.left(), seats{3, 1})
	ann.fails(409, "POST", "/api/v1/invites", obj{"name": "Cy"})
	ann.ok("DELETE", "/api/v1/people/"+bo, nil, nil)
	same(t, in.left(), seats{3, 2})

	cy, _ := ann.invite("Cy")
	eve := in.newTeam("Eve")
	same(t, in.left(), seats{3, 0})
	eve.fails(409, "POST", "/api/v1/invites", obj{"name": "Flo"})
	if _, err := in.addTeam("Gus"); err == nil {
		t.Fatal("a team was added without a seat")
	}

	// A new link for the same person takes no other seat. It works without one left, also when
	// there are fewer than people, and nobody has to leave.
	code = ann.again(cy)
	in.seats(1)
	same(t, in.left(), seats{1, 0})
	same(t, eve.session().State, "open")
	in.come(code, "Cy")
	same(t, in.left(), seats{1, 0})

	// Taking an invite back frees its seat, and so does its end.
	in.seats(4)
	flo, _ := eve.invite("Flo")
	same(t, in.left(), seats{4, 0})
	eve.ok("DELETE", "/api/v1/people/"+flo, nil, nil)
	same(t, in.left(), seats{4, 1})
	flo, _ = eve.invite("Flo")
	ended := time.Now().Add(-2 * time.Minute)
	if err := in.app.DB.SetInvite(t.Context(), core.ID(flo), []byte("flo"), &ended, ""); err != nil {
		t.Fatal(err)
	}
	same(t, in.left(), seats{4, 1})
	in.link("Gus")
	eve.fails(409, "POST", "/api/v1/people/"+flo+"/invite", nil)
	in.seats(5)
	eve.again(flo)
	same(t, in.left(), seats{5, 0})
}

func (c *client) again(person string) (code string) {
	var v struct{ URL string }
	c.ok("POST", "/api/v1/people/"+person+"/invite", nil, &v)
	return v.URL[strings.LastIndex(v.URL, "/")+1:]
}

// second is another server on the same database.
func (in *install) second() *app.App {
	in.t.Helper()
	a, err := app.New(in.t.Context(), in.app.Config, "test")
	if err != nil {
		in.t.Fatal(err)
	}
	in.t.Cleanup(a.Close)
	return a
}

// full says whether somebody wasn't invited because there is no seat left. Another program only
// prints that.
func full(err error) bool {
	return core.KindOf(err) == core.KindConflict || err != nil && strings.Contains(err.Error(), "no spots left")
}

// People of different teams are invited at the same moment, on two servers.
func TestLastSeatGoesToOne(t *testing.T) {
	in := shared(t)
	in.seats(3)
	second := in.second()
	var wg sync.WaitGroup
	var got atomic.Int32
	for i := range 16 {
		wg.Go(func() {
			name := string(rune('A'+i)) + "da"
			var err error
			if i%2 == 0 {
				_, err = in.addTeam(name)
			} else {
				_, _, err = second.Access.AddTeam(t.Context(), name)
			}
			if err == nil {
				got.Add(1)
			} else if !full(err) {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	same(t, got.Load(), 3)
	same(t, in.left(), seats{3, 0})
}

// Inviting waits for whoever is changing the seats, and then counts again.
func TestInvitingWaitsForTheSeats(t *testing.T) {
	in := shared(t)
	in.seats(1)
	done := make(chan error, 1)
	// Such as "boardie seats", or a second server.
	err := in.second().Beta.SetSeats(t.Context(), func(*int) (*int, error) {
		go func() {
			_, err := in.addTeam("Ann")
			done <- err
		}()
		select {
		case err := <-done:
			t.Errorf("didn't wait: %v", err)
			done <- err
		case <-time.After(time.Second):
		}
		return new(int), nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := <-done; !full(err) {
		t.Fatal("invited without a seat: ", err)
	}
	same(t, in.left(), seats{0, 0})
}

func TestSeatsAreLive(t *testing.T) {
	in := shared(t)
	if in.other != nil {
		in.heartbeat(time.Second) // with SQLite, it doesn't hear of what another program changes
	}
	in.seats(2)
	ctx, stop := context.WithTimeout(t.Context(), 10*time.Second)
	defer stop()
	c := in.from(outside)
	res, err := c.http.Do(c.request("GET", "/api/v1/seats/live", nil).WithContext(ctx))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	same(t, res.StatusCode, http.StatusOK)
	same(t, res.Header.Get("Access-Control-Allow-Origin"), "*")
	lines := bufio.NewScanner(res.Body)
	expect := func(want seats) {
		t.Helper()
		for lines.Scan() {
			if data, ok := strings.CutPrefix(lines.Text(), "data: "); ok && data != "{}" {
				var v seats
				if err := json.Unmarshal([]byte(data), &v); err != nil {
					t.Fatal(err)
				}
				same(t, v, want)
				return
			}
		}
		t.Fatal("the stream ended", lines.Err())
	}
	expect(seats{2, 2})
	in.link("Ann")
	expect(seats{2, 1})
	in.seats(50)
	expect(seats{50, 49})

	// One address can't take all the places to watch from.
	for range 19 {
		more, err := c.http.Do(c.request("GET", "/api/v1/seats/live", nil).WithContext(ctx))
		if err != nil {
			t.Fatal(err)
		}
		defer more.Body.Close()
		same(t, more.StatusCode, http.StatusOK)
	}
	c.fails(429, "GET", "/api/v1/seats/live", nil)
	in.from(home).ok("GET", "/api/v1/seats", nil, nil)
}

// A server that lost the database for a moment didn't hear what changed then.
func TestSeatsAfterMissedEvents(t *testing.T) {
	in := shared(t)
	in.seats(2)
	quiet, err := app.New(t.Context(), in.app.Config, "test")
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(quiet.Handler)
	t.Cleanup(func() { quiet.Stop(); srv.Close(); quiet.Close() })
	ctx, stop := context.WithTimeout(t.Context(), 10*time.Second)
	defer stop()
	req, _ := http.NewRequestWithContext(ctx, "GET", srv.URL+"/api/v1/seats/live", nil)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	lines := bufio.NewScanner(res.Body)
	for _, want := range []string{`data: {"seats":2,"left":2}`, `data: {"seats":2,"left":1}`} {
		for lines.Scan() && lines.Text() != want {
		}
		if lines.Err() != nil {
			t.Fatal(want, lines.Err())
		}
		if strings.HasSuffix(want, `2}`) {
			in.link("Ann")
			go quiet.Run(ctx) // it only listens from here on
		}
	}
}

func TestEverybodyInvitesOne(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.BetaInvitesEach = 1 })
	ann := in.newTeam("Ann")
	boID, code := ann.invite("Bo")
	bo := in.come(code, "Bo")
	ann.fails(409, "POST", "/api/v1/invites", obj{"name": "Eve"})

	// Bo was invited, and can invite too. They all are on one team.
	cyID, _ := bo.invite("Cy")
	bo.fails(409, "POST", "/api/v1/invites", obj{"name": "Eve"})
	var again struct{ URL string }
	bo.ok("POST", "/api/v1/people/"+cyID+"/invite", nil, &again)
	var all []struct {
		ID, Email    string
		InvitedByYou bool
		InviteUntil  *time.Time
	}
	bo.ok("GET", "/api/v1/people", nil, &all)
	same(t, len(all), 3)
	for _, p := range all {
		same(t, p.InvitedByYou, p.ID == cyID)
		same(t, p.InviteUntil != nil, p.ID == cyID)
		same(t, p.Email, "")
	}

	// Until Cy comes in, Bo can take the invite back, and use it again.
	bo.ok("DELETE", "/api/v1/people/"+cyID, nil, nil)
	cyID, code = bo.invite("Cy")
	cy := in.come(code, "Cy")
	bo.fails(403, "DELETE", "/api/v1/people/"+cyID, nil)
	bo.fails(403, "POST", "/api/v1/people/"+cyID+"/invite", nil)
	cy.fails(403, "DELETE", "/api/v1/people/"+boID, nil)
	dee, _ := cy.invite("Dee")
	bo.fails(403, "DELETE", "/api/v1/people/"+dee, nil)
	bo.fails(403, "POST", "/api/v1/people/"+dee+"/invite", nil)
	bot, _ := in.agent(cy, "bot")
	bot.fails(403, "DELETE", "/api/v1/people/"+dee, nil)
	ann.ok("POST", "/api/v1/people/"+dee+"/invite", nil, nil)
}

func TestNoInvitesForEachUnlessSet(t *testing.T) {
	in := shared(t)
	ann := in.newTeam("Ann")
	ann.invite("Bo")
	var all []map[string]any
	ann.ok("GET", "/api/v1/people", nil, &all)
	same(t, len(all), 2)
	for _, p := range all {
		if _, ok := p["invitedByYou"]; ok {
			t.Fatalf("says who invited %v", p["name"])
		}
	}
}

func TestSeatsNeedTeams(t *testing.T) {
	in := start(t)
	in.from(outside).fails(404, "GET", "/api/v1/seats", nil)
	if err := in.app.Beta.SetSeats(t.Context(), func(*int) (*int, error) { return nil, nil }); err == nil {
		t.Fatal("seats without teams")
	}
}
