package app_test

import (
	"fmt"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/config"
)

// other returns a code that isn't this one.
func other(code string) string {
	if code[0] == '9' {
		return "0" + code[1:]
	}
	return string(code[0]+1) + code[1:]
}

func TestEmailIsConfirmed(t *testing.T) {
	in := shared(t)
	ann, bob := in.newTeam("Ann"), in.newTeam("Bob")
	_, first := ann.invite("Noor")
	_, second := bob.invite("Noor")
	join := func(code string, more obj) (string, obj) {
		body := obj{"name": "Noor", "email": "noor@example.com", "password": password}
		for k, v := range more {
			body[k] = v
		}
		return "/api/v1/invites/" + code + "/join", body
	}
	n := 0
	try := func(code string, more obj) (int, string) {
		n++
		path, body := join(code, more)
		c := in.from(fmt.Sprintf("203.0.113.%d", 100+n)) // tries are limited by address
		status, _, answer := c.send("POST", path, body)
		if more["emailCode"] == nil || status != 200 {
			c.want("signed-out")
		}
		return status, string(answer)
	}

	// What is wrong with the rest is said before an email is sent.
	for _, more := range []obj{{"name": "Ann"}, {"password": "short"}, {"email": "noor"}} {
		if status, answer := try(first, more); status < 400 {
			t.Fatalf("%v: %d %s", more, status, answer)
		}
	}
	// Somebody types the address of somebody else. Nothing is saved, so it stays free.
	if status, answer := try(first, nil); status != 200 || !strings.Contains(answer, `"emailed":true`) {
		t.Fatal(status, answer)
	}
	code := in.code("noor@example.com")
	// An address that is already used gets the same answer.
	_, unused := try(first, nil)
	in.code("noor@example.com")
	if _, used := try(first, obj{"email": "ann@example.com"}); used != unused {
		t.Fatalf("%s, but %s", used, unused)
	}
	nextMail(t, in.mails)

	// The code is for this person and this address.
	if status, answer := try(second, obj{"emailCode": code}); status != 403 {
		t.Fatal(status, answer)
	}
	if status, answer := try(first, obj{"emailCode": code, "email": "eve@example.com"}); status != 403 {
		t.Fatal(status, answer)
	}
	if status, answer := try(first, obj{"emailCode": other(code)}); status != 403 {
		t.Fatal(status, answer)
	}
	// Letters that look alike, or that become the same in small letters, make another address.
	for _, email := range []string{"noor@examp\u0130le.com", "noor@\u212Aexample.com"} {
		try(second, obj{"email": email})
		m := nextMail(t, in.mails)
		for _, plain := range []string{"noor@exampile.com", "noor@kexample.com"} {
			if status, answer := try(second, obj{"emailCode": sixDigits.FindStringSubmatch(m)[1], "email": plain}); status != 403 {
				t.Fatal(email, plain, status, answer)
			}
		}
	}
	// It may be typed in parts, and the address in capitals.
	if status, answer := try(first, obj{"emailCode": " " + code[:3] + " " + code[3:], "email": "Noor@Example.com"}); status != 200 {
		t.Fatal(status, answer)
	}
	in.from(outside).ok("POST", "/api/v1/session", obj{"email": "noor@example.com", "password": password}, nil)
	// It was taken since the email was sent.
	try(second, nil)
	if m := nextMail(t, in.mails); sixDigits.MatchString(m) {
		t.Fatal(m)
	}
}

// Guessing doesn't work, and one team can't use up the tries or the emails of another one.
func TestGuessingEmailCodes(t *testing.T) {
	in := shared(t)
	ann, bob := in.newTeam("Ann"), in.newTeam("Bob")
	n := 0
	try := func(invite string, more obj) int {
		n++
		body := obj{"email": "noor@example.com", "password": password}
		for k, v := range more {
			body[k] = v
		}
		status, _, _ := in.from(fmt.Sprintf("203.0.113.%d", n)).send("POST", "/api/v1/invites/"+invite+"/join", body)
		return status
	}
	_, first := ann.invite("Noor")
	try(first, nil)
	code := in.code("noor@example.com")
	// Somebody else in the same team doesn't start again.
	_, second := ann.invite("Nora")
	for i := range 10 {
		if status := try([]string{first, second}[i%2], obj{"emailCode": other(code)}); status != 403 {
			t.Fatal(i, status)
		}
	}
	if status := try(first, obj{"emailCode": code}); status != 429 {
		t.Fatal(status)
	}
	for range 4 {
		if status := try(second, nil); status != 200 {
			t.Fatal(status)
		}
		in.code("noor@example.com")
	}
	if status := try(second, nil); status != 429 {
		t.Fatal(status)
	}
	_, third := bob.invite("Noor")
	in.come(third, "noor")
}

func TestEmailThatCantBeSent(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.SMTP.Port = 1 })
	_, link, err := in.app.Access.AddTeam(t.Context(), "Ann")
	if err != nil {
		t.Fatal(err)
	}
	for range 7 { // more than what may be sent
		in.from(outside).fails(424, "POST", "/api/v1/invites/"+link[strings.LastIndex(link, "/")+1:]+"/join", obj{"email": email, "password": password})
	}
}

// Somebody who came in with OpenID Connect, which says nothing about their address.
func TestConfirmingInTheSettings(t *testing.T) {
	p := startProvider(t)
	in := shared(t, p.set)
	_, link, err := in.app.Access.AddTeam(t.Context(), "Ann")
	if err != nil {
		t.Fatal(err)
	}
	ann := in.from(outside)
	p.invite = link[strings.LastIndex(link, "/")+1:]
	p.visit(ann, false)
	ann.want("open")
	ann.confirm("PUT", "/password", obj{"email": "ann@example.com", "password": password})
	if !ann.session().Person.HasPassword {
		t.Fatal("there is no password")
	}
	in.from(outside).ok("POST", "/api/v1/session", obj{"email": "ann@example.com", "password": password}, nil)
}

// Without teams nothing is asked, also when the server can send email.
func TestOneTeamConfirmsNothing(t *testing.T) {
	port, mails := mailbox(t)
	in := start(t, func(c *config.Config) {
		c.SMTP = config.SMTP{Host: "127.0.0.1", Port: port, From: "Boardie <boardie@example.com>"}
	})
	owner := in.setUp()
	_, code := owner.invite("Linda")
	linda := in.from(outside)
	linda.ok("POST", "/api/v1/invites/"+code+"/join", obj{"email": "linda@example.com", "password": password}, nil)
	linda.want("open")
	select {
	case m := <-mails:
		t.Fatal(m)
	default:
	}
}

func TestTeamsNeedAMailServer(t *testing.T) {
	c := config.Config{URL: "https://boardie.example.com", Database: "sqlite:x", Files: "x", MaxUploadMB: 1, RequestsLimit: 1}
	if err := c.Finish(); err != nil {
		t.Fatal(err)
	}
	c.Teams = true
	if err := c.Finish(); err == nil || !strings.Contains(err.Error(), "BOARDIE_SMTP_HOST") {
		t.Fatal(err)
	}
}

func TestLinkTitlesSetting(t *testing.T) {
	c := config.Config{URL: "https://boardie.example.com", Database: "sqlite:x", Files: "x", MaxUploadMB: 1, RequestsLimit: 1}
	for _, v := range []string{"public", "all", "off"} {
		if c.LinkTitles = v; c.Finish() != nil {
			t.Fatal(c.Finish())
		}
	}
	c.LinkTitles = "yes"
	if err := c.Finish(); err == nil || !strings.Contains(err.Error(), "BOARDIE_LINK_TITLES") {
		t.Fatal(err)
	}
	// Teams that don't know each other must not look around in the network of the server.
	c.Teams, c.SMTP, c.LinkTitles = true, config.SMTP{Host: "mail", From: "a@example.com"}, "all"
	if err := c.Finish(); err == nil || !strings.Contains(err.Error(), "BOARDIE_LINK_TITLES") {
		t.Fatal(err)
	}
}
