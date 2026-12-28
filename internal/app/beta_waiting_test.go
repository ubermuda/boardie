package app_test

import (
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

var listLink = regexp.MustCompile(`/waiting(/leave)?#(\S+)`)

// listed waits for an email about the list, and returns what its links have after the #.
func (in *install) listed(to string) (join, leave obj, mail string) {
	in.t.Helper()
	m := nextMail(in.t, in.mails)
	if !strings.Contains(m, "To: <"+to+">") {
		in.t.Fatalf("not for %s: %s", to, m)
	}
	for _, l := range listLink.FindAllStringSubmatch(m[:strings.Index(m, "text/html")], -1) {
		q, err := url.ParseQuery(l[2])
		if err != nil || !strings.EqualFold(q.Get("email"), to) {
			in.t.Fatal(l, err)
		}
		if v := (obj{"email": q.Get("email"), "code": q.Get("code")}); l[1] == "" {
			join = v
		} else {
			leave = v
		}
	}
	return join, leave, m
}

func (in *install) waiting() string {
	in.t.Helper()
	all, err := in.app.Beta.Waiting(in.t.Context())
	if err != nil {
		in.t.Fatal(err)
	}
	var out []string
	for _, w := range all {
		out = append(out, w.Email)
	}
	return strings.Join(out, " ")
}

// wait puts somebody on the list.
func (in *install) wait(from, email string) {
	in.t.Helper()
	in.from(from).ok("POST", "/api/v1/waiting", obj{"email": email}, nil)
	join, _, _ := in.listed(email)
	in.from(outside).ok("POST", "/api/v1/waiting/confirm", join, nil)
}

func TestWaitingList(t *testing.T) {
	in := shared(t)
	c := in.from(outside)
	c.fails(404, "POST", "/api/v1/waiting", obj{"email": "noor@example.com"})
	in.seats(2)
	in.newTeam("Ann")

	// Nothing is kept before the link in the email is used.
	ask := func(from, email string) string {
		t.Helper()
		status, _, answer := in.from(from).send("POST", "/api/v1/waiting", obj{"email": email})
		return fmt.Sprint(status, string(answer))
	}
	first := ask("203.0.113.1", "Noor@example.com")
	join, leave, _ := in.listed("Noor@example.com")
	same(t, in.waiting(), "")
	for _, change := range []func(obj){
		func(o obj) { o["email"] = "eve@example.com" },
		func(o obj) { o["code"] = "9" + o["code"].(string) }, // more time
		func(o obj) { o["code"] = leave["code"] },
		func(o obj) { o["code"] = "" },
	} {
		bad := obj{"email": join["email"], "code": join["code"]}
		change(bad)
		c.fails(422, "POST", "/api/v1/waiting/confirm", bad)
	}
	for range 2 {
		c.ok("POST", "/api/v1/waiting/confirm", join, nil)
		same(t, in.waiting(), "Noor@example.com")
	}
	same(t, in.left(), seats{2, 1}) // it takes no seat

	// Only the email says that somebody is on the list, or uses Boardie.
	same(t, ask("203.0.113.2", "noor@example.com"), first)
	if j, l, m := in.listed("noor@example.com"); j != nil || l == nil || !strings.Contains(m, "already on the waiting list") {
		t.Fatal(m)
	}
	same(t, ask("203.0.113.3", "Ann@example.com"), first)
	if j, l, m := in.listed("Ann@example.com"); j != nil || l != nil || !strings.Contains(m, "/sign-in") {
		t.Fatal(m)
	}

	// The link to leave can't be made up, works for good, and says the same when they're gone.
	c.fails(422, "POST", "/api/v1/waiting/leave", obj{"email": "noor@example.com", "code": join["code"]})
	for range 2 {
		c.ok("POST", "/api/v1/waiting/leave", leave, nil)
		same(t, in.waiting(), "")
	}
	c.fails(422, "POST", "/api/v1/waiting", obj{"email": "noor"})
}

// The form is on another site, whose visitors may be signed in here.
func TestWaitingListFromAnotherSite(t *testing.T) {
	in := shared(t)
	in.seats(5)
	ann := in.newTeam("Ann")
	other := func(method, path, body string) *http.Response {
		t.Helper()
		req := ann.request(method, "/api/v1"+path, nil)
		req.Body, req.ContentLength = http.NoBody, 0
		if body != "" {
			req = ann.request(method, "/api/v1"+path, obj{"email": body})
		}
		req.Header.Set("Origin", "https://example.org")
		req.Header.Set("Sec-Fetch-Site", "cross-site")
		if method == "OPTIONS" {
			req.Header.Set("Access-Control-Request-Method", "POST")
			req.Header.Set("Access-Control-Request-Headers", "content-type")
		}
		res, err := ann.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res
	}
	res := other("OPTIONS", "/waiting", "")
	if res.StatusCode != 204 || res.Header.Get("Access-Control-Allow-Origin") != "*" || res.Header.Get("Access-Control-Allow-Headers") != "Content-Type" || res.Header.Get("Access-Control-Allow-Credentials") != "" {
		t.Fatal(res.StatusCode, res.Header)
	}
	if res = other("POST", "/waiting", "noor@example.com"); res.StatusCode != 204 || res.Header.Get("Access-Control-Allow-Origin") != "*" {
		t.Fatal(res.StatusCode, res.Header)
	}
	in.listed("noor@example.com")
	// Nothing else is open to other sites.
	for _, path := range []string{"/waiting/confirm", "/waiting/leave", "/invites"} {
		if res := other("POST", path, "noor@example.com"); res.Header.Get("Access-Control-Allow-Origin") != "" || res.StatusCode < 400 {
			t.Errorf("%s: %d", path, res.StatusCode)
		}
	}
	ann.want("open")
}

func TestManyOnTheWaitingList(t *testing.T) {
	in := shared(t)
	in.seats(1)
	for i := range 3 {
		in.from(fmt.Sprintf("203.0.113.%d", i)).ok("POST", "/api/v1/waiting", obj{"email": "noor@example.com"}, nil)
		in.listed("noor@example.com")
	}
	in.from("203.0.113.9").fails(429, "POST", "/api/v1/waiting", obj{"email": "NOOR+more@example.com"})
	for i := range 10 {
		email := fmt.Sprintf("noor%d@example.com", i)
		in.from(outside).ok("POST", "/api/v1/waiting", obj{"email": email}, nil)
		in.listed(email)
	}
	in.from(outside).fails(429, "POST", "/api/v1/waiting", obj{"email": "eve@example.com"})
	in.noMail()
}

func TestInvitingFromTheWaitingList(t *testing.T) {
	in := shared(t)
	in.seats(3)
	ctx, beta := t.Context(), in.app.Beta
	in.newTeam("Ann")
	in.wait("203.0.113.1", "noor@example.com")
	in.wait("203.0.113.2", "eve@example.com")
	in.wait("203.0.113.3", "flo@example.com")
	list, err := beta.Waiting(ctx)
	if err != nil {
		t.Fatal(err)
	}
	noor, err := beta.InviteWaiting(ctx, list[0].ID)
	if err != nil {
		t.Fatal(err)
	}
	if noor.Email != "noor@example.com" || time.Since(noor.Sent) > time.Minute || time.Until(noor.Until) < 6*24*time.Hour {
		t.Fatalf("%+v", noor)
	}
	first, m := in.invited("noor@example.com")
	if !strings.Contains(m, "Your spot on Boardie is ready") {
		t.Fatal(m)
	}
	same(t, in.waiting(), "eve@example.com flo@example.com")
	same(t, in.left(), seats{3, 1})
	conflict := func(_ any, err error) {
		t.Helper()
		if core.KindOf(err) != core.KindConflict {
			t.Fatal(err)
		}
	}
	conflict(beta.InviteAddress(ctx, "NOOR@example.com"))
	conflict(beta.InviteAddress(ctx, "ann@example.com"))
	if _, err := beta.InviteWaiting(ctx, list[0].ID); core.KindOf(err) != core.KindNotFound {
		t.Fatal(err)
	}

	// The last seat goes to Eve, so Flo stays on the list.
	eve, err := beta.InviteAddress(ctx, "eve@example.com")
	if err != nil {
		t.Fatal(err)
	}
	evesCode, _ := in.invited("eve@example.com")
	conflict(beta.InviteWaiting(ctx, list[2].ID))
	same(t, in.waiting(), "flo@example.com")

	// Sending it again needs no other seat, unless the first one ran out.
	if _, err := beta.SendAgain(ctx, noor.ID); err != nil {
		t.Fatal(err)
	}
	second, _ := in.invited("noor@example.com")
	in.from(outside).fails(404, "GET", "/api/v1/invites/"+first, nil)
	same(t, in.left(), seats{3, 0})
	ended := time.Now().Add(-time.Minute)
	if err := in.app.DB.SetInvite(ctx, eve.ID, []byte("eve"), &ended, "eve@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := beta.InviteWaiting(ctx, list[2].ID); err != nil {
		t.Fatal(err)
	}
	in.invited("flo@example.com")
	conflict(beta.SendAgain(ctx, eve.ID))
	in.from(outside).fails(404, "GET", "/api/v1/invites/"+evesCode, nil)
	in.noMail()

	// They come in without a code, and say their name.
	c := in.from(outside)
	var is struct{ Name, Email, By string }
	c.ok("GET", "/api/v1/invites/"+second, nil, &is)
	same(t, is, struct{ Name, Email, By string }{"", "noor@example.com", ""})
	c.ok("POST", "/api/v1/invites/"+second+"/join", obj{"name": "Noor", "email": "noor@example.com", "password": password}, nil)
	c.want("open")
	if err := beta.Withdraw(ctx, noor.ID); core.KindOf(err) != core.KindNotFound {
		t.Fatal(err)
	}
	if err := beta.Withdraw(ctx, eve.ID); err != nil {
		t.Fatal(err)
	}
	all, err := beta.Invitations(ctx)
	if err != nil || len(all) != 1 || all[0].Email != "flo@example.com" {
		t.Fatal(all, err)
	}
	same(t, in.left(), seats{3, 0})
}

// Somebody on the list may be invited by a member too.
func TestComingInEndsTheWait(t *testing.T) {
	in := shared(t)
	in.seats(5)
	ann := in.newTeam("Ann")
	in.wait("203.0.113.1", "Noor@example.com")
	_, code := ann.invite("Noor")
	same(t, in.waiting(), "Noor@example.com")
	in.from("203.0.113.2").confirm("POST", "/invites/"+code+"/join", obj{"name": "Noor", "email": "noor@example.com", "password": password})
	same(t, in.waiting(), "")
}

// When an email can't be sent, nothing is different from before.
func TestSpotsThatCantBeSent(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.SMTP.Port = 1 })
	in.seats(2)
	in.from(outside).fails(424, "POST", "/api/v1/waiting", obj{"email": "noor@example.com"})
	if _, err := in.app.Beta.InviteAddress(t.Context(), "noor@example.com"); core.KindOf(err) != core.KindUnavailable {
		t.Fatal(err)
	}
	same(t, in.left(), seats{2, 2})
	if all, err := in.app.Beta.Invitations(t.Context()); err != nil || len(all) != 0 {
		t.Fatal(all, err)
	}
}
