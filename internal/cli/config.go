package cli

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/gofrs/flock"
	"golang.org/x/oauth2"
)

// saved is what "boardie login" keeps, readable only by the user.
type saved struct {
	URL      string        `json:"url"`
	Key      string        `json:"key,omitempty"`
	ClientID string        `json:"clientId,omitempty"`
	Token    *oauth2.Token `json:"token,omitempty"`
}

func configPath() (string, error) {
	dir := os.Getenv("XDG_CONFIG_HOME")
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		dir = filepath.Join(home, ".config")
	}
	return filepath.Join(dir, "boardie", "login.json"), nil
}

func load() (saved, error) {
	var s saved
	p, err := configPath()
	if err != nil {
		return s, err
	}
	b, err := os.ReadFile(p)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err == nil && json.Unmarshal(b, &s) != nil {
		return saved{}, fail(exitSignIn, "%s can't be read. Sign in again with: boardie login", p)
	}
	return s, err
}

// save replaces the file in one step, so that it is never half written.
func (s saved) save() error {
	p, err := configPath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		return err
	}
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	return replace(p, append(b, '\n'))
}

// replace writes a file that only the user can read, in one step.
func replace(p string, b []byte) error {
	f, err := os.CreateTemp(filepath.Dir(p), ".boardie-*") // made with 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(b)
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), p)
}

func locked(ctx context.Context, fn func() error) error {
	p, err := configPath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		return err
	}
	l := flock.New(p+".lock", flock.SetPermissions(0o600))
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	if _, err := l.TryLockContext(ctx, 50*time.Millisecond); err != nil {
		return fail(exitFailed, "Another boardie command is taking too long to renew the sign-in. Try again.")
	}
	defer l.Unlock()
	return fn()
}

func (s saved) oauth() *oauth2.Config {
	return &oauth2.Config{ClientID: s.ClientID, Endpoint: oauth2.Endpoint{
		AuthURL: s.URL + "/oauth/authorize", TokenURL: s.URL + "/oauth/token", AuthStyle: oauth2.AuthStyleInParams,
	}}
}

// fresh renews the access when it is about to end. Using the same refresh token
// twice ends the sign-in, so only one command at a time may do it.
func fresh(ctx context.Context, s saved, h *http.Client) (saved, error) {
	still := func() bool { return s.Token == nil || time.Until(s.Token.Expiry) > time.Minute }
	if still() {
		return s, nil
	}
	err := locked(ctx, func() error {
		now, err := load()
		if err != nil {
			return err
		}
		if now.URL != s.URL || now.Token == nil {
			return fail(exitSignIn, "You are not signed in any more. Sign in with: boardie login")
		}
		if s = now; still() {
			return nil
		}
		t, err := s.oauth().TokenSource(context.WithValue(ctx, oauth2.HTTPClient, h), &oauth2.Token{RefreshToken: s.Token.RefreshToken}).Token()
		if refused := new(oauth2.RetrieveError); errors.As(err, &refused) && refused.ErrorCode == "invalid_grant" {
			return fail(exitSignIn, "Your sign-in has ended. Sign in again with: boardie login")
		}
		if err != nil {
			return fail(exitFailed, "%s can't be reached, or didn't renew your sign-in: %v", s.URL, err)
		}
		s.Token = t
		return s.save()
	})
	return s, err
}

// address turns what someone types into the address of an install.
func address(v string) (string, error) {
	if !strings.Contains(v, "://") {
		scheme := "https://"
		if h, _, _ := strings.Cut(v, ":"); h == "localhost" || strings.HasPrefix(h, "127.") {
			scheme = "http://"
		}
		v = scheme + v
	}
	u, err := url.Parse(v)
	if err != nil || u.Host == "" || u.User != nil || u.Scheme != "http" && u.Scheme != "https" {
		return "", fail(exitUsage, "%q isn't an address. It looks like https://boardie.example.com", v)
	}
	return u.Scheme + "://" + u.Host, nil
}
