// Package gravatar gets the picture that somebody keeps at Gravatar for their email
// address. It only asks when a person wants that, and browsers never do it themselves.
package gravatar

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

const largest = 5 << 20

type Service struct {
	url  string
	http *http.Client
}

// New takes the address that the hash of an email address goes behind.
func New(url string) *Service {
	return &Service{url: strings.TrimSuffix(url, "/") + "/", http: &http.Client{Timeout: 10 * time.Second, CheckRedirect: near}}
}

// near only follows to the same place, so that nobody can point the server somewhere else.
func near(req *http.Request, via []*http.Request) error {
	first := via[0].URL
	if len(via) > 3 || req.URL.Scheme != first.Scheme || req.URL.Host != first.Host && !strings.HasSuffix(req.URL.Host, "."+first.Host) {
		return errors.New("redirected too far")
	}
	return nil
}

// Picture returns the file for an email address, which leaves the server only as a hash.
// The caller checks that it is a picture.
func (s *Service) Picture(ctx context.Context, email string) (*bytes.Reader, error) {
	silent := core.Unavailable("Gravatar can’t be reached. Check the server’s internet connection, or try again later.")
	// Without d=404 it makes up a picture. Any rating will do, since it is their own.
	at := fmt.Sprintf("%s%x?s=512&d=404&r=x", s.url, sha256.Sum256([]byte(strings.ToLower(strings.TrimSpace(email)))))
	req, err := http.NewRequestWithContext(ctx, "GET", at, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "boardie")
	res, err := s.http.Do(req)
	if err != nil {
		return nil, silent
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound:
		return nil, core.Invalid("Gravatar has no picture for %s.", email)
	default:
		return nil, core.Unavailable("Gravatar gave no useful answer. Try again later.")
	}
	b, err := io.ReadAll(io.LimitReader(res.Body, largest+1))
	if err != nil {
		return nil, silent
	}
	if len(b) > largest {
		return nil, core.Invalid("That Gravatar is too large.")
	}
	return bytes.NewReader(b), nil
}
