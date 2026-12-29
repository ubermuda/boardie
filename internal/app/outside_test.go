package app_test

import (
	"bufio"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/go-jose/go-jose/v4"

	"github.com/ubermuda/boardie/internal/config"
)

// provider is a small OpenID Connect provider, in place of Authentik and such.
type provider struct {
	url       string
	subject   string // who is signed in there
	wrong     string // a claim to get wrong
	challenge string
	nonce     string
	invite    string // to come in with
	terms     string // that they agree to
	during    func() // happens while the server waits for its answer
	stop      func()
}

func (p *provider) set(c *config.Config) {
	c.OIDC = config.OIDC{Issuer: p.url, ClientID: "boardie", ClientSecret: "s", Name: "Home login"}
}

func startProvider(t *testing.T) *provider {
	p := &provider{subject: "sam"}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: jose.JSONWebKey{Key: key, KeyID: "k"}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	reply := func(w http.ResponseWriter, v any) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(v)
	}
	mux.HandleFunc("/.well-known/openid-configuration", func(w http.ResponseWriter, r *http.Request) {
		reply(w, obj{"issuer": p.url, "authorization_endpoint": p.url + "/authorize", "token_endpoint": p.url + "/token", "jwks_uri": p.url + "/keys", "id_token_signing_alg_values_supported": []string{"RS256"}})
	})
	mux.HandleFunc("/keys", func(w http.ResponseWriter, r *http.Request) {
		reply(w, jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: key.Public(), KeyID: "k", Algorithm: "RS256", Use: "sig"}}})
	})
	mux.HandleFunc("/token", func(w http.ResponseWriter, r *http.Request) {
		sum := sha256.Sum256([]byte(r.FormValue("code_verifier")))
		if r.FormValue("code") != "the-code" || base64.RawURLEncoding.EncodeToString(sum[:]) != p.challenge {
			http.Error(w, "no", http.StatusBadRequest)
			return
		}
		if p.during != nil {
			p.during()
		}
		claims := obj{"iss": p.url, "sub": p.subject, "aud": "boardie", "nonce": p.nonce, "iat": time.Now().Unix(), "exp": time.Now().Add(time.Minute).Unix()}
		if p.wrong != "" {
			claims[p.wrong] = "wrong"
		}
		b, _ := json.Marshal(claims)
		s, _ := signer.Sign(b)
		raw, _ := s.CompactSerialize()
		reply(w, obj{"access_token": "x", "token_type": "Bearer", "id_token": raw})
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	p.url, p.stop = srv.URL, srv.Close
	return p
}

// visit goes to the provider and back, and returns where the browser ends up.
func (p *provider) visit(c *client, link bool) string { return p.visitThen(c, link, "") }

func (p *provider) visitThen(c *client, link bool, next string) string {
	c.in.t.Helper()
	return p.back(c, p.start(c, link, next))
}

// start returns the state to come back with.
func (p *provider) start(c *client, link bool, next string) string {
	c.in.t.Helper()
	var v struct{ URL string }
	c.ok("POST", "/api/v1/oidc/start", obj{"link": link, "next": next, "invite": p.invite, "terms": p.terms}, &v)
	u, _ := url.Parse(v.URL)
	q := u.Query()
	p.nonce, p.challenge = q.Get("nonce"), q.Get("code_challenge")
	if q.Get("redirect_uri") != c.in.url+"/auth/oidc/callback" || q.Get("code_challenge_method") != "S256" {
		c.in.t.Fatal(v.URL)
	}
	return q.Get("state")
}

func (p *provider) back(c *client, state string) string {
	c.in.t.Helper()
	_, h, _ := c.send("GET", "/auth/oidc/callback?code=the-code&state="+state, nil)
	return h.Get("Location")
}

// Anybody can start signing in, so what is kept for that doesn't stay as long as a session.
func TestUnfinishedOpenIDConnect(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set)
	owner := in.setUp()
	left := func() (d []time.Duration) {
		tx, err := in.app.DB.Dump(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		defer tx.Rollback()
		rows, err := tx.QueryContext(t.Context(), "SELECT expires FROM sessions ORDER BY expires")
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		for rows.Next() {
			var at time.Time
			if err := rows.Scan(&at); err != nil {
				t.Fatal(err)
			}
			d = append(d, time.Until(at))
		}
		return d
	}
	p.start(in.from(outside), false, "")
	if d := left(); len(d) != 2 || d[0] > time.Hour || d[1] < 100*24*time.Hour {
		t.Fatal(d)
	}
	// Whoever is signed in stays signed in, also after coming back.
	p.visit(owner, true)
	c := in.from(outside)
	p.visit(c, false)
	c.want("open")
	if d := left(); len(d) != 3 || d[1] < 100*24*time.Hour {
		t.Fatal(d)
	}
}

const connected = "/settings/you?oidc=connected"

func TestOpenIDConnect(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set)
	owner := in.setUp()

	// It has to be linked first, by someone who is signed in.
	if to := p.visit(in.from(outside), false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
	in.from(outside).fails(401, "POST", "/api/v1/oidc/start", obj{"link": true})
	if to := p.visit(owner, true); to != connected {
		t.Fatal(to)
	}
	c := in.from(outside)
	if to := p.visit(c, false); to != "/" {
		t.Fatal(to)
	}
	c.want("open")

	// Nobody else gets in, nor does a wrong answer.
	p.subject = "someone else"
	c = in.from(outside)
	if to := p.visit(c, false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
	c.want("signed-out")
	p.subject = "sam"
	for _, claim := range []string{"nonce", "aud", "iss"} {
		p.wrong = claim
		c = in.from(outside)
		if to := p.visit(c, false); to != "/sign-in?oidc=failed" {
			t.Fatalf("with a wrong %s: %s", claim, to)
		}
		c.want("signed-out")
	}
	if to := p.visitThen(c, false, "/b/HOME-2?x=1"); to != "/sign-in?oidc=failed&next=%2Fb%2FHOME-2%3Fx%3D1" {
		t.Fatal(to) // for another try
	}
	if to := p.visitThen(c, false, "//evil.example"); to != "/sign-in?oidc=failed" {
		t.Fatal(to)
	}
	p.wrong = ""
	c = in.from(outside)
	if _, h, _ := c.send("GET", "/auth/oidc/callback?code=the-code&state=made-up", nil); h.Get("Location") != "/sign-in?oidc=failed" {
		t.Fatal(h.Get("Location"))
	}
	c.want("signed-out")

	// Disconnecting signs out the others, and this browser stays.
	other := in.from(outside)
	p.visit(other, false)
	other.want("open")
	if !other.session().OIDCLinked {
		t.Fatal("it is linked")
	}
	owner.ok("DELETE", "/api/v1/oidc", nil, nil)
	owner.want("open")
	other.want("signed-out")
	if owner.session().OIDCLinked {
		t.Fatal("it is not linked any more")
	}
	if to := p.visit(in.from(outside), false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
}

// With the setting to skip it, signing in on the local network still works.
func TestOpenIDConnectNearby(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set)
	owner := in.setUp()
	p.visit(owner, true)
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
	near := in.from(home)
	near.want("who")
	if who := near.session().People[0]; !who.Locked || who.OIDC { // there is a password too
		t.Fatalf("%+v", who)
	}
	for next, want := range map[string]string{"": "/", "/settings/sign-in": "/settings/sign-in", "//evil.example": "/", "/\\evil.example": "/", "/\t/evil.example": "/", "https://evil.example": "/"} {
		if to := p.visitThen(near, false, next); to != want {
			t.Fatalf("after signing in for %q: %s", next, to)
		}
	}
	near.want("open")
	near.ok("GET", "/api/v1/settings/sign-in", nil, nil)
}

func TestOpenIDConnectWithoutAPassword(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set)
	near, phone, far := in.from(home), in.from("192.168.1.30"), in.from(outside)
	near.ok("POST", "/api/v1/setup/skip", nil, nil)
	if s := far.session(); s.OIDCLinked || !s.NoPassword {
		t.Fatalf("session: %+v", s)
	}

	// Whoever connects it stays in. From then on, the others have to sign in for the settings.
	if to := p.visit(near, true); to != connected {
		t.Fatal(to)
	}
	near.want("open")
	near.ok("GET", "/api/v1/settings/sign-in", nil, nil)
	phone.want("who")
	phone.fails(401, "GET", "/api/v1/settings/sign-in", nil)
	phone.fails(401, "POST", "/api/v1/oidc/start", obj{"link": true})
	if to := p.visit(far, false); to != "/" || !far.session().OIDCLinked {
		t.Fatal(to)
	}
	far.want("open")

	// When the local network has to sign in too, disconnecting would lock everybody out.
	far.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)
	far.fails(422, "DELETE", "/api/v1/oidc", nil)
	far.want("open")
	far.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)

	// Disconnecting closes it again to everywhere else, also for who does it.
	far.ok("DELETE", "/api/v1/oidc", nil, nil)
	far.want("signed-out")
	far.fails(401, "GET", "/api/v1/boards", nil)
	phone.pick("Owner").want("open")
}

func TestAnotherProvider(t *testing.T) {
	p, q := startProvider(t), startProvider(t)
	var database string
	in := start(t, p.set, func(c *config.Config) { database = c.Database })
	owner := in.setUp()
	p.visit(owner, true)

	in = start(t, q.set, func(c *config.Config) { c.Database = database })
	owner = in.from(outside)
	if owner.session().OIDCLinked {
		t.Fatal("it is linked to the other one")
	}
	if to := q.visit(owner, false); to != "/sign-in?oidc=not-linked" { // with the same subject
		t.Fatal(to)
	}
	owner.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	var s struct{ OIDCLinked bool }
	if owner.ok("GET", "/api/v1/settings/sign-in", nil, &s); s.OIDCLinked {
		t.Fatal("settings say that it is connected")
	}
	if to := q.visit(owner, true); to != connected {
		t.Fatal(to)
	}
	if owner.ok("GET", "/api/v1/settings/sign-in", nil, &s); !s.OIDCLinked {
		t.Fatal("settings say that it isn't connected")
	}
}

func TestProviderProblems(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set, func(c *config.Config) { c.OIDC.Issuer += "/" })
	c := in.from(outside)
	says := func(c *client, want string) {
		t.Helper()
		if status, _, b := c.send("POST", "/api/v1/oidc/start", obj{}); status != 422 || !strings.Contains(string(b), want) {
			t.Fatalf("%d %s", status, b)
		}
	}
	says(c, "isn’t exactly the one")

	// It is noticed when the provider goes away later.
	in = start(t, p.set)
	c = in.from(outside)
	c.ok("POST", "/api/v1/oidc/start", obj{}, nil)
	p.stop()
	says(c, "doesn’t answer")

	// Every try asks the provider, so nobody can make many.
	for range 30 {
		c.send("POST", "/api/v1/oidc/start", obj{})
	}
	c.fails(429, "POST", "/api/v1/oidc/start", obj{})
}

// mailbox is a small mail server. It returns its port and what it receives.
func mailbox(t *testing.T) (int, <-chan string) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	got := make(chan string, 5)
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			r := bufio.NewReader(conn)
			fmt.Fprint(conn, "220 test\r\n")
			for {
				line, err := r.ReadString('\n')
				if err != nil {
					break
				}
				switch cmd := strings.ToUpper(strings.TrimSpace(line)); {
				case strings.HasPrefix(cmd, "DATA"):
					fmt.Fprint(conn, "354 go on\r\n")
					var b strings.Builder
					for line != ".\r\n" && err == nil {
						line, err = r.ReadString('\n')
						b.WriteString(line)
					}
					got <- b.String()
					fmt.Fprint(conn, "250 ok\r\n")
				case strings.HasPrefix(cmd, "QUIT"):
					fmt.Fprint(conn, "221 bye\r\n")
				default:
					fmt.Fprint(conn, "250 ok\r\n")
				}
			}
			conn.Close()
		}
	}()
	return l.Addr().(*net.TCPAddr).Port, got
}

// nextMail waits for an email.
func nextMail(t *testing.T, mails <-chan string) string {
	t.Helper()
	select {
	case m := <-mails:
		return strings.NewReplacer("=\r\n..", ".", "=\r\n", "", "=3D", "=", "=2E", ".").Replace(m) // two dots at the start of a line are one
	case <-time.After(5 * time.Second):
		t.Fatal("no email came")
	}
	return ""
}

func TestForgottenPassword(t *testing.T) {
	port, mails := mailbox(t)
	in := start(t, func(c *config.Config) {
		c.SMTP = config.SMTP{Host: "127.0.0.1", Port: port, From: "Boardie <boardie@example.com>"}
	})
	in.setUp()
	c := in.from(outside)
	// The answer is the same for an address that has no account.
	c.ok("POST", "/api/v1/password/forgot", obj{"email": "nobody@example.com"}, nil)
	c.ok("POST", "/api/v1/password/forgot", obj{"email": email}, nil)
	m := nextMail(t, mails)
	token := regexp.MustCompile(regexp.QuoteMeta(in.url) + `\S*#(\S+)`).FindStringSubmatch(m)
	if !strings.Contains(m, "<"+email+">") || token == nil {
		t.Fatal(m)
	}
	// Asking again sends nothing for a while, and the link in the email keeps working. So it
	// does when another one is made on the server.
	c.ok("POST", "/api/v1/password/forgot", obj{"email": email}, nil)
	link, err := in.app.Access.NewResetLink(t.Context(), "")
	if err != nil {
		t.Fatal(err)
	}
	c.ok("POST", "/api/v1/password/reset", obj{"token": token[1], "password": "a brand new one"}, nil)
	// Using one ends them all.
	_, other, _ := strings.Cut(link, "#")
	for _, used := range []string{token[1], other} {
		c.fails(422, "POST", "/api/v1/password/reset", obj{"token": used, "password": "one more password"})
	}
	in.from(outside).ok("POST", "/api/v1/session", obj{"email": email, "password": "a brand new one"}, nil)
	select {
	case m := <-mails:
		t.Fatalf("another email: %s", m)
	case <-time.After(100 * time.Millisecond):
	}
}
