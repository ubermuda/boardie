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
	p.url = srv.URL
	return p
}

// visit goes to the provider and back, and returns where the browser ends up.
func (p *provider) visit(c *client, link bool) string {
	c.in.t.Helper()
	var v struct{ URL string }
	c.ok("POST", "/api/v1/oidc/start", obj{"link": link}, &v)
	u, _ := url.Parse(v.URL)
	q := u.Query()
	p.nonce, p.challenge = q.Get("nonce"), q.Get("code_challenge")
	if q.Get("redirect_uri") != c.in.url+"/auth/oidc/callback" || q.Get("code_challenge_method") != "S256" {
		c.in.t.Fatal(v.URL)
	}
	_, h, _ := c.send("GET", "/auth/oidc/callback?code=the-code&state="+q.Get("state"), nil)
	return h.Get("Location")
}

func TestOpenIDConnect(t *testing.T) {
	p := startProvider(t)
	in := start(t, func(c *config.Config) {
		c.OIDC = config.OIDC{Issuer: p.url, ClientID: "boardie", ClientSecret: "s", Name: "Home login"}
	})
	owner := in.setUp()

	// It has to be linked first, by someone who is signed in.
	if to := p.visit(in.from(outside), false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
	in.from(outside).fails(401, "POST", "/api/v1/oidc/start", obj{"link": true})
	if to := p.visit(owner, true); to != "/settings/sign-in" {
		t.Fatal(to)
	}
	c := in.from(outside)
	if to := p.visit(c, false); to != "/" {
		t.Fatal(to)
	}
	c.want("open", true)

	// Nobody else gets in, nor does a wrong answer.
	p.subject = "someone else"
	c = in.from(outside)
	if to := p.visit(c, false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
	c.want("signed-out", false)
	p.subject = "sam"
	for _, claim := range []string{"nonce", "aud", "iss"} {
		p.wrong = claim
		c = in.from(outside)
		if to := p.visit(c, false); to != "/sign-in?oidc=failed" {
			t.Fatalf("with a wrong %s: %s", claim, to)
		}
		c.want("signed-out", false)
	}
	p.wrong = ""
	c = in.from(outside)
	if _, h, _ := c.send("GET", "/auth/oidc/callback?code=the-code&state=made-up", nil); h.Get("Location") != "/sign-in?oidc=failed" {
		t.Fatal(h.Get("Location"))
	}
	c.want("signed-out", false)

	owner.ok("DELETE", "/api/v1/oidc", nil, nil)
	if to := p.visit(in.from(outside), false); to != "/sign-in?oidc=not-linked" {
		t.Fatal(to)
	}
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
	var m string
	select {
	case m = <-mails:
	case <-time.After(5 * time.Second):
		t.Fatal("no email came")
	}
	m = strings.NewReplacer("=\r\n", "", "=3D", "=").Replace(m)
	token := regexp.MustCompile(regexp.QuoteMeta(in.url) + `\S*#(\S+)`).FindStringSubmatch(m)
	if !strings.Contains(m, "<"+email+">") || token == nil {
		t.Fatal(m)
	}
	c.ok("POST", "/api/v1/password/reset", obj{"token": token[1], "password": "a brand new one"}, nil)
	in.from(outside).ok("POST", "/api/v1/session", obj{"email": email, "password": "a brand new one"}, nil)
	select {
	case m := <-mails:
		t.Fatalf("another email: %s", m)
	case <-time.After(100 * time.Millisecond):
	}
}
