package app_test

import (
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/database"
)

type asking struct {
	ID, Browser string
	Person      thing
}

func (c *client) asks() (all []asking) {
	c.in.t.Helper()
	c.ok("GET", "/api/v1/people/asks", nil, &all)
	return all
}

func (c *client) answer(yes bool) {
	c.in.t.Helper()
	all := c.asks()
	if len(all) != 1 {
		c.in.t.Fatalf("%+v", all)
	}
	c.ok("POST", "/api/v1/people/asks/"+all[0].ID, obj{"allow": yes}, nil)
}

func add(name string) obj { return obj{"email": name + "@example.com", "password": password} }

// Whoever picks a name from the list can't become that person for good.
func TestPickingANameIsNotEnough(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	laura := in.laura()
	id := laura.session().Person.ID
	eve := in.from("192.168.1.66").pick("Laura")
	if me := eve.session().Person; me.Trusted || !laura.session().Person.Trusted {
		t.Fatalf("%+v", me)
	}
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	eve.fails(403, "POST", "/api/v1/oidc/start", obj{"link": true})

	// Nor by asking twice, answering herself, or picking the owner to do it.
	eve.ok("POST", "/api/v1/me/ask", nil, nil)
	eve.ok("POST", "/api/v1/me/ask", nil, nil)
	if s := owner.session(); len(s.Asks) != 1 || s.Asks[0] != "Laura" || eve.session().Person.Asked != "asking" {
		t.Fatalf("%+v", s)
	}
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	eve.fails(403, "GET", "/api/v1/people/asks", nil)
	ask := owner.asks()[0].ID
	eve.fails(403, "POST", "/api/v1/people/asks/"+ask, obj{"allow": true})
	eve.become(owner.session().Person.ID)
	if s := eve.session(); !s.Person.Owner || s.Person.Trusted || len(s.Asks) != 0 {
		t.Fatalf("%+v", s)
	}
	eve.fails(403, "GET", "/api/v1/people/asks", nil)
	eve.fails(403, "POST", "/api/v1/people/asks/"+ask, obj{"allow": true})
	eve.fails(403, "POST", "/api/v1/people/"+id+"/invite", nil)
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	eve.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil) // saying the name again changes nothing
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	bot, _ := in.agent(owner, "Codex") // not even an agent of the owner decides
	bot.fails(403, "GET", "/api/v1/people/asks", nil)
	bot.fails(403, "POST", "/api/v1/people/asks/"+ask, obj{"allow": true})
	bot.fails(403, "POST", "/api/v1/me/ask", nil)
	in.from(outside).fails(401, "POST", "/api/v1/me/ask", nil)

	owner.answer(false)
	eve.become(id)
	if me := eve.session().Person; me.Trusted || me.Asked != "refused" {
		t.Fatalf("%+v", me)
	}
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	owner.fails(404, "POST", "/api/v1/people/asks/"+ask, obj{"allow": true})
	if len(owner.asks()) != 0 {
		t.Fatal("it still asks")
	}

	laura.ok("PUT", "/api/v1/password", add("laura"), nil)
	eve.want("who")
}

// become is pick for a browser that is already somebody.
func (c *client) become(id string) {
	c.in.t.Helper()
	c.ok("POST", "/api/v1/people/"+id+"/pick", nil, nil)
}

func TestTheOwnerTrustsABrowser(t *testing.T) {
	in, owner := trusting(t)
	in.laura()
	tablet := in.from("192.168.1.40").pick("Laura")
	stream := owner.follow("")
	tablet.ok("POST", "/api/v1/me/ask", nil, nil)
	if e := <-stream; !strings.Contains(e.data, "person.asked") {
		t.Fatal(e.data)
	}
	owner.answer(true)
	if !tablet.session().Person.Trusted {
		t.Fatal("it isn't trusted")
	}
	// It stays so after somebody else used the browser, but only as her.
	id := tablet.session().Person.ID
	tablet.ok("DELETE", "/api/v1/session", nil, nil)
	tablet.pick("Sam")
	if tablet.session().Person.Trusted {
		t.Fatal("it is trusted as somebody else")
	}
	tablet.fails(403, "PUT", "/api/v1/password", add("sam"))
	tablet.become(id)
	tablet.ok("PUT", "/api/v1/password", add("laura"), nil)
	if p := owner.people()["Laura"]; !*p.CanSignIn || p.Trusted {
		t.Fatalf("%+v", p)
	}
}

// Once everybody has to sign in, a browser still remembers who it was.
func TestAddingAPasswordWhenEverybodySignsIn(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	laura, shared := in.laura(), in.from("192.168.1.50")
	id := laura.session().Person.ID
	shared.ok("POST", "/api/v1/people", obj{"name": "Noor"}, nil)
	shared.ok("DELETE", "/api/v1/session", nil, nil)
	picked := in.from("192.168.1.40").pick("Laura")
	in.from("192.168.1.41").ok("POST", "/api/v1/people", obj{"name": "Mila"}, nil)
	all := owner.people()
	if !all["Laura"].Trusted || !all["Noor"].Trusted || laura.people()["Noor"].Trusted {
		t.Fatalf("%+v", all)
	}
	owner.ok("PUT", "/api/v1/password", add("sam"), nil)
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)

	for _, c := range []*client{laura, picked} {
		s := c.session()
		if s.State != "signed-out" || s.Known == nil || s.Known.ID != id || s.Known.Trusted != (c == laura) {
			t.Fatalf("%+v", s)
		}
		for _, path := range []string{"/boards", "/people", "/agents", "/people/asks"} {
			c.fails(401, "GET", "/api/v1"+path, nil)
		}
		c.fails(401, "PATCH", "/api/v1/me", obj{"name": "Eve"})
	}
	if s := in.from(home).session(); s.Known != nil {
		t.Fatalf("%+v", s)
	}
	if s := shared.session(); s.Known == nil || s.Known.Name != "Noor" { // nobody was signed in there
		t.Fatalf("%+v", s)
	}
	picked.fails(403, "PUT", "/api/v1/password", add("eve"))
	picked.fails(403, "POST", "/api/v1/oidc/start", obj{"link": true})
	picked.ok("POST", "/api/v1/me/ask", nil, nil)
	picked.want("signed-out")
	owner.answer(true)
	picked.ok("PUT", "/api/v1/password", add("laura"), nil)
	picked.want("open")
	if s := laura.session(); s.State != "signed-out" || s.Known != nil { // her password is there now
		t.Fatalf("%+v", s)
	}
	p.subject = "noor"
	if to := p.visit(shared, true); to != connected || shared.session().Person.Name != "Noor" {
		t.Fatal(to)
	}

	// A link from the owner works without any of that.
	mila := in.from(outside)
	var link struct{ URL string }
	owner.ok("POST", "/api/v1/people/"+all["Mila"].ID+"/invite", nil, &link)
	mila.ok("POST", "/api/v1/invites/"+link.URL[strings.LastIndex(link.URL, "/")+1:]+"/join", add("mila"), nil)
	mila.want("open")
}

// After an update from a version without people, no browser is trusted. The first to say what
// the owner's name is becomes them, as during setup, and nobody after that.
func TestTheOwnerAfterAnUpdate(t *testing.T) {
	var address string
	in := start(t, func(c *config.Config) { address = c.Database })
	in.from(home).ok("POST", "/api/v1/setup/skip", nil, nil)
	db, err := database.Open(t.Context(), address)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err := db.EndSessions(t.Context(), in.owner()); err != nil {
		t.Fatal(err)
	}
	owner, eve := in.from(home).pick("Owner"), in.from("192.168.1.66").pick("Owner")
	owner.fails(403, "PUT", "/api/v1/password", add("sam"))
	owner.ok("PATCH", "/api/v1/me", obj{"color": "teal"}, nil)
	owner.fails(403, "PUT", "/api/v1/password", add("sam"))
	owner.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil)
	eve.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil)
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	owner.ok("PUT", "/api/v1/password", add("sam"), nil)

	// During setup the browser that did it is trusted, also before there is a name.
	in = start(t)
	owner = in.from(home)
	owner.ok("POST", "/api/v1/setup/skip", nil, nil)
	eve = in.from("192.168.1.66").pick("Owner")
	eve.ok("PATCH", "/api/v1/me", obj{"name": "Eve"}, nil)
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	owner.ok("PUT", "/api/v1/password", add("sam"), nil)
	eve.want("who")
}

// What somebody connects while they only picked a name doesn't outlast the first password.
func TestAgentsOfAPickedNameArePaused(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	for _, how := range []string{"password", "provider", "link"} {
		laura := in.from("192.168.1.30")
		laura.ok("POST", "/api/v1/people", obj{"name": how}, nil)
		id := laura.session().Person.ID
		eve := in.from("192.168.1.66").pick(how)
		hers, _ := in.agent(laura, "Hers")
		bad, bot := in.agent(eve, "Eve's")
		eve.approve(ask(in, in.from(outside).register("http://localhost/callback"), nil), "Approved")
		bad.ok("GET", "/api/v1/boards", nil, nil)
		stream := bad.follow("")
		switch how {
		case "password":
			laura.ok("PUT", "/api/v1/password", add(how), nil)
		case "provider":
			p.subject = how
			if to := p.visit(laura, true); to != connected {
				t.Fatal(to)
			}
		case "link":
			var link struct{ URL string }
			owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &link)
			laura = in.from(outside)
			laura.ok("POST", "/api/v1/invites/"+link.URL[strings.LastIndex(link.URL, "/")+1:]+"/join", add(how), nil)
		}
		ends(t, stream)
		bad.fails(403, "GET", "/api/v1/boards", nil)
		hers.ok("GET", "/api/v1/boards", nil, nil)
		if all := laura.agents(); !all["Eve's"].Paused || !all["Approved"].Paused || all["Hers"].Paused {
			t.Fatalf("%s: %+v", how, all)
		}
		laura.pause(bot, false)
		bad.ok("GET", "/api/v1/boards", nil, nil)
	}
}
