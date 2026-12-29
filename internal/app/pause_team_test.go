package app_test

import (
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

const teamPaused = "team is paused"

// pause and resume are for the team of whoever has an email address.
func (in *install) pause(email, message string) error {
	if in.other != nil {
		_, err := in.command(in.app.Config, "pause-team", email, message)
		return err
	}
	owner, err := in.app.Access.TeamOf(in.t.Context(), email)
	if err != nil {
		return err
	}
	return in.app.Access.PauseTeam(in.t.Context(), owner, message)
}

func (in *install) resume(email string) error {
	if in.other != nil {
		_, err := in.command(in.app.Config, "resume-team", email)
		return err
	}
	owner, err := in.app.Access.TeamOf(in.t.Context(), email)
	if err != nil {
		return err
	}
	return in.app.Access.ResumeTeam(in.t.Context(), owner)
}

// Whoever is on a paused team gets nowhere, in every call there is, also with those that are
// added later. The other teams go on.
func TestPausedTeams(t *testing.T) {
	in := shared(t)
	if in.other != nil {
		in.heartbeat(time.Second) // with SQLite, it doesn't hear of what another program changes
	}
	us, them := in.team(secret), in.team("yak")
	before := us.all()
	streams := map[string]<-chan sent{"owner": us.owner.follow(""), "other": us.other.follow(""), "agent": us.bot.follow("")}
	theirs := them.owner.follow("")

	if err := in.pause(secret+".ann@example.com", strings.Repeat("x", 501)); core.KindOf(err) != core.KindInvalid {
		t.Fatal(err)
	}
	if err := in.pause(secret+".ann@example.com", " Write to us. \n"); err != nil {
		t.Fatal(err)
	}
	for _, ch := range streams {
		ends(t, ch)
	}
	for _, c := range []*client{us.owner, us.other} {
		var s struct {
			State  string
			Person *who
			Paused struct{ Message string }
		}
		c.ok("GET", "/api/v1/session", nil, &s)
		if s.State != "paused" || s.Person != nil || s.Paused.Message != "Write to us." {
			t.Fatalf("%+v", s)
		}
		for _, page := range []string{"/", "/b/" + strings.ToUpper(secret), "/settings"} {
			if _, _, answer := c.send("GET", page, nil); strings.Contains(strings.ToLower(string(answer)), secret) {
				t.Errorf("%s: %s", page, answer)
			}
		}
	}
	if text := us.bot.fails(403, "GET", "/mcp", nil); !strings.Contains(text, isPaused) {
		t.Fatal(text)
	}
	special := strings.NewReplacer("/invites/{code}", "/invites/x", "/approvals/{id}", "/approvals/"+nothing, "/asks/{id}", "/asks/"+nothing)
	stranger, tried := in.from(outside), 0
	in.operations(t, nothing, func(method, path string, body any) {
		if method == "DELETE" && path == "/api/v1/session" {
			return
		}
		path = us.fill(t, special.Replace(path), true)
		if strings.HasSuffix(path, "/seats/live") {
			return // it never ends, and is for everybody
		}
		if path == "/api/v1/me/export" { // only for people, who can always get their data
			us.bot.fails(403, method, path, nil)
			if all := us.other.download(); !strings.Contains(all["account.json"], secret+".Bo@example.com") || len(all) < 3 {
				t.Errorf("%v", all)
			}
			return
		}
		if text := us.bot.fails(403, method, path, body); !strings.Contains(text, isPaused) {
			t.Errorf("%s %s: %s", method, path, text)
		}
		if status, _, answer := stranger.send(method, path, body); status != 401 || !strings.Contains(string(answer), "use a valid key") {
			return // it works for everybody
		}
		tried++
		for _, c := range []*client{us.owner, us.other} {
			if status, _, answer := c.send(method, path, body); status != 403 || !strings.Contains(string(answer), teamPaused) {
				t.Errorf("%s %s: %d %s", method, path, status, answer)
			}
		}
	})
	if tried < 60 {
		t.Fatalf("only %d calls were tried", tried)
	}

	// Signing in works, and shows the same.
	again := in.from(outside)
	again.ok("DELETE", "/api/v1/session", nil, nil)
	again.ok("POST", "/api/v1/session", obj{"email": secret + ".Ann@example.com", "password": password}, nil)
	again.want("paused")

	// The other team didn't notice.
	them.owner.ok("PATCH", "/api/v1/cards/"+them.ids["card"], obj{"title": "going on"}, nil)
	if e := next(t, theirs); !strings.Contains(e.data, "going on") {
		t.Fatal(e)
	}

	for range 2 {
		if err := in.resume(secret + ".bo@example.com"); err != nil {
			t.Fatal(err)
		}
	}
	us.owner.want("open")
	us.bot.ok("GET", "/api/v1/boards", nil, nil)
	if now := us.all(); steady(now) != steady(before) {
		t.Errorf("something changed:\n%s\n\nwas\n%s", now, before)
	}
}

func TestOnlyTeamsCanBePaused(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	if err := in.pause(email, ""); core.KindOf(err) != core.KindInvalid || !strings.Contains(err.Error(), "one team") {
		t.Fatal(err)
	}
	owner.want("open")
	if err := in.pause("nobody@example.com", ""); err == nil || !strings.Contains(err.Error(), "Nobody here") {
		t.Fatal(err)
	}
}
