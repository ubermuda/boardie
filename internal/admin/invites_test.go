package admin

import (
	"bufio"
	"fmt"
	"net"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// post is a mail server that refuses every address with "bad" in it.
func post(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				say := func(s string) { fmt.Fprintf(c, "%s\r\n", s) }
				say("220 test")
				text := false
				for in := bufio.NewScanner(c); in.Scan(); {
					s := in.Text()
					switch {
					case text && s != ".":
					case text:
						text = false
						say("250 ok")
					case strings.HasPrefix(s, "DATA"):
						text = true
						say("354 go on")
					case strings.HasPrefix(s, "RCPT") && strings.Contains(s, "bad"):
						say("550 no such address")
					case strings.HasPrefix(s, "QUIT"):
						say("221 bye")
						return
					default:
						say("250 ok")
					}
				}
			}()
		}
	}()
	return l.Addr().(*net.TCPAddr).Port
}

func (p *page) does(path string, form url.Values) {
	p.t.Helper()
	if status, text := p.send("POST", path, form); status != 303 {
		p.t.Fatalf("%s: %d %s", path, status, text)
	}
}

func (p *page) refuses(path string, form url.Values, all ...string) {
	p.t.Helper()
	status, text := p.send("POST", path, form)
	if status != 400 && status != 404 {
		p.t.Fatalf("%s: %d %s", path, status, text)
	}
	for _, s := range all {
		if !strings.Contains(text, s) {
			p.t.Fatalf("%s has no %q: %s", path, s, text)
		}
	}
}

func (p *page) waits(emails ...string) {
	p.t.Helper()
	for i, e := range emails {
		if err := p.app.DB.AddWaiting(p.t.Context(), beta.Waiting{ID: core.NewID(), Email: e, At: core.Now().Add(time.Duration(i) * time.Second)}); err != nil {
			p.t.Fatal(err)
		}
	}
}

func (p *page) list() (ids []core.ID, emails string) {
	p.t.Helper()
	all, err := p.app.Beta.Waiting(p.t.Context())
	if err != nil {
		p.t.Fatal(err)
	}
	for _, w := range all {
		ids, emails = append(ids, w.ID), strings.TrimSpace(emails+" "+strings.TrimSuffix(w.Email, "@example.com"))
	}
	return ids, emails
}

func (p *page) sent() map[string]beta.Invitation {
	p.t.Helper()
	all, err := p.app.Beta.Invitations(p.t.Context())
	if err != nil {
		p.t.Fatal(err)
	}
	out := map[string]beta.Invitation{}
	for _, i := range all {
		out[i.Email] = i
	}
	return out
}

func TestWaitingListAndInvitations(t *testing.T) {
	port := post(t)
	p := open(t, func(c *config.Config) { c.SMTP.Port = port })
	p.has("/", "once there is a limit", "There are none.")
	p.does("/seats", url.Values{"seats": {"8"}})
	p.has("/", "Nobody is waiting.")
	p.team("Linda") // takes 2, with a friend
	p.has("/", "1 was sent by people who are in")
	p.waits("ann@example.com", "bad1@example.com", "ben@example.com", "<b>@example.com", "kei@example.com")
	ids, _ := p.list()
	p.has("/", "ann@example.com", "&lt;b&gt;@example.com", "Invite several", `max="5"`)

	p.does("/waiting/"+string(ids[0])+"/invite", nil)
	p.refuses("/waiting/"+string(ids[0])+"/invite", nil, "aren’t on the waiting list any more")
	p.refuses("/waiting/x/invite", nil, "aren’t on the waiting list any more")
	p.does("/waiting/"+string(ids[3])+"/remove", nil)
	p.refuses("/waiting/"+string(ids[1])+"/invite", nil, "couldn’t be sent")
	if _, l := p.list(); l != "bad1 ben kei" {
		t.Fatal(l)
	}
	p.has("/", "5 seats left", "1 more was sent by people who are in")

	// One that doesn't work doesn't stop those behind it.
	for _, wrong := range []string{"", "0", "51", "x"} {
		p.refuses("/waiting/first", url.Values{"many": {wrong}}, "from 1 to 50")
	}
	p.refuses("/waiting/first", url.Values{"many": {"2"}}, "1 of 2 were invited", "couldn’t be sent")
	if _, l := p.list(); l != "bad1 kei" {
		t.Fatal(l)
	}
	p.does("/waiting/"+string(ids[1])+"/remove", nil)
	p.does("/waiting/first", url.Values{"many": {"9"}})

	p.refuses("/invitations", url.Values{"email": {"kei@example.com"}}, "already has an invitation", `value="kei@example.com"`)
	p.refuses("/invitations", url.Values{"email": {`"><b>`}}, "&lt;b&gt;")
	p.does("/invitations", url.Values{"email": {"noor@example.com"}})
	all := p.sent()
	if len(all) != 4 {
		t.Fatal(all)
	}
	p.has("/", "2 seats left", "noor@example.com")
	at := "/invitations/" + string(all["noor@example.com"].ID)
	p.does(at+"/again", nil)
	past := core.Now().Add(-time.Hour)
	if err := p.app.DB.SetInvite(t.Context(), all["noor@example.com"].ID, []byte("noor"), &past, "noor@example.com"); err != nil {
		t.Fatal(err)
	}
	p.has("/", "3 seats left", "Ran out")
	p.does(at+"/withdraw", nil)
	for _, a := range []string{at, "/invitations/x", "/invitations/" + nobody} {
		p.refuses(a+"/withdraw", nil)
		p.refuses(a+"/again", nil)
	}

	// With no seats left, everybody stays on the list.
	p.waits("one@example.com", "two@example.com", "three@example.com", "four@example.com", "five@example.com")
	p.refuses("/waiting/first", url.Values{"many": {"5"}}, "3 of 5 were invited", "no spots left")
	if _, l := p.list(); l != "four five" {
		t.Fatal(l)
	}
	if text := p.has("/", "0 seats left"); strings.Contains(text, "Invite several") {
		t.Fatal(text)
	}
}

// Those who refuse email can't keep everybody else out.
func TestAddressesThatRefuse(t *testing.T) {
	port := post(t)
	p := open(t, func(c *config.Config) { c.SMTP.Port = port })
	p.does("/seats", url.Values{"seats": {"9"}})
	p.waits("bad1@example.com", "bad2@example.com", "bad3@example.com", "ann@example.com", "ben@example.com")
	p.refuses("/waiting/first", url.Values{"many": {"5"}}, "0 of 5 were invited")
	p.does("/waiting/first", url.Values{"many": {"2"}})
	if _, l := p.list(); l != "bad1 bad2 bad3" {
		t.Fatal(l)
	}
	p.refuses("/waiting/first", url.Values{"many": {"3"}}, "0 of 3 were invited")
}

// Somebody whose invitation ran out can ask for a spot again.
func TestAskingAgain(t *testing.T) {
	port := post(t)
	p := open(t, func(c *config.Config) { c.SMTP.Port = port })
	p.does("/seats", url.Values{"seats": {"3"}})
	linda := p.team("Linda")
	p.does("/seats", url.Values{"seats": {"3"}})
	p.waits("ann@example.com", "ben@example.com")
	p.does("/waiting/first", url.Values{"many": {"2"}})
	was, past := p.sent(), core.Now().Add(-time.Hour)
	if err := p.app.DB.SetInvite(t.Context(), was["ann@example.com"].ID, []byte("ann"), &past, "ann@example.com"); err != nil {
		t.Fatal(err)
	}
	p.waits("Ann@example.com", "ben@example.com", linda.Email, "cat@example.com")
	p.refuses("/waiting/first", url.Values{"many": {"4"}}, "3 of 4 were invited", "already uses")
	if _, l := p.list(); l != "linda" {
		t.Fatal(l)
	}
	now := p.sent()
	if len(now) != 3 || now["ann@example.com"].ID != was["ann@example.com"].ID || !now["ann@example.com"].Until.After(core.Now()) {
		t.Fatal(now)
	}

	// With no seats left, it isn't about the address, so whoever waits the longest stays first.
	p.waits("dan@example.com", "eve@example.com")
	p.refuses("/waiting/first", url.Values{"many": {"3"}}, "1 of 3 were invited", "no spots left")
	p.does("/seats", url.Values{"seats": {"1"}})
	p.does("/waiting/first", url.Values{"many": {"1"}})
	if _, l := p.list(); l != "linda" {
		t.Fatal(l)
	}
}

func TestPressingTwice(t *testing.T) {
	port := post(t)
	p := open(t, func(c *config.Config) { c.SMTP.Port = port })
	p.does("/seats", url.Values{"seats": {"9"}})
	p.waits("ann@example.com")
	ids, _ := p.list()
	var all sync.WaitGroup
	for range 4 {
		all.Go(func() { p.send("POST", "/waiting/"+string(ids[0])+"/invite", nil) })
		all.Go(func() { p.send("POST", "/invitations", url.Values{"email": {"ann@example.com"}}) })
	}
	all.Wait()
	p.has("/", "8 seats left")
}

// After three that fail, the mail server is likely the problem.
func TestManyThatCantBeSent(t *testing.T) {
	p := open(t)
	p.does("/seats", url.Values{"seats": {"9"}})
	p.waits("ann@example.com", "ben@example.com", "cat@example.com", "dan@example.com")
	p.refuses("/waiting/first", url.Values{"many": {"4"}}, "0 of 4 were invited", "9 seats left")
	if len(p.sent()) != 0 {
		t.Fatal(p.sent())
	}
}

func TestLongWaitingList(t *testing.T) {
	p := open(t)
	p.does("/seats", url.Values{"seats": {"9"}})
	var all []string
	for i := range 60 {
		all = append(all, fmt.Sprintf("p%d@example.com", i))
	}
	p.waits(all...)
	if text := p.has("/", "p49@", "Show 10 more"); strings.Contains(text, "p50@") {
		t.Fatal(text)
	}
	p.has("/?show=100", "p59@")
}

func TestAcceptedTerms(t *testing.T) {
	p := open(t, func(c *config.Config) {
		c.Terms = config.Terms{Version: "2", URL: "https://example.com/terms", PrivacyURL: "https://example.com/privacy"}
	})
	linda := p.team("Linda")
	at := "/teams/" + string(linda.ID)
	p.has(at, "Accepted the terms", "Not yet")
	for i, v := range []string{"1", "2"} {
		if err := p.app.DB.AcceptTerms(t.Context(), access.Accepted{Person: linda.ID, Version: v, At: core.Now().Add(time.Duration(i) * time.Second)}); err != nil {
			t.Fatal(err)
		}
	}
	if text := p.has(at, "Version 2, today"); strings.Contains(text, "Version 1") {
		t.Fatal(text)
	}
}

// The command is made to be pasted into a shell.
func TestDeleteCommand(t *testing.T) {
	p := open(t)
	linda := p.team("Linda")
	p.has("/teams/"+string(linda.ID), "boardie delete-team linda@example.com<")
	for _, wrong := range []string{"a;reboot@example.com", "$(reboot)@example.com", "`reboot`@example.com", "--yes@example.com", "a b@example.com", ""} {
		v := team{Team: access.Team{Owner: "7", People: []access.Person{{Email: wrong}}}}
		if got := v.Command(); got != "boardie delete-team 7" {
			t.Error(wrong, got)
		}
	}
}
