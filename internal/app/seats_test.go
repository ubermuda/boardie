package app_test

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/config"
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
	if err := in.app.Access.SetSeats(in.t.Context(), func(*int) (*int, error) { return &total, nil }); err != nil {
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
	_, link, err := in.app.Access.AddTeam(in.t.Context(), name)
	if err != nil {
		in.t.Fatal(err)
	}
	return link[strings.LastIndex(link, "/")+1:]
}

func TestSeats(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.InvitesEach = 1 })
	stranger := in.from(outside)
	stranger.fails(404, "GET", "/api/v1/seats", nil)
	stranger.fails(404, "GET", "/api/v1/seats/live", nil)
	in.seats(3)
	same(t, in.left(), seats{3, 3})
	ann := in.newTeam("Ann")
	same(t, in.left(), seats{3, 2})

	// An invite keeps no seat, but does count for whoever sent it.
	bo, code := ann.invite("Bo")
	same(t, in.left(), seats{3, 2})
	ann.fails(409, "POST", "/api/v1/invites", obj{"name": "Cy"})
	in.come(code, "Bo")
	same(t, in.left(), seats{3, 1})
	ann.fails(409, "POST", "/api/v1/invites", obj{"name": "Cy"})
	ann.ok("DELETE", "/api/v1/people/"+bo, nil, nil)
	same(t, in.left(), seats{3, 2})

	cy, late := ann.invite("Cy")
	in.newTeam("Dee")
	eve := in.newTeam("Eve")
	same(t, in.left(), seats{3, 0})
	var ask struct{ Full bool }
	in.from(home).ok("GET", "/api/v1/invites/"+late, nil, &ask)
	same(t, ask.Full, true)
	in.from(home).fails(409, "POST", "/api/v1/invites/"+late+"/join", obj{"name": "Cy", "email": "cy@example.com", "password": password})
	select {
	case m := <-in.mails:
		t.Fatal("an email was sent for nothing: ", m)
	default:
	}
	ann.fails(409, "POST", "/api/v1/people/"+cy+"/invite", nil)
	eve.fails(409, "POST", "/api/v1/invites", obj{"name": "Flo"})
	if _, _, err := in.app.Access.AddTeam(t.Context(), "Gus"); err == nil {
		t.Fatal("a team was added without a seat")
	}

	// Those who are in stay when there are fewer, and the link works again once there are more.
	in.seats(1)
	same(t, in.left(), seats{1, 0})
	same(t, eve.session().State, "open")
	in.seats(4)
	in.from(home).ok("GET", "/api/v1/invites/"+late, nil, &ask)
	in.come(late, "Cy")
	same(t, in.left(), seats{4, 0})
}

// Two people of different teams ask for the last seat at the same moment.
func TestLastSeatGoesToOne(t *testing.T) {
	in := shared(t)
	const n = 8
	in.seats(3)
	bodies, codes := make([]obj, n), make([]string, n)
	for i := range n {
		name := string(rune('A'+i)) + "da"
		codes[i] = in.link(name)
		bodies[i] = obj{"name": name, "email": name + "@example.com", "password": password}
		in.from(outside).ok("POST", "/api/v1/invites/"+codes[i]+"/join", bodies[i], nil)
		bodies[i]["emailCode"] = in.code(name + "@example.com")
	}
	var wg sync.WaitGroup
	got := make([]int, n)
	for i := range n {
		c := in.from("203.0.113." + string(rune('1'+i)))
		req := c.request("POST", "/api/v1/invites/"+codes[i]+"/join", bodies[i])
		wg.Go(func() {
			res, err := c.http.Do(req)
			if err != nil {
				t.Error(err)
				return
			}
			res.Body.Close()
			got[i] = res.StatusCode
		})
	}
	wg.Wait()
	in409, ok := 0, 0
	for _, status := range got {
		switch status {
		case 200, 201:
			ok++
		case 409:
			in409++
		}
	}
	if ok != 3 || in409 != n-3 {
		t.Fatalf("not exactly 3 came in: %v", got)
	}
	same(t, in.left(), seats{3, 0})
}

// Somebody who comes in waits for whoever is changing the seats, and then counts again.
func TestComingInWaitsForTheSeats(t *testing.T) {
	in := shared(t)
	in.seats(1)
	c, code, body := in.from(outside), in.link("Ann"), obj{"name": "Ann", "email": "ann@example.com", "password": password}
	c.ok("POST", "/api/v1/invites/"+code+"/join", body, nil)
	body["emailCode"] = in.code("ann@example.com")
	req := c.request("POST", "/api/v1/invites/"+code+"/join", body)
	answered := make(chan int, 1)
	// Such as "boardie seats", or a second server.
	other, err := app.New(t.Context(), in.app.Config, "test")
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	err = other.Access.SetSeats(t.Context(), func(*int) (*int, error) {
		go func() {
			res, err := c.http.Do(req)
			if err != nil {
				t.Error(err)
				answered <- 0
				return
			}
			res.Body.Close()
			answered <- res.StatusCode
		}()
		select {
		case status := <-answered:
			t.Errorf("didn't wait: %d", status)
			answered <- status
		case <-time.After(time.Second):
		}
		return new(int), nil
	})
	if err != nil {
		t.Fatal(err)
	}
	same(t, <-answered, http.StatusConflict)
	same(t, in.left(), seats{0, 0})
}

func TestSeatsAreLive(t *testing.T) {
	in := shared(t)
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
	in.newTeam("Ann")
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

func TestEverybodyInvitesOne(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.InvitesEach, c.BoardPeople = 1, 3 })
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

	// A board has room for 3. Who is on it can still change what they do there, or leave.
	b := "/api/v1/boards/" + ann.board("Plans").Board.ID + "/people/"
	ann.ok("PUT", b+boID, obj{"role": "read"}, nil)
	ann.ok("PUT", b+cyID, obj{"role": "read"}, nil)
	ann.fails(409, "PUT", b+dee, obj{"role": "read"})
	ann.ok("PUT", b+boID, obj{"role": "write"}, nil)
	cy.ok("DELETE", b+cyID, nil, nil)
	ann.ok("PUT", b+dee, obj{"role": "read"}, nil)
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
	if err := in.app.Access.SetSeats(t.Context(), func(*int) (*int, error) { return nil, nil }); err == nil {
		t.Fatal("seats without teams")
	}
}
