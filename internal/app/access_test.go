package app_test

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

type session struct {
	State      string
	People     []who
	Person     who
	AskLocal   bool
	OIDCLinked bool
	NoPassword bool
	HadBoards  bool
	Known      *who
	Asks       []string
}

type who struct {
	ID, Name, Color, Picture            string
	Owner, Named, Locked, OIDC, Invited bool
	HasPassword, Trusted                bool
	Asked                               string
}

func (in *install) owner() core.ID {
	in.t.Helper()
	a, err := in.app.Access.Account(in.t.Context())
	if err != nil {
		in.t.Fatal(err)
	}
	return a.OwnerID
}

// pick says who a browser on the local network is.
func (c *client) pick(name string) *client {
	c.in.t.Helper()
	for _, p := range c.session().People {
		if p.Name == name {
			c.ok("POST", "/api/v1/people/"+p.ID+"/pick", nil, nil)
			return c
		}
	}
	c.in.t.Fatalf("there is no %s in %+v", name, c.session())
	return c
}

func (c *client) session() (s session) {
	c.in.t.Helper()
	c.ok("GET", "/api/v1/session", nil, &s)
	return s
}

func (c *client) want(state string) {
	c.in.t.Helper()
	if s := c.session(); s.State != state {
		c.in.t.Fatalf("session is %+v, want %s", s, state)
	}
}

func TestFirstRunAndSignIn(t *testing.T) {
	in := start(t)
	c := in.from(outside)
	c.want("setup")
	c.fails(422, "POST", "/api/v1/setup", map[string]any{"email": "nope", "password": password})
	c.fails(422, "POST", "/api/v1/setup", map[string]any{"email": email, "password": "short"})
	in.setUp().want("open")
	c.want("signed-out")
	// Only the first account is ever created.
	c.fails(409, "POST", "/api/v1/setup", map[string]any{"email": "eve@example.com", "password": password})
	c.fails(401, "POST", "/api/v1/session", map[string]any{"email": email, "password": "wrong password"})
	c.fails(401, "POST", "/api/v1/session", map[string]any{"email": "eve@example.com", "password": password})
	c.want("signed-out")
	c.ok("POST", "/api/v1/session", map[string]any{"email": "Sam@Example.com ", "password": password}, nil)
	c.want("open")
	c.ok("DELETE", "/api/v1/session", nil, nil)
	c.want("signed-out")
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
	owner.want("open")
	owner.ok("DELETE", "/api/v1/session", nil, nil)
	right, wrong := obj{"email": email, "password": password}, obj{"email": email, "password": "wrong password"}

	stranger := in.from("198.51.100.4")
	for range 10 {
		stranger.send("POST", "/api/v1/session", wrong)
	}
	stranger.fails(429, "POST", "/api/v1/session", right)
	owner.ok("POST", "/api/v1/session", right, nil)
	owner.want("open")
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
		"pick-person": true, "add-yourself": true, "get-invite": true, "join": true, "get-picture": true,
		"get-seats": true, "follow-seats": true, "decline-invite": true,
		"ask-for-seat": true, "join-waiting-list": true, "leave-waiting-list": true,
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
			path := strings.NewReplacer("{id}", id, "{person}", id).Replace(path)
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
	near.want("signed-out") // until the person chooses
	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "skip"}, nil)
	if owner.session().AskLocal {
		t.Fatal("it was chosen")
	}
	// There, people say who they are. The owner has a password, so that takes more.
	near.want("who")
	near.fails(401, "GET", "/api/v1/boards", nil)
	if s := near.session(); len(s.People) != 1 || !s.People[0].Locked || s.People[0].ID != string(in.owner()) {
		t.Fatalf("%+v", s)
	}
	near.fails(401, "POST", "/api/v1/people/"+string(in.owner())+"/pick", nil)
	near.fails(401, "POST", "/api/v1/people/"+string(in.owner())+"/pick", obj{"password": "wrong password"})
	near.ok("POST", "/api/v1/people", obj{"name": "Linda"}, nil)
	near.want("open")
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

	// What holds for everybody is for the owner.
	near.fails(403, "PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "ask"})
	near.fails(403, "GET", "/api/v1/updates", nil)
	near.fails(403, "POST", "/api/v1/invites", obj{"name": "Eve"})
	near.fails(403, "DELETE", "/api/v1/people/"+string(in.owner()), nil)

	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "ask"}, nil)
	near.fails(401, "GET", "/api/v1/boards", nil)
	near.want("signed-out")
	in.from(home).fails(401, "POST", "/api/v1/people", obj{"name": "Eve"})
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

	// Everyone on the network can say that they are the owner, and nobody else gets in.
	phone := in.from("192.168.1.30")
	phone.want("who")
	phone.pick("Owner")
	for _, c := range []*client{near, phone} {
		c.want("open")
	}
	var board thing
	near.ok("POST", "/api/v1/boards", obj{"name": "Home"}, &board)
	phone.ok("GET", "/api/v1/boards/"+board.ID, nil, nil)
	agent, id := in.agent(phone, "Script")
	agent.ok("GET", "/api/v1/boards", nil, nil)
	near.ok("DELETE", "/api/v1/agents/"+id, nil, nil)
	for _, c := range []*client{far, made, rebound, in.from("")} {
		c.want("signed-out")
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
	near.want("open")

	near.fails(422, "PUT", "/api/v1/password", obj{"email": "nope", "password": password})
	near.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
	near.want("open")
	phone.want("who") // somebody who only picked them is out
	phone.fails(401, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	near.fails(409, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password})
	far.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	far.ok("GET", "/api/v1/boards/"+board.ID, nil, nil)
	near.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)
	phone.want("signed-out")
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
	// The proxy is on another network of Docker's than this container.
	for _, addr := range []string{"172.17.0.1", "172.31.0.1", "192.168.65.1"} {
		if s := see(in.from(addr)); s.CanSkip || s.NotLocal != "hidden" {
			t.Fatalf("hidden from the proxy as %s: %+v", addr, s)
		}
	}
	// A router, a device, and another container.
	for _, addr := range []string{home, "192.168.1.1", "10.0.0.1", "172.16.0.1", "172.20.0.5"} {
		if s := see(in.from(addr)); !s.CanSkip || s.NotLocal != "" {
			t.Fatalf("at home, from %s: %+v", addr, s)
		}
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
	hidden.ok("POST", "/api/v1/setup", obj{"email": email, "password": password}, nil)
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
		hidden.ok("POST", "/api/v1/setup/skip", yes, nil)
		hidden.want("open")
		in.from(home).want("who")
		in.from(docker).want("who")
		for _, c := range strangers(in) {
			c.want("signed-out")
			c.fails(401, "GET", "/api/v1/boards", nil)
		}
		elsewhere(in).fails(403, "POST", "/api/v1/boards", obj{"name": "x"})
		// Turning it off could lock everybody out, until there is a way to sign in.
		hidden.fails(422, "PATCH", "/api/v1/settings/sign-in", no)
		hidden.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
		hidden.ok("PATCH", "/api/v1/settings/sign-in", no, nil)
		in.from(docker).want("signed-out")
		in.from(home).want("who")
	})

	t.Run("set up from the local network", func(t *testing.T) {
		in := begin(t)
		owner := in.from(home)
		owner.ok("POST", "/api/v1/setup/skip", nil, nil)
		in.from(docker).want("signed-out") // nobody chose it
		owner.ok("PATCH", "/api/v1/settings/sign-in", yes, nil)
		in.from(docker).want("who")
	})

	t.Run("with an account", func(t *testing.T) {
		in := begin(t)
		owner, hidden := in.setUp(), in.from(docker)
		owner.ok("PATCH", "/api/v1/settings/sign-in", yes, nil)
		hidden.want("signed-out") // local, and that still has to sign in
		owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
		var s struct {
			LocalSignIn   string
			HiddenIsLocal bool
		}
		if owner.ok("GET", "/api/v1/settings/sign-in", nil, &s); s.LocalSignIn != "skip" || !s.HiddenIsLocal {
			t.Fatalf("one changed the other: %+v", s)
		}
		hidden.want("who")
		hidden.ok("POST", "/api/v1/people", obj{"name": "Linda"}, nil)
		hidden.fails(403, "PATCH", "/api/v1/settings/sign-in", no)
		for _, c := range strangers(in) {
			c.want("signed-out")
		}
		owner.ok("PATCH", "/api/v1/settings/sign-in", no, nil)
		hidden.want("signed-out")
	})
}

// The page that asks for a name tells about the update only when there was one.
func TestFirstName(t *testing.T) {
	in := start(t)
	owner := in.from(home)
	owner.ok("POST", "/api/v1/setup/skip", nil, nil)
	for _, c := range []*client{owner, in.from(home)} {
		if c.session().HadBoards {
			t.Fatal("a new install had boards")
		}
	}
	// As after an update: boards, and an owner without a name.
	owner.ok("POST", "/api/v1/boards", obj{"name": "Garden"}, nil)
	for _, c := range []*client{owner, in.from(home)} {
		if !c.session().HadBoards {
			t.Fatal("an install from before had no boards")
		}
	}
	owner.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil)
	if owner.session().HadBoards || in.from(home).session().HadBoards {
		t.Fatal("it still asks for a name")
	}
}

// The command on the server helps when the network isn't recognised any more.
func TestResetWithoutAnAccount(t *testing.T) {
	in := start(t)
	in.from(home).ok("POST", "/api/v1/setup/skip", nil, nil)
	link, err := in.app.Access.NewResetLink(t.Context(), "")
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	far := in.from(outside)
	far.fails(422, "POST", "/api/v1/password/reset", obj{"token": token, "password": password})
	far.fails(422, "POST", "/api/v1/password/reset", obj{"token": "nope", "email": email, "password": password})
	far.ok("POST", "/api/v1/password/reset", obj{"token": token, "email": email, "password": password}, nil)
	far.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	far.want("open")
}

func TestUnlistedProxy(t *testing.T) {
	in := start(t, func(c *config.Config) { c.TrustedProxies = nil })
	owner := in.setUp()
	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "skip"}, nil)
	in.from(home).want("signed-out") // through a proxy nobody listed
	in.from("").want("who")          // straight from this computer
}

// Fuzz tests found these. PostgreSQL can't keep a zero byte in a text.
func TestNamesThatCantBeSaved(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	for _, c := range []struct {
		status       int
		method, path string
		body         obj
	}{
		{422, "POST", "/api/v1/agents", obj{"name": "a\x00b"}},
		{422, "PATCH", "/api/v1/me", obj{"name": "a\x00b"}},
		{400, "POST", "/oauth/register", obj{"client_name": "a\x00b", "redirect_uris": []string{"http://localhost/"}}},
	} {
		if text := owner.fails(c.status, c.method, c.path, c.body); !strings.Contains(text, "can’t be saved") {
			t.Error(c.path, text)
		}
	}
}

// Nor bytes that aren't UTF-8. What can't be there isn't found, instead of a problem of the server.
func TestLookingForWhatCantBeSaved(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	for _, at := range []string{"kb_\xd4\xd3.\xbe", "kb_a.b"} {
		in.withKey(at).fails(401, "GET", "/api/v1/boards", nil)
	}
	for _, v := range []url.Values{
		{"grant_type": {"refresh_token"}, "client_id": {"app_\x00"}, "refresh_token": {"a.\xff"}},
		{"grant_type": {"authorization_code"}, "client_id": {owner.register("http://localhost/")}, "code": {"a.\x00"}},
	} {
		if status, got := owner.form("/oauth/token", v); status != 400 && status != 401 {
			t.Errorf("%d %+v", status, got)
		}
	}
	if status, _, b := owner.send("POST", "/api/v1/session", obj{"email": "a\x00@example.com", "password": "long enough"}); status != 401 && status != 422 {
		t.Errorf("%d %s", status, b)
	}
}

// A request that breaks off isn't a problem of the server.
func TestRequestsThatBreakOff(t *testing.T) {
	in := start(t)
	in.setUp()
	conn, err := net.Dial("tcp", strings.TrimPrefix(in.url, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	fmt.Fprint(conn, "POST /api/v1/session HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\nnot a length\r\n")
	res, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != 400 {
		t.Fatal(res.Status)
	}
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
	owner.want("open")
	second.want("signed-out")

	link, err := in.app.Access.NewResetLink(t.Context(), "")
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	c := in.from("198.51.100.9")
	c.fails(422, "POST", "/api/v1/password/reset", map[string]any{"token": "nope", "password": "a third password"})
	c.ok("POST", "/api/v1/password/reset", map[string]any{"token": token, "password": "a third password"}, nil)
	c.fails(422, "POST", "/api/v1/password/reset", map[string]any{"token": token, "password": "a fourth password"})
	owner.want("signed-out")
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
	// Everything it asks for counts together.
	a.fails(429, "GET", "/api/v1/archive", nil)
	a.fails(429, "POST", "/api/v1/boards", obj{"title": "One more"})
	a.fails(429, "POST", "/mcp", obj{})
	b.ok("GET", "/api/v1/boards", nil, nil)
}

// More browsers or agents don't give a person more without an end.
func TestRequestLimitOfAPerson(t *testing.T) {
	in := start(t, func(c *config.Config) { c.RequestsLimit = 20 })
	owner := in.setUp()
	_, code := owner.invite("Linda")
	linda := in.from("198.51.100.7")
	linda.ok("POST", "/api/v1/invites/"+code+"/join", obj{"name": "Linda", "email": "linda@example.com", "password": password}, nil)
	answered := 0
	for i := range 6 {
		agent, _ := in.agent(owner, fmt.Sprint("Agent ", i))
		for range 19 {
			if status, _, _ := agent.send("GET", "/api/v1/boards", nil); status == http.StatusOK {
				answered++
			}
		}
		if answered < 19*(i+1) {
			break
		}
	}
	if answered < 60 || answered > 80 {
		t.Fatalf("%d requests were answered", answered)
	}
	linda.ok("GET", "/api/v1/boards", nil, nil)
}

// Many computers together can't guess either, and can't lock anybody out.
func TestGuessesFromEverywhere(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	wrong := obj{"email": strings.ToUpper(email), "password": "not the password"}
	for i := range 100 {
		in.from(fmt.Sprintf("198.51.100.%d", i+1)).fails(401, "POST", "/api/v1/session", wrong)
	}
	right := obj{"email": email, "password": password}
	in.from("203.0.113.1").fails(429, "POST", "/api/v1/session", right)
	owner.ok("DELETE", "/api/v1/session", nil, nil)
	owner.ok("POST", "/api/v1/session", right, nil)
	link, err := in.app.Access.NewResetLink(t.Context(), "")
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	in.from("203.0.113.2").ok("POST", "/api/v1/password/reset", obj{"token": token, "password": "a new password"}, nil)
	in.from("203.0.113.1").ok("POST", "/api/v1/session", obj{"email": email, "password": "a new password"}, nil)
}

// A link from before the first password can't replace it.
func TestFirstPasswordEndsResetLinks(t *testing.T) {
	in := start(t)
	near := in.from(home)
	near.ok("POST", "/api/v1/setup/skip", nil, nil)
	hash, now := sha256.Sum256([]byte("old")), time.Now()
	if err := in.app.DB.AddResetLink(t.Context(), in.owner(), hash[:], now.Add(time.Hour), now); err != nil {
		t.Fatal(err)
	}
	near.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
	in.from(outside).fails(422, "POST", "/api/v1/password/reset", obj{"token": "old", "password": "another good one"})
}

// Agents that ask to connect come one after another, not by the hundred.
func TestAskingToConnectIsSlow(t *testing.T) {
	in := start(t)
	in.setUp()
	far := in.from(outside)
	n := 0
	for ; n < 40; n++ {
		if status, _, _ := far.send("GET", "/oauth/authorize", nil); status == http.StatusTooManyRequests {
			break
		}
	}
	if n != 30 {
		t.Fatalf("%d requests were answered", n)
	}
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
	if err := in.app.DB.AddResetLink(t.Context(), in.owner(), hash[:], now.Add(-time.Second), now.Add(-time.Hour)); err != nil {
		t.Fatal(err)
	}
	in.from(outside).fails(422, "POST", "/api/v1/password/reset", obj{"token": "old", "password": "another good one"})
}
