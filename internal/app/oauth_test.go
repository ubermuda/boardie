package app_test

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/oauth"
)

// Every request needs a new one.
func fresh() string { return rand.Text() + rand.Text() }

func challenge(v string) string {
	sum := sha256.Sum256([]byte(v))
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

type tokens struct {
	Access  string `json:"access_token"`
	Refresh string `json:"refresh_token"`
	Expires int    `json:"expires_in"`
	Error   string `json:"error"`
	Why     string `json:"error_description"`
}

func (c *client) form(path string, v url.Values) (int, tokens) {
	c.in.t.Helper()
	req, _ := http.NewRequest("POST", c.in.url+path, strings.NewReader(v.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("X-Forwarded-For", c.from)
	res, err := c.http.Do(req)
	if err != nil {
		c.in.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	var t tokens
	json.Unmarshal(b, &t)
	return res.StatusCode, t
}

// register introduces an agent that listens on this computer.
func (c *client) register(redirects ...string) string {
	c.in.t.Helper()
	var v struct {
		ID string `json:"client_id"`
	}
	c.ok("POST", "/oauth/register", obj{"client_name": "Claude Code", "redirect_uris": redirects, "grant_types": []string{"authorization_code"}, "token_endpoint_auth_method": "client_secret_post"}, &v)
	return v.ID
}

func ask(in *install, client string, change obj) string {
	q := url.Values{
		"response_type": {"code"}, "client_id": {client}, "redirect_uri": {"http://localhost:4567/callback"}, "state": {"xyz"},
		"code_challenge": {challenge(fresh())}, "code_challenge_method": {"S256"}, "resource": {in.url + "/mcp"},
	}
	for k, v := range change {
		if q.Set(k, v.(string)); v == "" {
			q.Del(k)
		}
	}
	return "/oauth/authorize?" + q.Encode()
}

// approve goes through the page and returns what comes back to the agent. It
// refuses when there is no name. Names that are taken are tried first.
func (c *client) approve(at, name string, taken ...string) url.Values {
	c.in.t.Helper()
	status, h, b := c.send("GET", at, nil)
	to, _ := url.Parse(h.Get("Location"))
	if status != 303 || to.Path != "/approve" {
		c.in.t.Fatalf("authorize: %d %v %s", status, h, b)
	}
	var v struct{ Name, Site, URL string }
	c.ok("GET", "/api/v1/approvals/"+to.Query().Get("request"), nil, &v)
	if v.Name != "Claude Code" || v.Site != "an app on this computer" {
		c.in.t.Fatalf("%+v", v)
	}
	for _, n := range taken {
		if text := c.fails(409, "POST", "/api/v1/approvals/"+to.Query().Get("request"), obj{"approve": true, "name": n}); !strings.Contains(text, "name is taken") {
			c.in.t.Fatal(text)
		}
	}
	yes := name != ""
	c.ok("POST", "/api/v1/approvals/"+to.Query().Get("request"), obj{"approve": yes, "name": name}, &v)
	back, _ := url.Parse(v.URL)
	if back.Host != "localhost:4567" || back.Path != "/callback" || back.Query().Get("state") != "xyz" {
		c.in.t.Fatalf("back to %s", v.URL)
	}
	// A request is answered once.
	c.fails(404, "POST", "/api/v1/approvals/"+to.Query().Get("request"), obj{"approve": yes, "name": "Again"})
	return back.Query()
}

func TestApprovingAnAgent(t *testing.T) {
	in := start(t)
	owner, agent := in.setUp(), in.from(outside)

	var about struct {
		Resource string   `json:"resource"`
		Servers  []string `json:"authorization_servers"`
	}
	agent.ok("GET", "/.well-known/oauth-protected-resource/mcp", nil, &about)
	var server struct {
		Issuer, Token string
		Methods       []string `json:"code_challenge_methods_supported"`
	}
	agent.ok("GET", "/.well-known/oauth-authorization-server", nil, &server)
	if about.Resource != in.url+"/mcp" || about.Servers[0] != in.url || server.Issuer != in.url || server.Methods[0] != "S256" {
		t.Fatalf("%+v %+v", about, server)
	}

	id := agent.register("http://localhost/callback")
	if q := owner.approve(ask(in, id, nil), ""); q.Get("error") != "access_denied" || q.Get("code") != "" {
		t.Fatalf("refused: %v", q)
	}
	verifier := fresh()
	q := owner.approve(ask(in, id, obj{"scope": "whatever", "code_challenge": challenge(verifier)}), "Claude Code")
	if q.Get("iss") != in.url {
		t.Fatalf("no issuer in %v", q)
	}
	exchange := url.Values{
		"grant_type": {"authorization_code"}, "code": {q.Get("code")}, "client_id": {id}, "code_verifier": {verifier},
		"redirect_uri": {"http://localhost:4567/callback"}, "resource": {in.url + "/mcp"},
	}
	wrong := url.Values{}
	for k, v := range exchange {
		wrong[k] = v
	}
	wrong.Set("code_verifier", strings.Repeat("wrong", 12))
	if status, v := agent.form("/oauth/token", wrong); status != 400 || v.Access != "" {
		t.Fatalf("a wrong verifier got %d", status)
	}
	n := 1
	again := func() {
		n++
		verifier := fresh()
		exchange.Set("code", owner.approve(ask(in, id, obj{"code_challenge": challenge(verifier)}), fmt.Sprintf("Claude Code %d", n), "Claude Code", " claude  code").Get("code"))
		exchange.Set("code_verifier", verifier)
	}
	again()
	status, first := agent.form("/oauth/token", exchange)
	if status != 200 || first.Access == "" || first.Refresh == "" || first.Expires < 3500 {
		t.Fatalf("%d %+v", status, first)
	}

	// It works for MCP, under its name, and nowhere else.
	use := in.withKey(first.Access)
	m := use.mcp("2025-11-25")
	var b thing
	m.call("create_board", obj{"name": "Approved"}, &b)
	use.fails(401, "GET", "/api/v1/boards", nil)
	in.withKey(first.Refresh).fails(401, "POST", "/mcp", obj{})
	var agents []struct{ ID, Name, Kind string }
	owner.ok("GET", "/api/v1/agents", nil, &agents)
	if len(agents) != 2 || agents[1].Name != "Claude Code 2" || agents[1].Kind != "approved" {
		t.Fatalf("%+v", agents)
	}

	// Refreshing gives new tokens and ends the old ones.
	refresh := func(token string) (int, tokens) {
		return agent.form("/oauth/token", url.Values{"grant_type": {"refresh_token"}, "refresh_token": {token}, "client_id": {id}})
	}
	status, second := refresh(first.Refresh)
	if status != 200 || second.Refresh == "" || second.Refresh == first.Refresh {
		t.Fatalf("%d %+v", status, second)
	}
	use.fails(401, "POST", "/mcp", obj{})
	in.withKey(second.Access).mcp("2025-11-25").call("list_boards", obj{}, nil)

	// An old one used again may be stolen, so it ends the access of both.
	if status, _ := refresh(first.Refresh); status != 400 {
		t.Fatalf("used twice: %d", status)
	}
	in.withKey(second.Access).fails(401, "POST", "/mcp", obj{})

	again()
	if status, second = agent.form("/oauth/token", exchange); status != 200 {
		t.Fatalf("%d %+v", status, second)
	}
	// A code works once. A second use ends everything that came from it.
	if status, v := agent.form("/oauth/token", exchange); status != 400 || v.Error != "invalid_grant" {
		t.Fatalf("%d %+v", status, v)
	}
	in.withKey(second.Access).fails(401, "POST", "/mcp", obj{})
	if status, _ := refresh(second.Refresh); status != 400 {
		t.Fatalf("still refreshes: %d", status)
	}

	// Disconnecting ends access at once.
	again()
	_, last := agent.form("/oauth/token", exchange)
	use = in.withKey(last.Access)
	use.mcp("2026-07-28").call("list_boards", obj{}, nil)
	owner.ok("GET", "/api/v1/agents", nil, &agents)
	owner.ok("DELETE", "/api/v1/agents/"+agents[len(agents)-1].ID, nil, nil)
	use.fails(401, "POST", "/mcp", obj{})
	if status, _ := refresh(last.Refresh); status != 400 {
		t.Fatalf("still refreshes: %d", status)
	}
	in.app.DB.PruneOAuth(t.Context())
}

func TestRequestsThatCantBeApproved(t *testing.T) {
	in := start(t)
	owner, agent := in.setUp(), in.from(outside)
	for _, to := range []string{"javascript://x/%0aalert(1)", "data:text/html,x", "http://evil.example/callback", "file:///etc/passwd", "ms-msdt:///id", "search-ms://query=x", "/callback"} {
		if status, _, _ := agent.send("POST", "/oauth/register", obj{"client_name": "x", "redirect_uris": []string{to}}); status != 400 {
			t.Errorf("%s was accepted: %d", to, status)
		}
	}
	agent.register("cursor://anysphere.cursor-mcp/oauth/callback")
	id := agent.register("http://localhost/callback")
	// Never back to an address that wasn't registered.
	for name, change := range map[string]obj{
		"another site": {"redirect_uri": "https://evil.example/callback"}, "another path": {"redirect_uri": "http://localhost:4567/other"}, "unknown agent": {"client_id": "app_nope"},
	} {
		status, h, _ := owner.send("GET", ask(in, id, change), nil)
		to, _ := url.Parse(h.Get("Location"))
		if status != 303 || to.Path != "/approve" || to.Host != "" {
			t.Errorf("%s: %d %v", name, status, to)
			continue
		}
		owner.fails(404, "GET", "/api/v1/approvals/"+to.Query().Get("request"), nil)
	}
	for name, change := range map[string]obj{
		"for another app": {"resource": "https://other.example/mcp"}, "implicit": {"response_type": "token"},
	} {
		_, h, _ := owner.send("GET", ask(in, id, change), nil)
		if to := h.Get("Location"); !strings.HasPrefix(to, "http://localhost:4567/callback") || !strings.Contains(to, "error=") {
			t.Errorf("%s: %s", name, to)
		}
	}
	// Without a challenge, or a strong one.
	for _, change := range []obj{{"code_challenge": "", "code_challenge_method": ""}, {"code_challenge_method": "plain"}} {
		_, h, _ := owner.send("GET", ask(in, id, change), nil)
		to, _ := url.Parse(h.Get("Location"))
		if to.Path == "/approve" {
			owner.fails(422, "POST", "/api/v1/approvals/"+to.Query().Get("request"), obj{"approve": true, "name": "x"})
		} else if to.Query().Get("error") == "" {
			t.Errorf("%v: %v", change, to)
		}
	}
	// Only the signed-in person approves, not someone on the local network or another agent.
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
	_, h, _ := owner.send("GET", ask(in, id, nil), nil)
	_, request, _ := strings.Cut(h.Get("Location"), "=")
	other, _ := in.agent(owner, "Other")
	in.from(home).fails(401, "POST", "/api/v1/approvals/"+request, obj{"approve": true, "name": "x"})
	other.fails(403, "POST", "/api/v1/approvals/"+request, obj{"approve": true, "name": "x"})
	var agents []thing
	owner.ok("GET", "/api/v1/agents", nil, &agents)
	if len(agents) != 1 {
		t.Fatalf("%+v", agents)
	}
}

// What an agent sends before anyone approved it is kept only as far as it is needed.
func TestWhatIsKeptOfARequest(t *testing.T) {
	in := start(t)
	owner, db := in.setUp(), in.app.DB
	id := owner.register("http://localhost/callback")
	send := func(change obj) string {
		t.Helper()
		status, h, _ := owner.send("GET", ask(in, id, change), nil)
		_, request, ok := strings.Cut(h.Get("Location"), "/approve?request=")
		if status != 303 || !ok {
			t.Fatalf("%d %v", status, h)
		}
		return request
	}
	first := send(obj{"note": "Not used", "scope": "read", "response_mode": "query"})
	kept, err := db.Request(t.Context(), first)
	if err != nil || strings.Contains(kept, "note") {
		t.Fatalf("%q %v", kept, err)
	}
	var v struct{ ReadOnly bool }
	if owner.ok("GET", "/api/v1/approvals/"+first, nil, &v); !v.ReadOnly {
		t.Fatal("the scope is gone")
	}
	owner.ok("GET", "/api/v1/approvals/"+send(obj{"state": strings.Repeat("x", 7000)}), nil, nil)
	owner.fails(404, "GET", "/api/v1/approvals/"+send(obj{"state": strings.Repeat("x", 9000)}), nil)

	// Only the newest are kept. Agents that were approved always are.
	if err := db.ApproveClient(t.Context(), id); err != nil {
		t.Fatal(err)
	}
	early := owner.register("http://localhost/callback")
	at := time.Now()
	for i := range 5000 {
		soon := at.Add(time.Duration(i+1) * time.Second)
		if err := db.SaveRequest(t.Context(), fmt.Sprint("request ", i), "x=1", soon.Add(time.Hour)); err != nil {
			t.Fatal(err)
		}
		if err := db.SaveClient(t.Context(), fmt.Sprint("client ", i), []byte("{}"), soon); err != nil {
			t.Fatal(err)
		}
	}
	for id, want := range map[string]bool{first: false, "request 0": true, "request 4999": true} {
		if _, err := db.Request(t.Context(), id); (err == nil) != want {
			t.Errorf("request %s: %v", id, err)
		}
	}
	for id, want := range map[string]bool{id: true, early: false, "client 0": true, "client 4999": true} {
		if _, _, err := db.Client(t.Context(), id); (err == nil) != want {
			t.Errorf("client %s: %v", id, err)
		}
	}
}

// Agents such as Codex and Claude Code are known by a web address, and don't register.
func TestAgentsKnownByAnAddress(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	const id = "https://agent.example/client.json"
	redirects := []string{"http://localhost/callback"}
	// The first two are what the Zig server keeps, which has its own way.
	record, _ := json.Marshal(obj{"client_name": "Claude Code", "redirect_uris": redirects, "id": id, "expires_at": time.Now().Add(time.Hour), "fetched_at": time.Now(), "metadata": obj{
		"client_id": id, "client_name": "Claude Code", "redirect_uris": redirects, "application_type": "native",
		"token_endpoint_auth_method": "none", "grant_types": []string{"authorization_code", "refresh_token"}, "response_types": []string{"code"},
	}})
	if err := in.app.DB.SaveDocument(t.Context(), oauth.Document{ID: id, Domain: "agent.example", Record: record, Expires: time.Now().Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	if q := owner.approve(ask(in, id, nil), ""); q.Get("error") != "access_denied" {
		t.Errorf("refused: %v", q)
	}
	if q := owner.approve(ask(in, id, nil), "Claude Code"); q.Get("code") == "" {
		t.Errorf("approved: %v", q)
	}
	// Nobody has signed in yet, so errors stay here. A wrong address gets its own page.
	for _, x := range []struct {
		change obj
		start  string
	}{
		{obj{"resource": in.url + "/COMM"}, "/approve?wrong=address"},
		{obj{"resource": "https://other.example/mcp"}, "/approve?wrong=address"},
		{obj{"response_type": "token"}, "/approve?request="},
	} {
		if status, h, b := in.from(outside).send("GET", ask(in, id, x.change), nil); status != 303 || !strings.HasPrefix(h.Get("Location"), x.start) {
			t.Errorf("%v: %d %s %s", x.change, status, h.Get("Location"), b)
		}
	}
}
