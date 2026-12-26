package app_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/config"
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
}

func start(t *testing.T, change ...func(*config.Config)) *install {
	t.Helper()
	var handler http.Handler
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { handler.ServeHTTP(w, r) }))
	c := config.Config{
		URL: "http://" + srv.Listener.Addr().String(), Database: dbtest.URL(t), Files: t.TempDir(), MaxUploadMB: 1, RequestsLimit: 100000,
		// Tests come from 127.0.0.1 and say where they come from with this header.
		TrustedProxies: []string{"127.0.0.1"},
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
	handler = a.Handler
	go a.Run(ctx)
	srv.Start()
	t.Cleanup(func() { a.Stop(); srv.Close(); cancel(); a.Close() })
	return &install{t: t, app: a, url: srv.URL}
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

// code is what the server's log shows until it is set up.
func (in *install) code() string {
	in.t.Helper()
	code, err := in.app.Access.SetupCode(in.t.Context())
	if err != nil {
		in.t.Fatal(err)
	}
	return code
}

// setUp creates the account and returns a signed-in browser.
func (in *install) setUp() *client {
	c := in.from(outside)
	c.ok("POST", "/api/v1/setup", map[string]any{"email": email, "password": password, "code": in.code()}, nil)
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
