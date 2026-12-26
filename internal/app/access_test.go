package app_test

import (
	"bytes"
	"crypto/sha256"
	"log/slog"
	"net/http"
	"net/netip"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
)

type session struct {
	State      string
	SignedIn   bool
	AskLocal   bool
	OIDCLinked bool
	NoPassword bool
}

func (c *client) session() (s session) {
	c.in.t.Helper()
	c.ok("GET", "/api/v1/session", nil, &s)
	return s
}

func (c *client) want(state string, signedIn bool) {
	c.in.t.Helper()
	if s := c.session(); s.State != state || s.SignedIn != signedIn {
		c.in.t.Fatalf("session is %+v, want %s, signed in %v", s, state, signedIn)
	}
}

func TestFirstRunAndSignIn(t *testing.T) {
	in := start(t)
	c := in.from(outside)
	c.want("setup", false)
	c.fails(422, "POST", "/api/v1/setup", map[string]any{"email": "nope", "password": password, "code": in.code()})
	c.fails(422, "POST", "/api/v1/setup", map[string]any{"email": email, "password": "short", "code": in.code()})
	in.setUp().want("open", true)
	c.want("signed-out", false)
	// Only the first account is ever created.
	c.fails(409, "POST", "/api/v1/setup", map[string]any{"email": "eve@example.com", "password": password})
	c.fails(401, "POST", "/api/v1/session", map[string]any{"email": email, "password": "wrong password"})
	c.fails(401, "POST", "/api/v1/session", map[string]any{"email": "eve@example.com", "password": password})
	c.want("signed-out", false)
	c.ok("POST", "/api/v1/session", map[string]any{"email": "Sam@Example.com ", "password": password}, nil)
	c.want("open", true)
	c.ok("DELETE", "/api/v1/session", nil, nil)
	c.want("signed-out", false)
}

// Only a visit that is surely local can set up the app without the code.
func TestSetupCode(t *testing.T) {
	const docker = "172.30.0.1"
	begin := func(t *testing.T) *install {
		in := start(t)
		in.app.API.Network.Gateways = []netip.Addr{netip.MustParseAddr(docker)}
		return in
	}
	account := func(code string) obj { return obj{"email": email, "password": password, "code": code} }
	in := begin(t)
	if other := begin(t).code(); other == in.code() || len(other) != 9 {
		t.Fatalf("the codes: %s and %s", other, in.code())
	}
	rebound := in.from(home)
	rebound.host = "evil.example"
	for name, c := range map[string]*client{"outside": in.from(outside), "hidden": in.from(docker), "a proxy that doesn't say": in.from(""), "another address": rebound} {
		for _, code := range []string{"", "WRONG", "-"} {
			if msg := c.fails(403, "POST", "/api/v1/setup", account(code)); !strings.Contains(msg, "setup code") {
				t.Fatalf("%s: %s", name, msg)
			}
		}
	}
	// It may be typed without care.
	c := in.from("198.51.100.9")
	c.ok("POST", "/api/v1/setup", account(" "+strings.ToLower(strings.ReplaceAll(in.code(), "-", " "))), nil)
	c.want("open", true)
	if in.code() != "" {
		t.Fatal("there is no code any more")
	}
	c.fails(409, "POST", "/api/v1/setup", account(""))

	in = begin(t)
	in.from(home).ok("POST", "/api/v1/setup", obj{"email": email, "password": password}, nil)
}

func TestGuessingIsSlowedDown(t *testing.T) {
	in := start(t)
	in.setUp()
	c := in.from("198.51.100.4")
	for range 10 {
		c.fails(401, "POST", "/api/v1/session", map[string]any{"email": email, "password": "wrong password"})
	}
	c.fails(429, "POST", "/api/v1/session", map[string]any{"email": email, "password": password})
	in.from(home).ok("POST", "/api/v1/session", map[string]any{"email": email, "password": password}, nil)
}

// Someone at the same address, such as behind a proxy that isn't listed, can't use up the
// attempts of a browser that signed in before.
func TestKnownBrowsersHaveTheirOwnAttempts(t *testing.T) {
	var logged bytes.Buffer
	was := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&logged, nil)))
	defer slog.SetDefault(was)
	in := start(t, func(c *config.Config) { c.TrustedProxies = nil })
	owner := in.setUp()
	owner.want("open", true)
	owner.ok("DELETE", "/api/v1/session", nil, nil)
	right, wrong := obj{"email": email, "password": password}, obj{"email": email, "password": "wrong password"}

	stranger := in.from("198.51.100.4")
	for range 10 {
		stranger.send("POST", "/api/v1/session", wrong)
	}
	stranger.fails(429, "POST", "/api/v1/session", right)
	owner.ok("POST", "/api/v1/session", right, nil)
	owner.want("open", true)
	owner.ok("DELETE", "/api/v1/session", nil, nil)

	// It gives no access, can't be made up, and has the same limit.
	owner.fails(401, "GET", "/api/v1/boards", nil)
	stranger.head = map[string]string{"Cookie": "boardie-known=MADEUP.MADEUP"}
	stranger.fails(429, "POST", "/api/v1/session", right)
	for range 10 {
		owner.send("POST", "/api/v1/session", wrong)
	}
	owner.fails(429, "POST", "/api/v1/session", right)

	if n := strings.Count(logged.String(), "BOARDIE_TRUSTED_PROXIES"); n != 1 {
		t.Fatalf("the log mentions the proxy %d times: %s", n, logged.String())
	}
}

// Every call in the API description must refuse a stranger, unless it is one
// of these.
func TestNothingWorksWithoutSigningIn(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	open := map[string]bool{
		"get-session": true, "create-account": true, "skip-account": true, "sign-in": true, "sign-out": true,
		"forgot-password": true, "reset-password": true, "start-oidc": true,
	}
	var doc struct {
		Paths map[string]map[string]struct{ OperationID string }
	}
	in.from(outside).ok("GET", "/api/openapi.json", nil, &doc)
	id := "0198c0de-0000-7000-8000-000000000000"
	checked := 0
	for path, methods := range doc.Paths {
		for method, op := range methods {
			if open[op.OperationID] {
				continue
			}
			checked++
			path := strings.ReplaceAll(path, "{id}", id)
			for name, c := range map[string]*client{
				"stranger": in.from(outside), "neighbour": in.from(home), "bad key": in.withKey("kb_nope"), "no kind of key": in.withKey("nope"),
			} {
				if status, _, b := c.send(strings.ToUpper(method), path, map[string]any{}); status != 401 {
					t.Errorf("%s: %s got %d %s", op.OperationID, name, status, b)
				}
			}
			// A key that doesn't work must not fall back to the session.
			req := owner.request(strings.ToUpper(method), path, map[string]any{})
			req.Header.Set("Authorization", "Bearer kb_nope")
			res, err := owner.http.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			res.Body.Close()
			if res.StatusCode != 401 {
				t.Errorf("%s: a bad key next to a session got %d", op.OperationID, res.StatusCode)
			}
		}
	}
	if checked < 30 {
		t.Fatalf("only %d calls were checked", checked)
	}
}

func TestLocalNetwork(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	if !owner.session().AskLocal {
		t.Fatal("the first run should ask about the local network")
	}
	near := in.from(home)
	near.want("signed-out", false) // until the person chooses
	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "skip"}, nil)
	if owner.session().AskLocal {
		t.Fatal("it was chosen")
	}
	near.want("open", false)
	var b struct{ ID string }
	near.ok("POST", "/api/v1/boards", map[string]any{"name": "Home"}, &b)

	// Still closed to everyone else.
	in.from(outside).fails(401, "GET", "/api/v1/boards", nil)
	in.from(outside+", "+outside).fails(401, "GET", "/api/v1/boards", nil)
	in.from(home+", "+outside).fails(401, "GET", "/api/v1/boards", nil) // made up by the visitor
	in.from("").fails(401, "GET", "/api/v1/boards", nil)                // the proxy didn't say
	rebound := in.from(home)
	rebound.host = "evil.example"
	rebound.fails(401, "GET", "/api/v1/boards", nil)
	elsewhere := in.from(home)
	elsewhere.head = map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://evil.example"}
	elsewhere.fails(403, "POST", "/api/v1/boards", map[string]any{"name": "x"})
	bad := in.from(home)
	bad.key = "kb_nope"
	bad.fails(401, "GET", "/api/v1/boards", nil)

	// What gives or takes away access needs signing in.
	near.fails(401, "GET", "/api/v1/agents", nil)
	near.fails(401, "POST", "/api/v1/agents", map[string]any{"name": "Sneaky"})
	near.fails(401, "PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "ask"})
	near.fails(401, "GET", "/api/v1/settings/sign-in", nil)

	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "ask"}, nil)
	near.fails(401, "GET", "/api/v1/boards", nil)
}

func TestWithoutAnAccount(t *testing.T) {
	in := start(t)
	near, far := in.from(home), in.from(outside)
	setup := func(c *client) bool {
		var s struct{ CanSkip bool }
		c.ok("GET", "/api/v1/session", nil, &s)
		return s.CanSkip
	}
	if !setup(near) || setup(far) {
		t.Fatal("only the local network can skip the account")
	}
	rebound, made := in.from(home), in.from(home+", "+outside)
	rebound.host = "evil.example"
	elsewhere := in.from(home)
	elsewhere.head = map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://evil.example"}
	for _, c := range []*client{far, made, rebound, elsewhere, in.from("")} {
		c.fails(403, "POST", "/api/v1/setup/skip", nil)
	}
	near.ok("POST", "/api/v1/setup/skip", nil, nil)
	near.fails(409, "POST", "/api/v1/setup/skip", nil)
	far.fails(409, "POST", "/api/v1/setup", obj{"email": "eve@example.com", "password": password})

	// Everyone on the network is the owner, and nobody else gets in.
	phone := in.from("192.168.1.30")
	for _, c := range []*client{near, phone} {
		c.want("open", true)
	}
	var board thing
	near.ok("POST", "/api/v1/boards", obj{"name": "Home"}, &board)
	phone.ok("GET", "/api/v1/boards/"+board.ID, nil, nil)
	agent, id := in.agent(phone, "Script")
	agent.ok("GET", "/api/v1/boards", nil, nil)
	near.ok("DELETE", "/api/v1/agents/"+id, nil, nil)
	for _, c := range []*client{far, made, rebound, in.from("")} {
		c.want("signed-out", false)
		for path, method := range map[string]string{"/api/v1/boards": "GET", "/api/v1/agents": "GET", "/api/v1/settings/sign-in": "GET"} {
			c.fails(401, method, path, nil)
		}
		c.fails(401, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	}
	elsewhere.fails(403, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	for _, e := range []string{"", email} {
		far.fails(401, "POST", "/api/v1/session", obj{"email": e, "password": ""})
	}

	// Agents can still be approved.
	near.approve(ask(in, in.from(outside).register("http://localhost/callback"), nil), "Claude Code")

	// Nobody can lock everybody out.
	near.fails(422, "PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"})
	near.fails(422, "POST", "/api/v1/password", obj{"current": "", "password": password})
	near.want("open", true)

	near.fails(422, "PUT", "/api/v1/password", obj{"email": "nope", "password": password})
	near.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
	near.want("open", true)
	phone.want("open", false) // from now on, changing access needs signing in
	phone.fails(401, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	near.fails(409, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	far.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	far.ok("GET", "/api/v1/boards/"+board.ID, nil, nil)
	near.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)
	phone.want("signed-out", false)
}

// Setup says why a visit doesn't count as local, and that never lets anyone skip.
func TestSetupWithHiddenAddress(t *testing.T) {
	in := start(t)
	in.app.API.Network.Gateways = []netip.Addr{netip.MustParseAddr("172.30.0.1"), netip.MustParseAddr("fd4d:7c1e::1")}
	see := func(c *client) (s struct {
		CanSkip  bool
		NotLocal string
	}) {
		c.ok("GET", "/api/v1/session", nil, &s)
		return s
	}
	hidden := in.from("172.30.0.1")
	if s := see(hidden); s.CanSkip || s.NotLocal != "hidden" {
		t.Fatalf("hidden: %+v", s)
	}
	hidden.fails(403, "POST", "/api/v1/setup/skip", nil)
	if s := see(in.from("fd4d:7c1e::1")); s.CanSkip || s.NotLocal != "hidden" {
		t.Fatalf("hidden, with IPv6: %+v", s)
	}
	if s := see(in.from("fd4d:7c1e::20")); !s.CanSkip || s.NotLocal != "" {
		t.Fatalf("at home, with IPv6: %+v", s)
	}
	if s := see(in.from(home)); !s.CanSkip || s.NotLocal != "" {
		t.Fatalf("at home: %+v", s)
	}
	if s := see(in.from(outside)); s.CanSkip || s.NotLocal != "outside" {
		t.Fatalf("outside: %+v", s)
	}
	if s := see(in.from(home + ", " + outside)); s.CanSkip || s.NotLocal != "outside" {
		t.Fatalf("made up by the visitor: %+v", s)
	}
	if s := see(in.from("")); s.CanSkip || s.NotLocal != "proxy" {
		t.Fatalf("the proxy didn't say: %+v", s)
	}
	hidden.ok("POST", "/api/v1/setup", obj{"email": email, "password": password, "code": in.code()}, nil)
	if see(in.from("172.30.0.1")).NotLocal != "" {
		t.Fatal("only setup says so")
	}
}

// The owner can count visits that Docker hides as local. Nobody else gets in with that.
func TestHiddenVisitsAsLocal(t *testing.T) {
	const docker = "172.30.0.1"
	begin := func(t *testing.T) *install {
		in := start(t)
		in.app.API.Network.Gateways = []netip.Addr{netip.MustParseAddr(docker)}
		return in
	}
	yes, no := obj{"hiddenIsLocal": true}, obj{"hiddenIsLocal": false}
	// strangers are never let in: a public network, also with made-up addresses,
	// a name that points here, and a proxy that doesn't say.
	strangers := func(in *install) []*client {
		rebound := in.from(docker)
		rebound.host = "evil.example"
		return []*client{in.from(outside), in.from(docker + ", " + outside), in.from(home + ", " + outside), rebound, in.from("")}
	}
	elsewhere := func(in *install) *client {
		c := in.from(docker)
		c.head = map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://evil.example"}
		return c
	}

	t.Run("without an account", func(t *testing.T) {
		in := begin(t)
		hidden := in.from(docker)
		for _, body := range []any{nil, obj{}, no} {
			hidden.fails(403, "POST", "/api/v1/setup/skip", body) // it has to be asked for
		}
		for _, c := range append(strangers(in), elsewhere(in)) {
			c.fails(403, "POST", "/api/v1/setup/skip", yes)
		}
		hidden.fails(403, "POST", "/api/v1/setup/skip", yes)
		hidden.ok("POST", "/api/v1/setup/skip", obj{"hiddenIsLocal": true, "code": in.code()}, nil)
		hidden.want("open", true)
		in.from(home).want("open", true)
		for _, c := range strangers(in) {
			c.want("signed-out", false)
			c.fails(401, "GET", "/api/v1/boards", nil)
		}
		elsewhere(in).fails(403, "POST", "/api/v1/boards", obj{"name": "x"})
		// Turning it off could lock everybody out, until there is a way to sign in.
		hidden.fails(422, "PATCH", "/api/v1/settings/sign-in", no)
		hidden.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
		hidden.ok("PATCH", "/api/v1/settings/sign-in", no, nil)
		in.from(docker).want("signed-out", false)
		in.from(home).want("open", false)
	})

	t.Run("set up from the local network", func(t *testing.T) {
		in := begin(t)
		in.from(home).ok("POST", "/api/v1/setup/skip", nil, nil)
		in.from(docker).want("signed-out", false) // nobody chose it
		in.from(home).ok("PATCH", "/api/v1/settings/sign-in", yes, nil)
		in.from(docker).want("open", true)
	})

	t.Run("with an account", func(t *testing.T) {
		in := begin(t)
		owner, hidden := in.setUp(), in.from(docker)
		owner.ok("PATCH", "/api/v1/settings/sign-in", yes, nil)
		hidden.want("signed-out", false) // local, and that still has to sign in
		owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
		var s struct {
			LocalSignIn   string
			HiddenIsLocal bool
		}
		if owner.ok("GET", "/api/v1/settings/sign-in", nil, &s); s.LocalSignIn != "skip" || !s.HiddenIsLocal {
			t.Fatalf("one changed the other: %+v", s)
		}
		hidden.want("open", false)
		hidden.fails(401, "PATCH", "/api/v1/settings/sign-in", no)
		for _, c := range strangers(in) {
			c.want("signed-out", false)
		}
		owner.ok("PATCH", "/api/v1/settings/sign-in", no, nil)
		hidden.want("signed-out", false)
	})
}

// The command on the server helps when the network isn't recognised any more.
func TestResetWithoutAnAccount(t *testing.T) {
	in := start(t)
	in.from(home).ok("POST", "/api/v1/setup/skip", nil, nil)
	link, err := in.app.Access.NewResetLink(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	far := in.from(outside)
	far.fails(422, "POST", "/api/v1/password/reset", obj{"token": token, "password": password})
	far.fails(422, "POST", "/api/v1/password/reset", obj{"token": "nope", "email": email, "password": password})
	far.ok("POST", "/api/v1/password/reset", obj{"token": token, "email": email, "password": password}, nil)
	far.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	far.want("open", true)
}

func TestUnlistedProxy(t *testing.T) {
	in := start(t, func(c *config.Config) { c.TrustedProxies = nil })
	owner := in.setUp()
	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "skip"}, nil)
	in.from(home).fails(401, "GET", "/api/v1/boards", nil) // through a proxy nobody listed
	in.from("").ok("GET", "/api/v1/boards", nil, nil)      // straight from this computer
}

func TestAgents(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	claude, id := in.agent(owner, "Claude Code")
	owner.fails(409, "POST", "/api/v1/agents", map[string]any{"name": "claude code"})
	owner.fails(422, "POST", "/api/v1/agents", map[string]any{"name": " "})

	var b struct {
		Board struct{ ID string }
		Cards []struct{ ID string }
		Lists []struct{ ID string }
	}
	var made struct{ ID string }
	claude.ok("POST", "/api/v1/boards", map[string]any{"name": "Plans"}, &made)
	claude.ok("GET", "/api/v1/boards/"+made.ID, nil, &b)
	claude.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", map[string]any{"title": "Write it down"}, &made)
	var card struct {
		History []struct {
			Text  string
			Actor struct {
				Name      string
				Automated bool
			}
		}
	}
	owner.ok("GET", "/api/v1/cards/"+made.ID, nil, &card)
	if h := card.History[0]; h.Actor.Name != "Claude Code" || !h.Actor.Automated {
		t.Fatalf("history: %+v", h)
	}

	// Agents can't manage agents or sign-in.
	claude.fails(403, "GET", "/api/v1/agents", nil)
	claude.fails(403, "POST", "/api/v1/agents", map[string]any{"name": "Copy"})
	claude.fails(403, "PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "skip"})
	claude.fails(403, "POST", "/api/v1/password", map[string]any{"current": password, "password": password + "!"})

	var list []struct {
		KeyEnding    string
		LastActiveAt *time.Time
	}
	owner.ok("GET", "/api/v1/agents", nil, &list)
	if len(list) != 1 || !strings.HasSuffix(claude.key, list[0].KeyEnding) || len(list[0].KeyEnding) != 4 || list[0].LastActiveAt == nil {
		t.Fatalf("agents: %+v", list)
	}

	owner.ok("PATCH", "/api/v1/agents/"+id, map[string]any{"name": "Claude"}, nil)
	claude.ok("PATCH", "/api/v1/cards/"+made.ID, map[string]any{"title": "Write it all down"}, nil)
	owner.ok("GET", "/api/v1/cards/"+made.ID, nil, &card)
	if card.History[0].Actor.Name != "Claude" || card.History[1].Actor.Name != "Claude Code" {
		t.Fatalf("history: %+v", card.History)
	}

	// Disconnecting ends open streams too, at once.
	stream := claude.follow("")
	other, _ := in.agent(owner, "Backup script")
	owner.ok("DELETE", "/api/v1/agents/"+id, nil, nil)
	ends(t, stream)
	claude.fails(401, "GET", "/api/v1/boards", nil)
	other.ok("GET", "/api/v1/boards", nil, nil)
	owner.ok("GET", "/api/v1/cards/"+made.ID, nil, &card)
	if card.History[0].Actor.Name != "Claude" {
		t.Fatal("its past changes should stay")
	}

	// A new agent gets a color that's free, and its comments keep it. Backup
	// script got the second one, and the first is free again.
	codex, codexID := in.agent(owner, "Codex")
	var said struct {
		Author struct{ AgentID, Color string }
	}
	codex.ok("POST", "/api/v1/cards/"+made.ID+"/comments", map[string]any{"text": "Done"}, &said)
	if said.Author.Color != "blue" || said.Author.AgentID != codexID {
		t.Fatalf("author: %+v", said)
	}
	owner.ok("DELETE", "/api/v1/agents/"+codexID, nil, nil)
	var after struct {
		Comments []struct{ Author struct{ Color string } }
	}
	owner.ok("GET", "/api/v1/cards/"+made.ID, nil, &after)
	if after.Comments[0].Author.Color != "blue" {
		t.Fatalf("author: %+v", after)
	}
}

func TestPasswords(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	second := in.from(home)
	second.ok("POST", "/api/v1/session", map[string]any{"email": email, "password": password}, nil)
	owner.fails(422, "POST", "/api/v1/password", map[string]any{"current": "not this one", "password": "another good one"})
	owner.ok("POST", "/api/v1/password", map[string]any{"current": password, "password": "another good one"}, nil)
	owner.want("open", true)
	second.want("signed-out", false)

	link, err := in.app.Access.NewResetLink(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	c := in.from("198.51.100.9")
	c.fails(422, "POST", "/api/v1/password/reset", map[string]any{"token": "nope", "password": "a third password"})
	c.ok("POST", "/api/v1/password/reset", map[string]any{"token": token, "password": "a third password"}, nil)
	c.fails(422, "POST", "/api/v1/password/reset", map[string]any{"token": token, "password": "a fourth password"})
	owner.want("signed-out", false)
	c.ok("POST", "/api/v1/session", map[string]any{"email": email, "password": "a third password"}, nil)
	if msg := c.fails(422, "POST", "/api/v1/password/forgot", map[string]any{"email": email}); !strings.Contains(msg, "boardie reset-password") {
		t.Fatal(msg)
	}
}

func TestRequestLimit(t *testing.T) {
	in := start(t, func(c *config.Config) { c.RequestsLimit = 20 })
	owner := in.setUp()
	a, _ := in.agent(owner, "Busy")
	b, _ := in.agent(owner, "Quiet")
	limited := false
	for range 30 {
		status, h, _ := a.send("GET", "/api/v1/boards", nil)
		if status == http.StatusTooManyRequests {
			limited = h.Get("Retry-After") != ""
			break
		}
	}
	if !limited {
		t.Fatal("the limit did nothing")
	}
	b.ok("GET", "/api/v1/boards", nil, nil)
}

func TestReference(t *testing.T) {
	in := start(t)
	status, _, b := in.from(outside).send("GET", "/api", nil)
	if status != 200 || !strings.Contains(string(b), "/api/v1/cards/{id}/move") || regexp.MustCompile(`(src|@import)=?"?https?:`).Match(b) {
		t.Fatalf("the reference: %d", status)
	}
	in.from(outside).fails(404, "GET", "/api/v1/nothing", nil)
}

func TestAgentIDsInCapitals(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	_, id := in.agent(owner, "Script")
	ch := owner.follow("")
	at := "/api/v1/agents/" + strings.ToUpper(id)
	owner.ok("PATCH", at, obj{"name": "Robot"}, nil)
	next(t, ch)
	owner.ok("DELETE", at, nil, nil)
	if e := next(t, ch); !strings.Contains(e.data, id) {
		t.Fatal(e.data)
	}
	var left []thing
	if owner.ok("GET", "/api/v1/agents", nil, &left); len(left) != 0 {
		t.Fatal(left)
	}
}

func TestResetLinkExpires(t *testing.T) {
	in := start(t)
	in.setUp()
	hash, now := sha256.Sum256([]byte("old")), time.Now()
	if err := in.app.DB.AddResetLink(t.Context(), hash[:], now.Add(-time.Second), now.Add(-time.Hour)); err != nil {
		t.Fatal(err)
	}
	in.from(outside).fails(422, "POST", "/api/v1/password/reset", obj{"token": "old", "password": "another good one"})
}
