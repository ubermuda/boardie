package cli

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"time"

	"github.com/spf13/cobra"
	"golang.org/x/oauth2"
	"golang.org/x/term"

	"github.com/ubermuda/boardie/internal/boards"
)

func (a *app) login() *cobra.Command {
	var name string
	var withKey, readOnly bool
	c := command("login [address]", "Sign in, by approving it in your browser",
		"boardie login https://boardie.example.com\nboardie login --name \"Backup script\"\nboardie login --read-only\nboardie login --with-key < key.txt", cobra.MaximumNArgs(1),
		func(ctx context.Context, args []string) error {
			old, err := load()
			if err != nil {
				old = saved{}
			}
			to := old.URL
			if v := os.Getenv("BOARDIE_URL"); v != "" {
				to = v
			}
			if len(args) > 0 {
				to = args[0]
			}
			if to == "" {
				return fail(exitUsage, "Say which address to sign in to. For example: boardie login https://boardie.example.com")
			}
			if to, err = address(to); err != nil {
				return err
			}
			s := saved{URL: to}
			if withKey {
				s.Key, err = a.readKey()
			} else {
				err = a.approve(ctx, &s, name, readOnly)
			}
			if err != nil {
				return err
			}
			a.api = &client{http: httpClient(), url: s.URL, version: a.version, bearer: s.Key}
			if s.Token != nil {
				a.api.bearer = s.Token.AccessToken
			}
			if _, err := call[[]boards.BoardSummary](ctx, a, "GET", "/boards", nil); err != nil {
				return err
			}
			how, err := a.access(ctx)
			if err != nil {
				return err
			}
			if err := locked(ctx, s.save); err != nil {
				return err
			}
			return a.say(obj{"ok": true, "readOnly": how.readOnly}, "You are signed in to %s, with %s.", s.URL, how)
		})
	c.Flags().StringVar(&name, "name", "Boardie CLI", "shown next to every change; you can still change it in the browser")
	c.Flags().BoolVar(&readOnly, "read-only", false, "ask for access that can't change anything; the owner decides in the browser")
	c.Flags().BoolVar(&withKey, "with-key", false, "read a key from the input instead of opening a browser")
	c.MarkFlagsMutuallyExclusive("read-only", "with-key") // a key has its own access
	return c
}

// granted is whose sign-in this is, and what it may do.
type granted struct {
	person   string
	readOnly bool
}

func (g granted) String() string {
	if g.readOnly {
		return "read-only access"
	}
	return "full access"
}

func (a *app) access(ctx context.Context) (granted, error) {
	s, err := call[struct {
		Person struct {
			Name string `json:"name"`
		} `json:"person"`
		ReadOnly bool `json:"readOnly"`
	}](ctx, a, "GET", "/session", nil)
	return granted{s.v.Person.Name, s.v.ReadOnly}, err
}

func (a *app) readKey() (string, error) {
	var b []byte
	var err error
	if f, isFile := a.in.(*os.File); isFile && a.terminal {
		fmt.Fprint(a.err, "Key: ")
		b, err = term.ReadPassword(int(f.Fd()))
		fmt.Fprintln(a.err)
	} else {
		b, err = io.ReadAll(io.LimitReader(a.in, 4096))
	}
	key := strings.TrimSpace(string(b))
	if err == nil && key == "" {
		err = fail(exitUsage, "There was no key on the input.")
	}
	return key, err
}

func openBrowser(u string) error {
	switch runtime.GOOS {
	case "darwin":
		return exec.Command("open", u).Start()
	case "windows":
		return exec.Command("rundll32", "url.dll,FileProtocolHandler", u).Start()
	}
	return exec.Command("xdg-open", u).Start()
}

// approve signs in through the browser, the way agents do.
func (a *app) approve(ctx context.Context, s *saved, name string, readOnly bool) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	h := httpClient()
	ctx = context.WithValue(ctx, oauth2.HTTPClient, h)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer l.Close()
	back := "http://" + l.Addr().String() + "/callback"

	b, _ := json.Marshal(obj{"client_name": name, "redirect_uris": []string{back}})
	req, err := http.NewRequestWithContext(ctx, "POST", s.URL+"/oauth/register", bytes.NewReader(b))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := h.Do(req)
	if err != nil {
		return fail(exitFailed, "%s can't be reached: %v", s.URL, err)
	}
	var known struct {
		ID string `json:"client_id"`
	}
	err = json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&known)
	res.Body.Close()
	if err != nil || known.ID == "" {
		return fail(exitFailed, "%s didn't answer like Boardie does. Check the address.", s.URL)
	}
	s.ClientID = known.ID

	conf, state, proof := s.oauth(), rand.Text(), oauth2.GenerateVerifier()
	conf.RedirectURL = back
	type result struct {
		token *oauth2.Token
		err   error
	}
	got := make(chan result, 1)
	srv := &http.Server{ReadHeaderTimeout: 10 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		if r.URL.Path != "/callback" || q.Get("state") != state {
			http.NotFound(w, r)
			return
		}
		var res result
		if code := q.Get("code"); code == "" {
			res.err = fail(exitSignIn, "The sign-in was refused in the browser.")
		} else if res.token, res.err = conf.Exchange(ctx, code, oauth2.VerifierOption(proof)); res.err != nil {
			res.err = fail(exitFailed, "Signing in didn't work: %v", res.err)
		}
		// Boardie has the page that says how it went, so it looks like the one before it.
		// A server without that page shows the boards at this address.
		page := "/sign-in?cli=connected"
		if res.err != nil {
			page = "/sign-in?cli=failed"
		}
		http.Redirect(w, r, s.URL+page, http.StatusSeeOther)
		select {
		case got <- res:
		default:
		}
	})}
	go srv.Serve(l)
	defer func() {
		end, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		srv.Shutdown(end)
	}()

	if readOnly {
		conf.Scopes = []string{"read"}
	}
	at := conf.AuthCodeURL(state, oauth2.S256ChallengeOption(proof), oauth2.SetAuthURLParam("resource", s.URL))
	fmt.Fprintf(a.err, "Approve this in your browser:\n%s\n", at)
	openBrowser(at) // the address is on the screen when this fails
	select {
	case r := <-got:
		s.Token = r.token
		return r.err
	case <-ctx.Done():
		return fail(exitSignIn, "Nobody approved it within 5 minutes. Without a browser on this computer, use a key: boardie login --with-key")
	}
}

func (a *app) logout() *cobra.Command {
	return command("logout", "Sign out on this computer", "", cobra.NoArgs, func(ctx context.Context, _ []string) error {
		s, err := load()
		if err != nil {
			s = saved{}
		}
		if s.Token != nil {
			// Best effort: without a connection it can still be cut off in Settings.
			ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			defer cancel()
			form := url.Values{"token": {s.Token.RefreshToken}, "client_id": {s.ClientID}}
			if req, err := http.NewRequestWithContext(ctx, "POST", s.URL+"/oauth/revoke", strings.NewReader(form.Encode())); err == nil {
				req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
				if res, err := httpClient().Do(req); err == nil {
					res.Body.Close()
				}
			}
		}
		p, err := configPath()
		if err != nil {
			return err
		}
		if err := os.Remove(p); err != nil && !os.IsNotExist(err) {
			return err
		}
		return a.say(ok, "You are signed out on this computer. Its name stays in Settings, under \"Agents and scripts\", until you disconnect it there.")
	})
}

func (a *app) status() *cobra.Command {
	return command("status", "Show where you are signed in, and for whom", "", cobra.NoArgs, func(ctx context.Context, _ []string) error {
		all, err := call[[]boards.BoardSummary](ctx, a, "GET", "/boards", nil)
		if err != nil {
			return err
		}
		how, err := a.access(ctx)
		if err != nil {
			return err
		}
		return a.say(obj{"url": a.api.url, "boards": len(all.v), "person": how.person, "readOnly": how.readOnly}, "You are signed in to %s for %s, with %s to %s.", a.api.url, how.person, how, count(len(all.v), "board"))
	})
}
