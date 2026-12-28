package app_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database/dbtest"
)

const (
	email    = "sam@example.com"
	password = "correct horse battery"
)

// install is a running server on an empty database.
type install struct {
	t   *testing.T
	app *app.App
	url string
	// other is the server when it isn't the app.
	other *exec.Cmd
	// mails is what it sends, with several teams.
	mails <-chan string
}

func start(t *testing.T, change ...func(*config.Config)) *install {
	t.Helper()
	var handler http.Handler
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { handler.ServeHTTP(w, r) }))
	c := config.Config{
		URL: "http://" + srv.Listener.Addr().String(), Database: dbtest.URL(t), Files: t.TempDir(), MaxUploadMB: 1, RequestsLimit: 100000,
		// Tests come from 127.0.0.1 and say where they come from with this header.
		TrustedProxies: []string{"127.0.0.1"},
		LinkTitles:     "off", // tests don't ask other servers
	}
	for _, fn := range change {
		fn(&c)
	}
	if err := c.Finish(); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	a, err := app.New(ctx, c, "test")
	if err != nil {
		t.Fatal(err)
	}
	if program := os.Getenv("BOARDIE_TEST_SERVER"); program != "" {
		srv.Listener.Close()
		cancel()
		t.Cleanup(a.Close)
		return &install{t: t, app: a, url: "http://" + srv.Listener.Addr().String(), other: startOther(t, program, srv.Listener.Addr().String(), c)}
	}
	handler = a.Handler
	go a.Run(ctx)
	srv.Start()
	t.Cleanup(func() { a.Stop(); srv.Close(); cancel(); a.Close() })
	return &install{t: t, app: a, url: srv.URL}
}

// startOther runs another program as the server, on the database that the app made. The app
// itself only helps the test then, and answers nothing.
func startOther(t *testing.T, program, address string, c config.Config) *exec.Cmd {
	t.Helper()
	cmd := exec.Command(program)
	cmd.Env = environment(address, c)
	cmd.Stderr = t.Output()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
	for range 200 {
		if res, err := http.Get("http://" + address + "/healthz"); err == nil {
			res.Body.Close()
			return cmd
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatal("the server doesn't answer")
	return nil
}

// environment is the settings for another program.
func environment(address string, c config.Config) []string {
	env := append(os.Environ(),
		"BOARDIE_URL="+c.URL, "BOARDIE_DATABASE_URL="+c.Database, "BOARDIE_LISTEN="+address, "BOARDIE_FILES="+c.Files,
		fmt.Sprintf("BOARDIE_MAX_UPLOAD_MB=%d", c.MaxUploadMB), fmt.Sprintf("BOARDIE_REQUESTS_PER_MINUTE=%d", c.RequestsLimit),
		"BOARDIE_TRUSTED_PROXIES="+strings.Join(c.TrustedProxies, ","), fmt.Sprintf("BOARDIE_TEAMS=%t", c.Teams),
		fmt.Sprintf("BOARDIE_TEAM_FILES_MB=%d", c.TeamFilesMB), fmt.Sprintf("BOARDIE_TEAM_TEXT_MB=%d", c.TeamTextMB),
		fmt.Sprintf("BOARDIE_BOARD_PEOPLE=%d", c.BoardPeople), fmt.Sprintf("BOARDIE_BETA_INVITES_EACH=%d", c.BetaInvitesEach),
		"BOARDIE_LINK_TITLES="+c.LinkTitles, "BOARDIE_OIDC_ISSUER="+c.OIDC.Issuer, "BOARDIE_OIDC_CLIENT_ID="+c.OIDC.ClientID, "BOARDIE_OIDC_CLIENT_SECRET="+c.OIDC.ClientSecret,
		"BOARDIE_TERMS_URL="+c.Terms.URL, "BOARDIE_TERMS_PRIVACY_URL="+c.Terms.PrivacyURL, "BOARDIE_TERMS_VERSION="+c.Terms.Version,
	)
	if c.OIDC.Name != "" {
		env = append(env, "BOARDIE_OIDC_NAME="+c.OIDC.Name)
	}
	if c.SMTP.Host != "" {
		env = append(env, "BOARDIE_SMTP_HOST="+c.SMTP.Host, fmt.Sprintf("BOARDIE_SMTP_PORT=%d", c.SMTP.Port), "BOARDIE_SMTP_FROM="+c.SMTP.From)
	}
	if c.Releases != "" {
		env = append(env, "BOARDIE_RELEASES_URL="+c.Releases)
	}
	if c.Gravatar != "" {
		env = append(env, "BOARDIE_GRAVATAR_URL="+c.Gravatar)
	}
	return env
}

// command runs a command of the other program, and returns what it prints, from the link on if
// there is one. What it says when it fails is the error.
func (in *install) command(c config.Config, args ...string) (string, error) {
	cmd := exec.Command(os.Getenv("BOARDIE_TEST_SERVER"), args...)
	cmd.Env = environment(":0", c)
	var said bytes.Buffer
	cmd.Stderr = &said
	out, err := cmd.Output()
	if err != nil {
		return "", core.Invalid("%s", said.String())
	}
	return strings.TrimSpace(string(out[max(0, bytes.LastIndex(out, []byte("http"))):])), nil
}

// The program may be built with -Dtesting, which adds an address for what tests do inside the app.
func (in *install) inside(what string) bool {
	in.t.Helper()
	if in.other == nil {
		return false
	}
	res, err := http.Post(in.url+"/testing?"+what, "text/plain", nil)
	if err != nil || res.StatusCode != 204 {
		in.t.Fatal(what, res, err)
	}
	res.Body.Close()
	return true
}

func (in *install) gateways(all ...string) {
	in.app.API.Network.Gateways = nil
	for _, a := range all {
		in.app.API.Network.Gateways = append(in.app.API.Network.Gateways, netip.MustParseAddr(a))
	}
	in.inside("gateways=" + strings.Join(all, ","))
}

func (in *install) issuer(is string) {
	in.app.Access.Issuer = is
	in.inside("issuer=" + url.QueryEscape(is))
}

// newTerms replaces the version of the terms.
func (in *install) newTerms(version string) {
	in.app.Access.Terms.Version = version
	in.inside("terms=" + url.QueryEscape(version))
}

func (in *install) heartbeat(d time.Duration) {
	in.app.API.Heartbeat = d
	in.inside(fmt.Sprintf("heartbeat=%d", d.Milliseconds()))
}

func (in *install) sweep() error {
	if in.inside("sweep=1") {
		return nil
	}
	return in.app.Files.Sweep(in.t.Context())
}

// client is a browser, script or agent.
type client struct {
	in   *install
	http *http.Client
	from string // address it seems to come from
	key  string
	host string
	head map[string]string
}

const (
	home    = "192.168.1.20"
	outside = "203.0.113.7"
)

func (in *install) from(addr string) *client {
	jar, _ := cookiejar.New(nil)
	return &client{in: in, http: &http.Client{Jar: jar, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}, from: addr}
}

func (in *install) withKey(key string) *client {
	c := in.from(outside)
	c.key = key
	return c
}

// setUp creates the account and returns a signed-in browser.
func (in *install) setUp() *client {
	c := in.from(outside)
	c.ok("POST", "/api/v1/setup", map[string]any{"email": email, "password": password}, nil)
	return c
}

func (in *install) agent(owner *client, name string) (*client, string) {
	var v struct {
		Agent struct{ ID string }
		Key   string
	}
	owner.ok("POST", "/api/v1/agents", map[string]any{"name": name}, &v)
	return in.withKey(v.Key), v.Agent.ID
}

func (c *client) request(method, path string, body any) *http.Request {
	c.in.t.Helper()
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			c.in.t.Fatal(err)
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, c.in.url+path, r)
	if err != nil {
		c.in.t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if c.from != "" {
		req.Header.Set("X-Forwarded-For", c.from)
	}
	if c.key != "" {
		req.Header.Set("Authorization", "Bearer "+c.key)
	}
	if c.host != "" {
		req.Host = c.host
	}
	for k, v := range c.head {
		req.Header.Set(k, v)
	}
	return req
}

func (c *client) send(method, path string, body any) (int, http.Header, []byte) {
	c.in.t.Helper()
	res, err := c.http.Do(c.request(method, path, body))
	if err != nil {
		c.in.t.Fatal(err)
	}
	defer res.Body.Close()
	b, err := io.ReadAll(res.Body)
	if err != nil {
		c.in.t.Fatal(err)
	}
	return res.StatusCode, res.Header, b
}

func (c *client) ok(method, path string, body, into any) http.Header {
	c.in.t.Helper()
	status, h, b := c.send(method, path, body)
	if status >= 300 {
		c.in.t.Fatalf("%s %s: %d %s", method, path, status, b)
	}
	if into != nil {
		if err := json.Unmarshal(b, into); err != nil {
			c.in.t.Fatalf("%s %s: %v in %s", method, path, err, b)
		}
	}
	return h
}

func (c *client) fails(status int, method, path string, body any) string {
	c.in.t.Helper()
	got, _, b := c.send(method, path, body)
	if got != status {
		c.in.t.Fatalf("%s %s: got %d, want %d: %s", method, path, got, status, b)
	}
	return string(b)
}

type sent struct{ event, id, data string }

// follow opens the live stream. The channel closes when the server ends it.
func (c *client) follow(query string) <-chan sent {
	c.in.t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	c.in.t.Cleanup(cancel)
	res, err := c.http.Do(c.request("GET", "/api/v1/events"+query, nil).WithContext(ctx))
	if err != nil {
		c.in.t.Fatal(err)
	}
	if res.StatusCode != 200 {
		c.in.t.Fatalf("events: %s", res.Status)
	}
	ch := make(chan sent, 100)
	go func() {
		defer close(ch)
		defer res.Body.Close()
		var e sent
		lines := bufio.NewScanner(res.Body)
		lines.Buffer(nil, 1<<20)
		for lines.Scan() {
			k, v, _ := strings.Cut(lines.Text(), ": ")
			switch k {
			case "event":
				e.event = v
			case "id":
				e.id = v
			case "data":
				e.data = v
			case "":
				if e.event != "ping" {
					ch <- e
				}
				e = sent{}
			}
		}
	}()
	return ch
}

func next(t *testing.T, ch <-chan sent) sent {
	t.Helper()
	select {
	case e, ok := <-ch:
		if !ok {
			t.Fatal("the stream ended")
		}
		return e
	case <-time.After(5 * time.Second):
		t.Fatal("no event arrived")
	}
	return sent{}
}
