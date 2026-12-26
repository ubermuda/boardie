package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

type client struct {
	http         *http.Client
	url, version string
	bearer       string
}

func httpClient() *http.Client {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.ResponseHeaderTimeout = time.Minute
	return &http.Client{Transport: t}
}

// connect finds out where to call and with what. A saved sign-in is only ever
// sent to the address it is for.
func (a *app) connect(ctx context.Context) (*client, error) {
	if a.api != nil {
		return a.api, nil
	}
	s, err := load()
	if err != nil {
		return nil, err
	}
	if v := os.Getenv("BOARDIE_URL"); v != "" {
		if v, err = address(v); err != nil {
			return nil, err
		}
		if v != s.URL {
			s = saved{URL: v}
		}
	}
	c := &client{http: httpClient(), version: a.version}
	if key := os.Getenv("BOARDIE_KEY"); key != "" {
		s.Key, s.Token = strings.TrimSpace(key), nil
	}
	if s.URL == "" {
		return nil, fail(exitSignIn, "Sign in first, with the address of your Boardie. For example: boardie login https://boardie.example.com")
	}
	if s, err = fresh(ctx, s, c.http); err != nil {
		return nil, err
	}
	c.url, c.bearer = s.URL, s.Key
	if s.Token != nil {
		c.bearer = s.Token.AccessToken
	}
	if c.bearer == "" {
		return nil, fail(exitSignIn, "You are not signed in to %s. Sign in with: boardie login %s", s.URL, s.URL)
	}
	a.api = c
	return c, nil
}

// me returns the person that the sign-in belongs to.
func (a *app) me(ctx context.Context) (core.ID, error) {
	s, err := call[struct {
		Person struct {
			ID core.ID `json:"id"`
		} `json:"person"`
	}](ctx, a, "GET", "/session", nil)
	return s.v.Person.ID, err
}

// send makes one call and turns refusals into errors.
func (c *client) send(ctx context.Context, method, path string, body io.Reader, kind string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, c.url+path, body)
	if err != nil {
		return nil, err
	}
	if c.bearer != "" {
		req.Header.Set("Authorization", "Bearer "+c.bearer)
	}
	req.Header.Set("User-Agent", "boardie-cli/"+strings.Fields(c.version)[0])
	if kind != "" {
		req.Header.Set("Content-Type", kind)
	}
	res, err := c.http.Do(req)
	if err != nil {
		var u *url.Error
		if errors.As(err, &u) {
			err = u.Err
		}
		return nil, fail(exitFailed, "%s can't be reached: %v", c.url, err)
	}
	if res.StatusCode < 300 {
		return res, nil
	}
	defer res.Body.Close()
	return nil, refusal(res, c.url)
}

func refusal(res *http.Response, at string) error {
	var e struct {
		Detail string `json:"detail"`
		Errors []struct {
			Message  string `json:"message"`
			Location string `json:"location"`
		} `json:"errors"`
	}
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if json.Unmarshal(b, &e) != nil || e.Detail == "" {
		return fail(exitFailed, "%s answered %s. Is that the address of your Boardie?", at, res.Status)
	}
	for _, d := range e.Errors {
		e.Detail += "\n  " + strings.TrimPrefix(d.Location, "body.") + ": " + d.Message
	}
	switch res.StatusCode {
	case http.StatusUnauthorized:
		return fail(exitSignIn, "%s\nSign in with: boardie login %s", e.Detail, at)
	case http.StatusNotFound:
		return fail(exitNotFound, "%s", e.Detail)
	}
	return fail(exitFailed, "%s", e.Detail)
}

// answer is what the API said, kept as it came for --json.
type answer[T any] struct {
	raw json.RawMessage
	v   T
}

func (a answer[T]) MarshalJSON() ([]byte, error) { return a.raw, nil }

type obj map[string]any

// call sends JSON and reads the answer, if there is one.
func call[T any](ctx context.Context, a *app, method, path string, body any) (answer[T], error) {
	var out answer[T]
	c, err := a.connect(ctx)
	if err != nil {
		return out, err
	}
	var r io.Reader
	kind := ""
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return out, err
		}
		r, kind = bytes.NewReader(b), "application/json"
	}
	res, err := c.send(ctx, method, "/api/v1"+path, r, kind)
	if err != nil {
		return out, err
	}
	return read[T](c, res)
}

func read[T any](c *client, res *http.Response) (answer[T], error) {
	var out answer[T]
	defer res.Body.Close()
	if res.StatusCode == http.StatusNoContent {
		return out, nil
	}
	b, err := io.ReadAll(res.Body)
	if err != nil {
		return out, fail(exitFailed, "The answer from %s stopped halfway: %v", c.url, err)
	}
	if json.Unmarshal(b, &out.v) != nil {
		return out, fail(exitFailed, "%s didn't answer like Boardie does. Check the address.", c.url)
	}
	out.raw = b
	return out, nil
}

// do is call for what answers with nothing.
func do(ctx context.Context, a *app, method, path string) error {
	_, err := call[struct{}](ctx, a, method, path, nil)
	return err
}
