package app_test

import (
	"fmt"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
)

type invitation struct {
	Person person
	URL    string
}

var inviteLink = regexp.MustCompile(`/join/([\w-]{19})(\?no)?\s`)

// invited waits for the email of an invite, and returns its code and the whole email.
func (in *install) invited(to string) (code, mail string) {
	in.t.Helper()
	m := nextMail(in.t, in.mails)
	link := inviteLink.FindStringSubmatch(m)
	if link == nil || !strings.Contains(m, "To: <"+to+">") {
		in.t.Fatalf("no invite for %s in %s", to, m)
	}
	return link[1], m
}

func (in *install) noMail() {
	in.t.Helper()
	select {
	case m := <-in.mails:
		in.t.Fatal(m)
	default:
	}
}

func TestInvitesByEmail(t *testing.T) {
	in := shared(t)
	ann, bob := in.newTeam("Ann"), in.newTeam("Bob")
	var v invitation
	send := func(c *client, name, email string) (string, string) {
		t.Helper()
		v = invitation{}
		c.ok("POST", "/api/v1/invites", obj{"name": name, "email": email}, &v)
		// Whoever has the link can come in with the address, so nobody else gets it.
		if v.URL != "" || v.Person.InviteUntil == nil {
			t.Fatalf("%+v", v)
		}
		return in.invited(email)
	}
	code, m := send(ann, "Noor", "noor@example.com")
	// The name is what somebody typed, and the address is confirmed.
	if !strings.Contains(m, "Ann@example.com wants to share") || !strings.Contains(m, "/join/"+code+"?no") {
		t.Fatal(m)
	}
	same(t, ann.people()["Noor"].Email, "noor@example.com")
	noor := in.from(outside)
	var is struct{ Email, By string }
	noor.ok("GET", "/api/v1/invites/"+code, nil, &is)
	same(t, is.Email, "noor@example.com")
	// Another address has to be confirmed as always.
	noor.confirm("POST", "/invites/"+code+"/join", obj{"name": "Noor", "email": "other@example.com", "password": password})

	// The one it was sent to needs no code, also in capitals.
	code, _ = send(ann, "Mila", "mila@example.com")
	mila := in.from(outside)
	mila.ok("POST", "/api/v1/invites/"+code+"/join", obj{"name": "Mila", "email": "Mila@Example.com", "password": password}, nil)
	mila.want("open")
	in.noMail()

	// Once somebody else has seen a link, it proves nothing any more.
	code, _ = send(ann, "Flo", "flo@example.com")
	flo := v.Person.ID
	shown := ann.again(flo)
	in.from(outside).fails(404, "GET", "/api/v1/invites/"+code, nil)
	same(t, ann.people()["Flo"].Email, "")
	in.from("203.0.113.8").confirm("POST", "/invites/"+shown+"/join", obj{"name": "Flo", "email": "flo@example.com", "password": password})

	// Sending it again ends the one before.
	first, _ := send(ann, "Gus", "gus@example.com")
	v = invitation{}
	ann.ok("POST", "/api/v1/people/"+ann.people()["Gus"].ID+"/invite", obj{"email": "gus@example.com"}, &v)
	again, _ := in.invited("gus@example.com")
	if v.URL != "" || first == again {
		t.Fatal(v, first, again)
	}
	in.from(home).fails(404, "GET", "/api/v1/invites/"+first, nil)
	in.from(home).ok("GET", "/api/v1/invites/"+again, nil, nil)

	// That an address is used in another team is only said in the email.
	_, m = send(bob, "Noor", "mila@example.com")
	if !strings.Contains(m, "You already sign in to Boardie") {
		t.Fatal(m)
	}
	ann.fails(422, "POST", "/api/v1/invites", obj{"name": "Hal", "email": "hal"})
	if _, there := ann.people()["Hal"]; there {
		t.Fatal("somebody without an address was added")
	}

	// Others on the team don't see the address.
	for _, p := range mila.people() {
		if p.Email != "" {
			t.Errorf("%+v", p)
		}
	}
}

// Nobody can send many emails to somebody through Boardie. They get the link instead.
func TestManyInvitesToOneAddress(t *testing.T) {
	in := shared(t)
	ann := in.newTeam("Ann")
	var v invitation
	ann.ok("POST", "/api/v1/invites", obj{"name": "Noor", "email": "noor@example.com"}, &v)
	in.invited("noor@example.com")
	again := func() string {
		t.Helper()
		var v invitation
		ann.ok("POST", "/api/v1/people/"+ann.people()["Noor"].ID+"/invite", obj{"email": "noor@example.com"}, &v)
		return v.URL
	}
	for range 4 {
		same(t, again(), "")
		in.invited("noor@example.com")
	}
	if again() == "" {
		t.Fatal("a sixth email was sent")
	}
	ann.ok("POST", "/api/v1/invites", obj{"name": "Nora", "email": "noor+2@example.com"}, &v)
	if v.URL == "" {
		t.Fatal("a sixth email was sent to the same mailbox")
	}
	in.noMail()
}

// Without teams it works too, and names whoever invites.
func TestInvitesByEmailWithoutTeams(t *testing.T) {
	port, mails := mailbox(t)
	in := start(t, func(c *config.Config) {
		c.SMTP = config.SMTP{Host: "127.0.0.1", Port: port, From: "Boardie <boardie@example.com>"}
	})
	in.mails = mails
	owner := in.setUp()
	owner.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil)
	owner.ok("POST", "/api/v1/invites", obj{"name": "Linda", "email": "linda@example.com"}, nil)
	code, m := in.invited("linda@example.com")
	if !strings.Contains(m, "Sam wants to share") || strings.Contains(m, "?no") {
		t.Fatal(m)
	}
	linda := in.from(outside)
	linda.ok("POST", "/api/v1/invites/"+code+"/join", obj{"email": "linda@example.com", "password": password}, nil)
	linda.want("open")

	// The mail server is gone, so there is a link to send.
	gone := start(t, func(c *config.Config) {
		c.SMTP = config.SMTP{Host: "127.0.0.1", Port: 1, From: "Boardie <boardie@example.com>"}
	})
	owner = gone.setUp()
	var v invitation
	owner.ok("POST", "/api/v1/invites", obj{"name": "Linda", "email": "linda@example.com"}, &v)
	same(t, v.Person.Email, "")
	gone.from(outside).ok("GET", "/api/v1/invites/"+v.URL[strings.LastIndex(v.URL, "/")+1:], nil, nil)

	// Without one there is nothing to try.
	none := start(t)
	none.setUp().fails(422, "POST", "/api/v1/invites", obj{"name": "Linda", "email": "linda@example.com"})
}

func TestSayingNoToAnInvite(t *testing.T) {
	in := shared(t)
	in.seats(4)
	ann := in.newTeam("Ann")
	ann.ok("POST", "/api/v1/invites", obj{"name": "Noor", "email": "noor@example.com"}, nil)
	code, _ := in.invited("noor@example.com")
	same(t, in.left(), seats{4, 2})
	noor := in.from(outside)
	noor.ok("DELETE", "/api/v1/invites/"+code, nil, nil)
	same(t, in.left(), seats{4, 3})
	if _, there := ann.people()["Noor"]; there {
		t.Fatal("they are still on the team")
	}
	noor.fails(404, "GET", "/api/v1/invites/"+code, nil)
	noor.fails(404, "DELETE", "/api/v1/invites/"+code, nil)

	// Somebody who can sign in may get a link too, which doesn't remove them.
	link := in.link("Bob")
	bob := in.come(link, "Bob")
	in.from(outside).fails(404, "DELETE", "/api/v1/invites/"+link, nil)
	bob.want("open")

	// The invite of a new team leaves nothing.
	link = in.link("Cy")
	same(t, in.left(), seats{4, 1})
	in.from(outside).ok("DELETE", "/api/v1/invites/"+link, nil, nil)
	same(t, in.left(), seats{4, 2})
	if all, err := in.app.Beta.Invitations(t.Context()); err != nil || len(all) != 0 {
		t.Fatal(all, err)
	}
}

func terms(version string) func(*config.Config) {
	return func(c *config.Config) {
		c.Terms = config.Terms{URL: "https://example.com/terms", PrivacyURL: "https://example.com/privacy", Version: version}
	}
}

func TestTerms(t *testing.T) {
	p := startProvider(t)
	in := shared(t, terms("2027-01-01"), p.set)
	type with struct {
		Terms *struct {
			Version, URL, Privacy string
			Changed               bool
		}
	}
	at := func(c *client) (v with) {
		t.Helper()
		if c.ok("GET", "/api/v1/session", nil, &v); v.Terms == nil {
			t.Fatal("no terms")
		}
		return v
	}
	accepted := func() string {
		t.Helper()
		all, err := in.app.Access.AcceptedTerms(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		var out []string
		for _, a := range all {
			if time.Since(a.At).Abs() > time.Minute {
				t.Fatal(a)
			}
			out = append(out, a.Version)
		}
		return strings.Join(out, " ")
	}
	ann := in.from(outside)
	same(t, *at(ann).Terms, struct {
		Version, URL, Privacy string
		Changed               bool
	}{"2027-01-01", "https://example.com/terms", "https://example.com/privacy", false})
	path, body := "/invites/"+in.link("Ann")+"/join", obj{"name": "Ann", "email": "ann@example.com", "password": password}
	// Nobody comes in, or gets an email, without agreeing to the version of now.
	ann.fails(422, "POST", "/api/v1"+path, body)
	body["terms"] = "2026-01-01"
	ann.fails(422, "POST", "/api/v1"+path, body)
	in.noMail()
	same(t, accepted(), "")
	body["terms"] = "2027-01-01"
	ann.confirm("POST", path, body)
	same(t, accepted(), "2027-01-01")
	same(t, at(ann).Terms.Changed, false)

	// The same with OpenID Connect.
	p.invite = in.link("Bob")
	bob := in.from(outside)
	p.visit(bob, false)
	bob.want("signed-out")
	p.terms = "2027-01-01"
	p.visit(bob, false)
	bob.want("open")
	same(t, accepted(), "2027-01-01 2027-01-01")
	bot, _ := in.agent(ann, "Bot")

	// They change, so everybody is asked again. Agents work on.
	in.app.Access.Terms.Version = "2027-06-01"
	same(t, at(ann).Terms.Changed, true)
	bot.ok("GET", "/api/v1/boards", nil, nil)
	bot.fails(403, "POST", "/api/v1/me/terms", obj{"version": "2027-06-01"})
	ann.fails(422, "POST", "/api/v1/me/terms", obj{"version": "2027-01-01"})
	for range 2 {
		ann.ok("POST", "/api/v1/me/terms", obj{"version": "2027-06-01"}, nil)
	}
	same(t, at(ann).Terms.Changed, false)
	same(t, at(bob).Terms.Changed, true)
	// Whoever doesn't agree can take their data and leave.
	if a := bob.download()["account.json"]; !strings.Contains(a, `"version": "2027-01-01"`) || strings.Contains(a, "2027-06-01") {
		t.Error(a)
	}
	same(t, accepted(), "2027-01-01 2027-01-01 2027-06-01")
	bob.ok("POST", "/api/v1/me/delete", obj{}, nil)
	bob.want("signed-out")
	same(t, accepted(), "2027-01-01 2027-06-01")
}

func TestTermsNeedTeams(t *testing.T) {
	check := func(teams bool, t config.Terms) error {
		c := config.Config{URL: "https://boardie.example.com", Database: "sqlite:x", Files: "x", MaxUploadMB: 1, RequestsLimit: 1,
			Teams: teams, SMTP: config.SMTP{Host: "localhost", From: "a@example.com"}, Terms: t}
		return c.Finish()
	}
	good := configTerms("https://example.com/terms", "https://example.com/privacy", "1")
	if err := check(true, good); err != nil {
		t.Fatal(err)
	}
	for says, err := range map[string]error{
		"BOARDIE_TEAMS":             check(false, good),
		"BOARDIE_TERMS_VERSION":     check(true, configTerms(good.URL, good.PrivacyURL, "")),
		"BOARDIE_TERMS_URL":         check(true, configTerms("example.com/terms", good.PrivacyURL, "1")),
		"BOARDIE_TERMS_PRIVACY_URL": check(true, configTerms(good.URL, "javascript:alert(1)", "1")),
	} {
		if err == nil || !strings.Contains(err.Error(), says) {
			t.Errorf("%s: %v", says, err)
		}
	}
	// Without them nobody is asked.
	in := shared(t)
	same(t, strings.Contains(fmt.Sprint(in.newTeam("Ann").session()), "terms"), false)
	in.from(outside).fails(401, "POST", "/api/v1/me/terms", obj{"version": "1"})
}

func configTerms(url, privacy, version string) config.Terms {
	return config.Terms{URL: url, PrivacyURL: privacy, Version: version}
}
