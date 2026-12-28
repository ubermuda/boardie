package app_test

import (
	"context"
	"crypto/rand"
	"fmt"
	"maps"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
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
	linda := in.linda()
	id := linda.session().Person.ID
	eve := in.from("192.168.1.66").pick("Linda")
	if me := eve.session().Person; me.Trusted || !linda.session().Person.Trusted {
		t.Fatalf("%+v", me)
	}
	eve.fails(403, "PUT", "/api/v1/password", add("eve"))
	eve.fails(403, "POST", "/api/v1/oidc/start", obj{"link": true})
	eve.fails(403, "DELETE", "/api/v1/oidc", nil)
	linda.want("open")

	// Nor by asking twice, answering herself, or picking the owner to do it.
	eve.ok("POST", "/api/v1/me/ask", nil, nil)
	eve.ok("POST", "/api/v1/me/ask", nil, nil)
	if s := owner.session(); len(s.Asks) != 1 || s.Asks[0] != "Linda" || eve.session().Person.Asked != "asking" {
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

	linda.ok("PUT", "/api/v1/password", add("linda"), nil)
	eve.want("who")
}

// become is pick for a browser that is already somebody.
func (c *client) become(id string) {
	c.in.t.Helper()
	c.ok("POST", "/api/v1/people/"+id+"/pick", nil, nil)
}

func TestTheOwnerTrustsABrowser(t *testing.T) {
	in, owner := trusting(t)
	in.linda()
	tablet := in.from("192.168.1.40").pick("Linda")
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
	tablet.ok("PUT", "/api/v1/password", add("linda"), nil)
	if p := owner.people()["Linda"]; !*p.CanSignIn || p.Trusted {
		t.Fatalf("%+v", p)
	}
}

// Once everybody has to sign in, a browser still remembers who it was.
func TestAddingAPasswordWhenEverybodySignsIn(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	linda, shared := in.linda(), in.from("192.168.1.50")
	id := linda.session().Person.ID
	shared.ok("POST", "/api/v1/people", obj{"name": "Noor"}, nil)
	shared.ok("DELETE", "/api/v1/session", nil, nil)
	picked := in.from("192.168.1.40").pick("Linda")
	in.from("192.168.1.41").ok("POST", "/api/v1/people", obj{"name": "Mila"}, nil)
	all := owner.people()
	if !all["Linda"].Trusted || !all["Noor"].Trusted || linda.people()["Noor"].Trusted {
		t.Fatalf("%+v", all)
	}
	owner.ok("PUT", "/api/v1/password", add("sam"), nil)
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)

	for _, c := range []*client{linda, picked} {
		s := c.session()
		if s.State != "signed-out" || s.Known == nil || s.Known.ID != id || s.Known.Trusted != (c == linda) {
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
	picked.ok("PUT", "/api/v1/password", add("linda"), nil)
	picked.want("open")
	if s := linda.session(); s.State != "signed-out" || s.Known != nil { // her password is there now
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
		linda := in.from("192.168.1.30")
		linda.ok("POST", "/api/v1/people", obj{"name": how}, nil)
		id := linda.session().Person.ID
		eve := in.from("192.168.1.66").pick(how)
		hers, _ := in.agent(linda, "Hers")
		bad, bot := in.agent(eve, "Eve's")
		eve.approve(ask(in, in.from(outside).register("http://localhost/callback"), nil), "Approved")
		bad.ok("GET", "/api/v1/boards", nil, nil)
		stream := bad.follow("")
		switch how {
		case "password":
			linda.ok("PUT", "/api/v1/password", add(how), nil)
		case "provider":
			p.subject = how
			if to := p.visit(linda, true); to != connected {
				t.Fatal(to)
			}
		case "link":
			var link struct{ URL string }
			owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &link)
			linda = in.from(outside)
			linda.ok("POST", "/api/v1/invites/"+link.URL[strings.LastIndex(link.URL, "/")+1:]+"/join", add(how), nil)
		}
		ends(t, stream)
		bad.fails(403, "GET", "/api/v1/boards", nil)
		hers.ok("GET", "/api/v1/boards", nil, nil)
		if all := linda.agents(); !all["Eve's"].Paused || !all["Approved"].Paused || all["Hers"].Paused {
			t.Fatalf("%s: %+v", how, all)
		}
		linda.pause(bot, false)
		bad.ok("GET", "/api/v1/boards", nil, nil)
	}
}

var param = regexp.MustCompile(`\{(\w+)\}`)

// changes calls everything in the API that isn't a GET, with a body that its schema allows
// and the ID that fits its path.
func (in *install) changes(t *testing.T, ids map[string]string, call func(method, path string, body any)) {
	tried := 0
	in.operations(t, ids["id"], func(method, path string, body any) {
		// Two of them contact other servers.
		if method == "GET" || strings.HasSuffix(path, "/updates/check") || strings.HasSuffix(path, "/gravatar") {
			return
		}
		tried++
		call(method, param.ReplaceAllStringFunc(path, func(p string) string {
			name := strings.Trim(p, "{}")
			if strings.Contains(path, "/people/{id}") && name == "id" {
				name = "person"
			}
			if ids[name] == "" {
				name = "id"
			}
			return ids[name]
		}), body)
	})
	if tried < 40 {
		t.Fatalf("only %d calls were tried", tried)
	}
}

// operations goes through everything in the API, with a body that the schema of each allows.
// IDs in there are the one given here.
func (in *install) operations(t *testing.T, id string, call func(method, path string, body any)) {
	type schema struct {
		Ref        string `json:"$ref"`
		Type       any
		Format     string
		Enum       []any
		Items      *schema
		Properties map[string]schema
	}
	var doc struct {
		Paths map[string]map[string]struct {
			RequestBody struct {
				Content map[string]struct{ Schema schema }
			}
		}
		Components struct{ Schemas map[string]schema }
	}
	in.from(home).ok("GET", "/api/openapi.json", nil, &doc)
	known := obj{"email": "eve@example.com", "password": password, "current": password, "link": false}
	var example func(name string, s schema) any
	example = func(name string, s schema) any {
		if s.Ref != "" {
			s = doc.Components.Schemas[s.Ref[strings.LastIndex(s.Ref, "/")+1:]]
		}
		kind, _ := s.Type.(string)
		if all, ok := s.Type.([]any); ok {
			kind, _ = all[0].(string)
		}
		switch {
		case name == "name":
			return "Eve " + rand.Text() // nobody has it yet
		case known[name] != nil:
			return known[name]
		case len(s.Enum) > 0:
			return s.Enum[0]
		case s.Format == "uuid":
			return id
		case kind == "string":
			return "x"
		case kind == "boolean":
			return true
		case kind == "integer" || kind == "number":
			return 1
		case kind == "array":
			return []any{}
		}
		out := obj{}
		for n, p := range s.Properties {
			if n != "$schema" {
				out[n] = example(n, p)
			}
		}
		return out
	}
	for _, path := range slices.Sorted(maps.Keys(doc.Paths)) {
		for _, method := range slices.Sorted(maps.Keys(doc.Paths[path])) {
			op := doc.Paths[path][method]
			var body any
			if json, ok := op.RequestBody.Content["application/json"]; ok {
				body = example("", json.Schema)
			}
			call(strings.ToUpper(method), path, body)
		}
	}
}

// Whatever a browser does after it picked a name, it isn't trusted as that person.
func TestNothingMakesAPickedNameTrusted(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	linda := in.linda()
	for name, real := range map[string]*client{"Linda": linda, "Sam": owner} {
		n, worked, id := 0, 0, real.session().Person.ID
		in.changes(t, map[string]string{"person": id, "id": real.board("Plans").Board.ID, "code": "no-such-code"}, func(method, path string, body any) {
			n++
			eve := in.from(fmt.Sprintf("192.168.2.%d", n)) // guesses are limited by address
			eve.become(id)
			status, _, answer := eve.send(method, path, body)
			if status >= 500 {
				t.Errorf("%s %s: %d %s", method, path, status, answer)
			}
			if status < 300 {
				worked++
			}
			if strings.HasSuffix(path, "/session") {
				eve = in.from(eve.from)
			}
			eve.become(id)
			if eve.session().Person.Trusted {
				t.Errorf("%s: trusted after %s %s", name, method, path)
			}
			for _, c := range []*client{linda, owner} {
				if s := c.session(); s.State != "open" || !s.Person.Trusted {
					t.Fatalf("%s %s as %s: %+v", method, path, name, s)
				}
			}
		})
		if worked < 10 {
			t.Errorf("only %d calls worked", worked)
		}
	}
}

// A request with a key has no browser session, so it can't change one.
func TestKeysNeverReachSessions(t *testing.T) {
	in, owner := trusting(t, startProvider(t).set)
	bot, _ := in.agent(owner, "Codex")
	for _, path := range []string{"/session", "/people", "/people/" + owner.session().Person.ID + "/pick", "/setup/skip", "/oidc/start"} {
		bot.fails(403, "POST", "/api/v1"+path, obj{"name": "Eve", "email": email, "password": password})
	}
	in.changes(t, map[string]string{"person": owner.session().Person.ID, "id": owner.board("Plans").Board.ID, "code": "no-such-code"}, func(method, path string, body any) {
		if status, _, answer := bot.send(method, path, body); status >= 500 {
			t.Errorf("%s %s: %d %s", method, path, status, answer)
		}
	})
	bot.fails(403, "PATCH", "/api/v1/me", obj{"name": "Eve"})
	if s := owner.session(); s.State != "open" || s.Person.Name != "Sam" {
		t.Fatalf("%+v", s)
	}
}

// The owner's first password and asking everyone to sign in are one step, so neither can get
// lost on the way.
func TestAskingEveryoneWithTheFirstPassword(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	how := func() (v struct{ Email, LocalSignIn string }) {
		owner.ok("GET", "/api/v1/settings/sign-in", nil, &v)
		return v
	}
	with := func(name, sign string) obj {
		b := add(name)
		b["localSignIn"] = sign
		return b
	}
	linda.fails(403, "PUT", "/api/v1/password", with("linda", "ask"))
	if linda.session().Person.HasPassword {
		t.Fatal("half of it was saved")
	}
	owner.fails(422, "PUT", "/api/v1/password", with("sam", "never"))
	if v := how(); v.Email != "" || v.LocalSignIn != "skip" {
		t.Fatalf("%+v", v)
	}
	owner.ok("PUT", "/api/v1/password", with("sam", "ask"), nil)
	owner.want("open")
	if v := how(); v.Email != "sam@example.com" || v.LocalSignIn != "ask" {
		t.Fatalf("%+v", v)
	}
	linda.want("signed-out")
}

// A request that is under way when somebody gets their first password doesn't count as theirs
// any more, though its browser could be them when it came in.
func TestAFirstPasswordEndsWhatIsUnderWay(t *testing.T) {
	p := startProvider(t)
	in, _ := trusting(t, p.set)
	linda := in.linda()
	service, id := in.app.Access, core.ID(linda.session().Person.ID)
	was, err := service.Person(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	late := access.WithRound(core.WithActor(t.Context(), was.Actor()), was)

	// Eve comes back from the provider as Linda, who adds a password at that moment.
	eve := in.from("192.168.1.66")
	eve.ok("POST", "/api/v1/people", obj{"name": "Eve"}, nil)
	state := p.start(eve, true, "")
	eve.become(string(id))
	p.subject = "eve"
	p.during = func() { linda.ok("PUT", "/api/v1/password", add("linda"), nil) }
	if to := p.back(eve, state); to == connected {
		t.Fatal("it is connected")
	}
	p.during = nil
	eve.want("who")
	if p.visit(in.from(outside), false) != "/sign-in?oidc=not-linked" {
		t.Fatal("Eve gets in as Linda")
	}

	_, _, one := service.AddAgent(late, "Late", false)
	two := service.ApproveAgent(late, "Later", "", false, func(context.Context, access.Agent) error { return nil })
	name := "Eve's"
	_, three := service.ChangeMe(late, &name, nil, nil)
	_, four := service.UnlinkOIDC(late)
	for i, err := range []error{one, two, three, four} {
		if core.KindOf(err) != core.KindUnauthorized {
			t.Errorf("%d: %v", i, err)
		}
	}
	if err := service.MayLink(late); core.KindOf(err) != core.KindForbidden {
		t.Error(err)
	}
	if len(linda.agents()) != 0 || linda.session().Person.Name != "Linda" {
		t.Fatal("something was saved")
	}
}

// A link that nobody used would let whoever has it replace how the person signs in.
func TestAnInviteEndsWithTheFirstWayToSignIn(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	link := func(id string) string {
		var v struct{ URL string }
		owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &v)
		return "/api/v1/invites/" + v.URL[strings.LastIndex(v.URL, "/")+1:]
	}
	refused := func(at string) {
		t.Helper()
		eve := in.from(outside)
		eve.fails(404, "GET", at, nil)
		eve.fails(404, "POST", at+"/join", add("eve"))
		eve.want("signed-out")
	}

	linda := in.linda()
	at := link(linda.session().Person.ID)
	linda.ok("PUT", "/api/v1/password", add("linda"), nil)
	refused(at)
	if owner.people()["Linda"].InviteUntil != nil {
		t.Fatal("the link is still there")
	}
	linda.want("open")
	in.from(outside).ok("POST", "/api/v1/session", add("linda"), nil)

	noor := in.from("192.168.1.31")
	noor.ok("POST", "/api/v1/people", obj{"name": "Noor"}, nil)
	at = link(noor.session().Person.ID)
	p.subject = "noor"
	if to := p.visit(noor, true); to != connected {
		t.Fatal(to)
	}
	refused(at)
	if again := in.from(outside); p.visit(again, false) != "/" || again.session().Person.Name != "Noor" {
		t.Fatal("Noor can't sign in")
	}
}

// during does something right after a person was read.
type during struct {
	access.Store
	do func()
}

func (d *during) Person(ctx context.Context, id core.ID) (access.Person, error) {
	p, err := d.Store.Person(ctx, id)
	if do := d.do; do != nil {
		d.do = nil
		do()
	}
	return p, err
}

// Somebody with the old password starts to change it, and the person resets it meanwhile.
func TestAResetWinsOverAChangeUnderWay(t *testing.T) {
	in := start(t)
	in.setUp()
	db := in.app.DB
	store := &during{Store: db}
	service := access.NewService(store, db, db, in.app.Boards, nil, in.url)
	owner, err := service.Person(t.Context(), in.owner())
	if err != nil {
		t.Fatal(err)
	}
	store.do = func() {
		link, err := in.app.Access.NewResetLink(t.Context(), email)
		if err != nil {
			t.Fatal(err)
		}
		_, token, _ := strings.Cut(link, "#")
		in.from(outside).ok("POST", "/api/v1/password/reset", obj{"token": token, "password": "from the reset"}, nil)
	}
	if _, err := service.ChangePassword(core.WithActor(t.Context(), owner.Actor()), password, "from the old one", nil); core.KindOf(err) != core.KindInvalid {
		t.Errorf("the change: %v", err)
	}
	c := in.from(outside)
	c.fails(401, "POST", "/api/v1/session", obj{"email": email, "password": "from the old one"})
	c.ok("POST", "/api/v1/session", obj{"email": email, "password": "from the reset"}, nil)
}

// A sign-in with the old password that began before a reset doesn't outlive it.
func TestAResetEndsASignInUnderWay(t *testing.T) {
	in := start(t)
	in.setUp()
	before, err := in.app.Access.CheckPassword(t.Context(), email, password)
	if err != nil {
		t.Fatal(err)
	}
	link, err := in.app.Access.NewResetLink(t.Context(), email)
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	in.from(outside).ok("POST", "/api/v1/password/reset", obj{"token": token, "password": "from the reset"}, nil)
	// The session is started with the round from before, and every request compares it.
	after, err := in.app.Access.Person(t.Context(), before.ID)
	if err != nil || after.Round == before.Round {
		t.Fatalf("%v, round %d and %d", err, before.Round, after.Round)
	}
}
