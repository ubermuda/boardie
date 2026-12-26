package app_test

import (
	"net/netip"
	"net/url"
	"strings"
	"testing"
	"time"
)

// ends waits until the server ends a stream, without any more events. That is
// much sooner than the regular check would do it.
func ends(t *testing.T, ch <-chan sent) {
	t.Helper()
	select {
	case e, ok := <-ch:
		if ok {
			t.Fatalf("got %+v", e)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("the stream stayed open")
	}
}

// reading is everybody who follows what one client changes.
type reading struct {
	by    *client
	still map[string]<-chan sent
}

// change makes one, and checks that it reaches everybody who still has access.
func (r *reading) change(t *testing.T) {
	t.Helper()
	var b thing
	r.by.ok("POST", "/api/v1/boards", obj{"name": "Home"}, &b)
	for name, ch := range r.still {
		if e := next(t, ch); !strings.Contains(e.data, b.ID) {
			t.Fatalf("%s got %+v", name, e)
		}
	}
}

// loses checks that a stream ends, that the others don't, and that nothing
// that happens later reaches it.
func (r *reading) loses(t *testing.T, name string) {
	t.Helper()
	ch := r.still[name]
	delete(r.still, name)
	ends(t, ch)
	r.change(t)
}

func TestStreamsEndWithAccess(t *testing.T) {
	signIn := func(in *install, from string) *client {
		c := in.from(from)
		c.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
		return c
	}
	// begin follows as a script too, which none of this is about.
	begin := func(t *testing.T, in *install, owner *client, streams map[string]*client) *reading {
		t.Helper()
		script, _ := in.agent(owner, "Script")
		r := &reading{by: script, still: map[string]<-chan sent{"script": script.follow("")}}
		for name, c := range streams {
			r.still[name] = c.follow("")
		}
		r.change(t)
		return r
	}

	t.Run("signing out", func(t *testing.T) {
		in := start(t)
		owner := in.setUp()
		other := signIn(in, outside)
		r := begin(t, in, owner, map[string]*client{"owner": owner, "other": other})
		in.from(outside).ok("DELETE", "/api/v1/session", nil, nil) // by a stranger
		r.change(t)
		other.ok("DELETE", "/api/v1/session", nil, nil)
		r.loses(t, "other")
	})

	t.Run("changing the password", func(t *testing.T) {
		in := start(t)
		owner := in.setUp()
		other := signIn(in, outside)
		r := begin(t, in, owner, map[string]*client{"other": other})
		owner.ok("POST", "/api/v1/password", obj{"current": password, "password": "another good one"}, nil)
		r.loses(t, "other")
		// The browser that did it goes on with its new session.
		r.still["owner"] = owner.follow("")
		r.change(t)

		link, err := in.app.Access.NewResetLink(t.Context(), "")
		if err != nil {
			t.Fatal(err)
		}
		r.change(t) // asking for a link ends nothing
		_, token, _ := strings.Cut(link, "#")
		in.from(outside).ok("POST", "/api/v1/password/reset", obj{"token": token, "password": "a third password"}, nil)
		r.loses(t, "owner")
	})

	t.Run("sign-in on the local network", func(t *testing.T) {
		const docker = "172.30.0.1"
		in := start(t)
		in.app.API.Network.Gateways = []netip.Addr{netip.MustParseAddr(docker)}
		owner := in.setUp()
		set := func(v obj) { t.Helper(); owner.ok("PATCH", "/api/v1/settings/sign-in", v, nil) }
		set(obj{"localSignIn": "skip", "hiddenIsLocal": true})
		near, hidden := in.from(home), in.from(docker)
		near.ok("POST", "/api/v1/people", obj{"name": "Laura"}, nil)
		hidden.pick("Laura")
		r := begin(t, in, near, map[string]*client{"near": near, "hidden": hidden})
		set(obj{"hiddenIsLocal": false})
		r.loses(t, "hidden")
		set(obj{"localSignIn": "ask"})
		r.loses(t, "near")
	})

	t.Run("disconnecting the sign-in provider", func(t *testing.T) {
		p := startProvider(t)
		in := start(t, p.set)
		owner, other := in.setUp(), in.from(outside)
		p.visit(owner, true)
		p.visit(other, false)
		r := begin(t, in, owner, map[string]*client{"other": other})
		owner.ok("DELETE", "/api/v1/oidc", nil, nil)
		r.loses(t, "other")
	})

	t.Run("an approved agent", func(t *testing.T) {
		in := start(t)
		owner, agent := in.setUp(), in.from(outside)
		id, verifier := agent.register("http://localhost/callback"), fresh()
		q := owner.approve(ask(in, id, obj{"code_challenge": challenge(verifier), "resource": in.url}), "Claude Code")
		status, first := agent.form("/oauth/token", url.Values{
			"grant_type": {"authorization_code"}, "code": {q.Get("code")}, "client_id": {id}, "code_verifier": {verifier},
			"redirect_uri": {"http://localhost:4567/callback"}, "resource": {in.url},
		})
		if status != 200 {
			t.Fatalf("%d %+v", status, first)
		}
		r := begin(t, in, owner, map[string]*client{"first": in.withKey(first.Access)})
		// New tokens end the old ones.
		status, second := agent.form("/oauth/token", url.Values{"grant_type": {"refresh_token"}, "refresh_token": {first.Refresh}, "client_id": {id}})
		if status != 200 {
			t.Fatalf("%d %+v", status, second)
		}
		r.loses(t, "first")
		r.still["second"] = in.withKey(second.Access).follow("")
		r.change(t)
		if status, v := agent.form("/oauth/revoke", url.Values{"token": {second.Access}, "client_id": {id}}); status != 200 {
			t.Fatalf("%d %+v", status, v)
		}
		r.loses(t, "second")
	})
}
