package app_test

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/database/dbtest"
)

type person struct {
	who
	Email       string
	CanSignIn   *bool
	LockedOut   bool
	InviteUntil *string
	OnlyAdminOf int
}

func (c *client) people() map[string]person {
	c.in.t.Helper()
	var all []person
	c.ok("GET", "/api/v1/people", nil, &all)
	out := map[string]person{}
	for _, p := range all {
		out[p.Name] = p
	}
	return out
}

// trusting is an install where people on the local network pick who they are.
func trusting(t *testing.T, change ...func(*config.Config)) (*install, *client) {
	in := start(t, change...)
	owner := in.from(home)
	owner.ok("POST", "/api/v1/setup/skip", nil, nil)
	owner.ok("PATCH", "/api/v1/me", obj{"name": "Sam"}, nil)
	return in, owner
}

func (in *install) linda() *client {
	c := in.from("192.168.1.30")
	c.ok("POST", "/api/v1/people", obj{"name": "Linda", "color": "rose"}, nil)
	return c
}

func (c *client) invite(name string) (id, code string) {
	c.in.t.Helper()
	var v struct {
		Person thing
		URL    string
	}
	c.ok("POST", "/api/v1/invites", obj{"name": name}, &v)
	code, ok := strings.CutPrefix(v.URL, c.in.url+"/join/")
	if !ok || len(code) != 19 {
		c.in.t.Fatal(v.URL)
	}
	return v.Person.ID, code
}

func TestWhoAreYou(t *testing.T) {
	in, owner := trusting(t)
	if me := owner.session().Person; me.Name != "Sam" || !me.Owner || !me.Named || me.HasPassword {
		t.Fatalf("%+v", me)
	}
	linda := in.linda()
	if me := linda.session().Person; me.Name != "Linda" || me.Color != "rose" || me.Owner {
		t.Fatalf("%+v", me)
	}
	linda.fails(409, "PATCH", "/api/v1/me", obj{"name": " sam "})
	linda.fails(422, "PATCH", "/api/v1/me", obj{"name": " "})
	linda.fails(422, "PATCH", "/api/v1/me", obj{"color": "pink"})
	in.from(home).fails(409, "POST", "/api/v1/people", obj{"name": "LINDA"})

	// Another device can be hers too, until she has a password.
	tablet := in.from("192.168.1.40").pick("Linda")
	stream := tablet.follow("")
	next := in.from(home)
	if all := next.session().People; len(all) != 2 || all[0].Name != "Sam" || all[1].Locked {
		t.Fatalf("%+v", all)
	}
	linda.ok("PUT", "/api/v1/password", obj{"email": "linda@example.com", "password": password}, nil)
	linda.want("open")
	ends(t, stream)
	tablet.want("who")
	at := "/api/v1/people/" + linda.session().Person.ID + "/pick"
	tablet.fails(401, "POST", at, nil)
	tablet.fails(401, "POST", at, obj{"password": "wrong password"})
	tablet.ok("POST", at, obj{"password": password}, nil)
	if tablet.session().Person.Name != "Linda" {
		t.Fatal("it isn't Linda")
	}
	far := in.from(outside)
	far.want("signed-out")
	if len(far.session().People) != 0 {
		t.Fatal("strangers see who is here")
	}
	far.fails(401, "POST", at, obj{"password": password})
	far.fails(401, "POST", "/api/v1/people", obj{"name": "Eve"})
	far.ok("POST", "/api/v1/session", obj{"email": "Linda@example.com", "password": password}, nil)
	if far.session().Person.Name != "Linda" {
		t.Fatal("it isn't Linda")
	}
	owner.fails(409, "PUT", "/api/v1/password", obj{"email": "LINDA@example.com", "password": password})

	// Only the owner knows more than names and colors.
	if p := linda.people()["Sam"]; p.CanSignIn != nil || !p.Owner {
		t.Fatalf("%+v", p)
	}
	if p := owner.people()["Linda"]; p.Email != "linda@example.com" || !*p.CanSignIn {
		t.Fatalf("%+v", p)
	}
}

func TestBoardsArePrivateUntilShared(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	mine, hers := owner.follow(""), linda.follow("")
	b := owner.board("Plans")
	card := struct{ ID, Code string }{}
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Secret"}, &card)
	next(t, mine)
	next(t, mine)
	owner.upload(card.ID, "", "a.txt", []byte("hello"))
	next(t, mine)
	bot, _ := in.agent(linda, "Codex")
	if e := next(t, hers); !strings.Contains(e.data, "agent.connected") && !strings.Contains(e.data, `"agent`) {
		t.Fatal(e.data)
	}
	for _, c := range []*client{linda, bot} {
		for _, path := range []string{"/boards/" + b.Board.ID, "/boards/" + "PLANS", "/cards/" + card.ID, "/cards/" + card.Code, "/boards/" + b.Board.ID + "/activity", "/events?board=" + b.Board.ID} {
			c.fails(404, "GET", "/api/v1"+path, nil)
		}
		var found struct{ Cards []thing }
		if c.ok("GET", "/api/v1/cards?text=secret", nil, &found); len(found.Cards) != 0 {
			t.Fatalf("%+v", found)
		}
		if _, _, page := c.send("GET", "/b/"+"PLANS", nil); bytes.Contains(page, []byte("Plans")) {
			t.Fatal("the page gives its name away")
		}
	}
	id := linda.session().Person.ID
	at := "/api/v1/boards/" + b.Board.ID + "/people/" + id
	linda.fails(404, "PUT", at, obj{"role": "admin"})
	owner.ok("PUT", at, obj{"role": "read"}, nil)
	for _, ch := range []<-chan sent{mine, hers} { // nothing of before reached her
		if e := next(t, ch); !strings.Contains(e.data, "shared this board with Linda") || strings.Contains(e.data, `"to":`) {
			t.Fatal(e.data)
		}
	}
	comments := "/api/v1/cards/" + card.ID + "/comments"
	for _, c := range []*client{linda, bot} {
		c.ok("GET", "/api/v1/cards/"+card.Code, nil, nil)
		c.fails(403, "POST", comments, obj{"text": "x"})
		if status, _ := c.upload(card.ID, "", "a.txt", []byte("hello")); status != 403 {
			t.Fatal(status)
		}
	}
	owner.ok("PUT", at, obj{"role": "write"}, nil)
	next(t, hers)
	var said struct {
		Author struct{ Name, For, PersonID string }
	}
	board := bot.follow("?board=" + "PLANS")
	bot.ok("POST", comments, obj{"text": "x"}, &said)
	if said.Author.Name != "Codex" || said.Author.For != "Linda" || said.Author.PersonID != id {
		t.Fatalf("%+v", said)
	}
	next(t, hers)
	next(t, board)
	bot.fails(403, "DELETE", at, nil)

	// Taken off it, she hears that and nothing after it. A stream about just that board ends.
	owner.ok("DELETE", at, nil, nil)
	for _, ch := range []<-chan sent{hers, board} {
		if e := next(t, ch); !strings.Contains(e.data, "board.removed") {
			t.Fatal(e.data)
		}
	}
	ends(t, board)
	owner.ok("PATCH", "/api/v1/boards/"+b.Board.ID, obj{"name": "Still secret"}, nil)
	own := linda.board("Mine")
	if e := next(t, hers); !strings.Contains(e.data, own.Board.ID) {
		t.Fatal(e.data)
	}
	linda.fails(404, "GET", "/api/v1/cards/"+card.ID, nil)
}

func TestInvites(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	id, code := owner.invite("Noor")
	b := owner.board("Plans")
	owner.ok("PUT", "/api/v1/boards/"+b.Board.ID+"/people/"+id, obj{"role": "write"}, nil)
	if p := owner.people()["Noor"]; !p.Invited || p.InviteUntil == nil {
		t.Fatalf("%+v", p)
	}
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
	if all := in.from(home).session().People; len(all) != 1 {
		t.Fatalf("somebody who isn't here yet can be picked: %+v", all)
	}
	in.from(home).fails(404, "POST", "/api/v1/people/"+id+"/pick", nil)

	// Where people pick who they are, a name is enough.
	_, near := owner.invite("Mila")
	mila, needs := in.from(home), struct{ NeedsPassword bool }{true}
	if mila.ok("GET", "/api/v1/invites/"+near, nil, &needs); needs.NeedsPassword {
		t.Fatal("it asks for a password at home")
	}
	in.from(outside).fails(422, "POST", "/api/v1/invites/"+near+"/join", obj{"name": "Mila"})
	mila.fails(422, "POST", "/api/v1/invites/"+near+"/join", obj{"email": "mila@example.com"})
	mila.ok("POST", "/api/v1/invites/"+near+"/join", obj{"name": "Mila B", "color": "teal"}, nil)
	if me := mila.session().Person; me.Name != "Mila B" || me.Color != "teal" || me.HasPassword {
		t.Fatalf("%+v", me)
	}
	in.from(home).fails(404, "GET", "/api/v1/invites/"+near, nil)
	// Another link is for signing in from elsewhere, so that one does ask.
	var link struct{ URL string }
	owner.ok("POST", "/api/v1/people/"+mila.session().Person.ID+"/invite", nil, &link)
	near = link.URL[strings.LastIndex(link.URL, "/")+1:]
	if mila.ok("GET", "/api/v1/invites/"+near, nil, &needs); !needs.NeedsPassword {
		t.Fatal("the link to sign in doesn't ask for a password")
	}
	mila.fails(422, "POST", "/api/v1/invites/"+near+"/join", obj{"name": "Mila"})

	noor := in.from(outside)
	old := code
	var again struct{ URL string }
	owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &again)
	code = again.URL[strings.LastIndex(again.URL, "/")+1:]
	noor.fails(404, "GET", "/api/v1/invites/"+old, nil)
	var v struct{ Name, By string }
	if noor.ok("GET", "/api/v1/invites/"+code, nil, &v); v.Name != "Noor" || v.By != "Owner" {
		t.Fatalf("%+v", v)
	}
	join := "/api/v1/invites/" + code + "/join"
	noor.fails(422, "POST", join, obj{"email": "noor@example.com", "password": "short"})
	noor.fails(409, "POST", join, obj{"email": email, "password": password})
	noor.ok("POST", join, obj{"name": "Noor B", "color": "teal", "email": "noor@example.com", "password": password}, nil)
	if me := noor.session().Person; me.Name != "Noor B" || me.Color != "teal" || me.ID != id {
		t.Fatalf("%+v", me)
	}
	noor.ok("GET", "/api/v1/boards/"+"PLANS", nil, nil)
	in.from(outside).fails(404, "POST", join, obj{"email": "eve@example.com", "password": password})
	owner.fails(409, "POST", "/api/v1/people/"+id+"/invite", nil)

	// Each person resets their own password.
	owner.ok("POST", "/api/v1/password", obj{"current": password, "password": "another good one"}, nil)
	noor.want("open")

	// Whoever is removed is out at once, with their agents.
	bot, _ := in.agent(noor, "Codex")
	noor.ok("POST", "/api/v1/boards", obj{"name": "Hers", "code": "HERS"}, nil)
	card := struct{ ID string }{}
	noor.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "By Noor"}, &card)
	if p := owner.people()["Noor B"]; p.OnlyAdminOf != 1 {
		t.Fatalf("%+v", p)
	}
	noor.fails(403, "DELETE", "/api/v1/people/"+id, nil)
	streams := []<-chan sent{noor.follow(""), bot.follow("")}
	owner.fails(404, "GET", "/api/v1/boards/HERS", nil)
	owner.ok("DELETE", "/api/v1/people/"+id, nil, nil)
	for _, ch := range streams {
		for e := range ch {
			if strings.Contains(e.data, "person.") {
				t.Fatal(e.data)
			}
		}
	}
	noor.want("signed-out")
	bot.fails(401, "GET", "/api/v1/boards", nil)
	noor.fails(401, "POST", "/api/v1/session", obj{"email": "noor@example.com", "password": password})
	owner.ok("GET", "/api/v1/boards/HERS", nil, nil)
	var c struct {
		History []struct{ Actor struct{ Name string } }
	}
	if owner.ok("GET", "/api/v1/cards/"+card.ID, nil, &c); c.History[0].Actor.Name != "Noor B" {
		t.Fatalf("%+v", c)
	}
	owner.fails(409, "DELETE", "/api/v1/people/"+string(in.owner()), nil)
}

func TestInviteWithOpenIDConnect(t *testing.T) {
	p := startProvider(t)
	in := start(t, p.set)
	owner := in.setUp()
	p.visit(owner, true)
	_, code := owner.invite("Noor")
	noor := in.from(outside)
	p.invite = code
	if to := p.visit(noor, false); to != "/join/"+code+"?oidc=taken" { // it is the owner's
		t.Fatal(to)
	}
	p.subject = "noor"
	if to := p.visit(noor, false); to != "/" || noor.session().Person.Name != "Noor" {
		t.Fatal(to)
	}
	p.invite = ""
	again := in.from(outside)
	if to := p.visit(again, false); to != "/" || again.session().Person.Name != "Noor" {
		t.Fatal(to)
	}
}

func TestInvitesEnd(t *testing.T) {
	in, owner := trusting(t)
	id, code := owner.invite("Noor")
	until := owner.people()["Noor"].InviteUntil
	if at, err := time.Parse(time.RFC3339, *until); err != nil || time.Until(at) > 7*24*time.Hour || time.Until(at) < 7*24*time.Hour-time.Minute {
		t.Fatal(*until)
	}
	noor := in.from(home)
	noor.ok("GET", "/api/v1/invites/"+code, nil, nil)
	key, past := sha256.Sum256([]byte(code)), core.Now().Add(-time.Second)
	if err := in.app.DB.SetInvite(t.Context(), core.ID(id), key[:], &past, ""); err != nil {
		t.Fatal(err)
	}
	noor.fails(404, "GET", "/api/v1/invites/"+code, nil)
	noor.fails(404, "POST", "/api/v1/invites/"+code+"/join", obj{"name": "Noor", "email": "noor@example.com", "password": password})
	noor.want("who")
}

// Until somebody joins with a password, anybody at home could have picked their name.
func TestJoiningSignsOutTheOthers(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	id := linda.session().Person.ID
	other := in.from("192.168.1.31")
	other.ok("POST", "/api/v1/people/"+id+"/pick", nil, nil)
	other.want("open")
	var link struct{ URL string }
	owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &link)
	in.from(outside).ok("POST", "/api/v1/invites/"+strings.TrimPrefix(link.URL, in.url+"/join/")+"/join", obj{"email": "linda@example.com", "password": password}, nil)
	other.want("who")
	linda.want("who")
}

func TestGuessingInvites(t *testing.T) {
	in, _ := trusting(t)
	c := in.from(outside)
	for range 10 {
		c.fails(404, "GET", "/api/v1/invites/aaaa-bbbb-cccc-dddd", nil)
	}
	c.fails(429, "GET", "/api/v1/invites/aaaa-bbbb-cccc-dddd", nil)
	in.from("203.0.113.8").fails(404, "GET", "/api/v1/invites/aaaa-bbbb-cccc-dddd", nil)
}

// Whoever only signed in with a provider that isn't there any more gets a new link.
func TestLockedOut(t *testing.T) {
	p := startProvider(t)
	in, owner := trusting(t, p.set)
	owner.ok("PUT", "/api/v1/password", obj{"email": "sam@example.com", "password": password}, nil)
	id, code := owner.invite("Noor")
	noor := in.from(outside)
	p.invite, p.subject = code, "noor"
	p.visit(noor, false)
	noor.want("open")
	if owner.people()["Noor"].LockedOut {
		t.Fatal("the provider is still there")
	}
	owner.fails(409, "POST", "/api/v1/people/"+id+"/invite", nil)

	in.app.Access.Issuer = "https://another.example"
	if n := owner.people()["Noor"]; !n.LockedOut || !*n.CanSignIn {
		t.Fatalf("%+v", n)
	}
	in.from(home).fails(401, "POST", "/api/v1/people/"+id+"/pick", obj{}) // still nobody else
	var link struct{ URL string }
	owner.ok("POST", "/api/v1/people/"+id+"/invite", nil, &link)
	join := "/api/v1/invites/" + strings.TrimPrefix(link.URL, in.url+"/join/") + "/join"
	again := in.from(home)
	again.fails(422, "POST", join, obj{"name": "Noor"})
	again.ok("POST", join, obj{"email": "noor@example.com", "password": password}, nil)
	again.want("open")
	if n := owner.people()["Noor"]; n.LockedOut {
		t.Fatalf("%+v", n)
	}
	noor.want("signed-out") // where they were before
}

func TestPictures(t *testing.T) {
	in, owner := trusting(t)
	put := func(c *client, file []byte) (int, []byte) {
		t.Helper()
		var b bytes.Buffer
		w := multipart.NewWriter(&b)
		f, _ := w.CreateFormFile("file", "me.png")
		f.Write(file)
		w.Close()
		req := c.request("PUT", "/api/v1/me/picture", nil)
		req, _ = http.NewRequest("PUT", req.URL.String(), &b)
		req.Header.Set("X-Forwarded-For", c.from)
		req.Header.Set("Content-Type", w.FormDataContentType())
		res, err := c.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		var out bytes.Buffer
		out.ReadFrom(res.Body)
		return res.StatusCode, out.Bytes()
	}
	var wide bytes.Buffer
	png.Encode(&wide, image.NewRGBA(image.Rect(0, 0, 900, 300)))
	status, b := put(owner, wide.Bytes())
	var me who
	if json.Unmarshal(b, &me); status != 200 || me.Picture == "" {
		t.Fatalf("%d %s", status, b)
	}
	if status, b := put(owner, []byte("<svg/>")); status != 422 {
		t.Fatalf("%d %s", status, b)
	}
	at := "/api/v1/people/" + me.ID + "/picture/" + me.Picture
	status, head, small := in.from(home).send("GET", at, nil) // the page to pick somebody shows it
	c, _, err := image.DecodeConfig(bytes.NewReader(small))
	if status != 200 || head.Get("Content-Type") != "image/jpeg" || err != nil || c.Width != c.Height {
		t.Fatal(status, head, err, c)
	}
	in.from(outside).fails(401, "GET", at, nil)
	owner.ok("DELETE", "/api/v1/me/picture", nil, nil)
	owner.fails(404, "GET", at, nil)
}

// Whoever falls behind too far has missed who was taken off a board.
func TestSharingAfterMissedEvents(t *testing.T) {
	address := dbtest.URL(t)
	in, owner := trusting(t, func(c *config.Config) { c.Database = address })
	linda := in.linda()
	b, at := owner.board("Plans"), ""
	at = "/api/v1/boards/" + b.Board.ID + "/people/" + linda.session().Person.ID
	owner.ok("PUT", at, obj{"role": "read"}, nil)
	hers, board := linda.follow(""), linda.follow("?board="+b.Board.ID)

	db, err := database.Open(t.Context(), address)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err := db.Load(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{"DELETE FROM board_people WHERE role = 'read'", "UPDATE streams SET seq = seq + 5"} {
		if _, err := tx.ExecContext(t.Context(), q); err != nil {
			t.Fatal(err)
		}
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	owner.ok("PATCH", "/api/v1/boards/"+b.Board.ID, obj{"name": "Secret"}, nil)
	for _, ch := range []<-chan sent{hers, board} {
		if e := next(t, ch); e.event != "reset" {
			t.Fatalf("%+v", e)
		}
	}
	ends(t, board)
	own := linda.board("Mine")
	if e := next(t, hers); !strings.Contains(e.data, own.Board.ID) {
		t.Fatal(e.data)
	}

	// What came with the gap doesn't follow the reset, which already says to start over.
	if tx, err = db.Load(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.ExecContext(t.Context(), "UPDATE streams SET seq = seq + 5"); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	linda.ok("PATCH", "/api/v1/boards/"+own.Board.ID, obj{"name": "Before"}, nil)
	if e := next(t, hers); e.event != "reset" {
		t.Fatalf("%+v", e)
	}
	linda.ok("PATCH", "/api/v1/boards/"+own.Board.ID, obj{"name": "After"}, nil)
	if e := next(t, hers); !strings.Contains(e.data, `"After"`) {
		t.Fatalf("%+v", e)
	}
}

func TestAgentsHearWhatTheyMayDoOnABoard(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	b := owner.board("Plans")
	bot, _ := in.agent(linda, "Codex")
	type board struct {
		ReadOnly bool
		People   []string
	}
	for _, role := range []string{"read", "write"} {
		owner.ok("PUT", "/api/v1/boards/"+b.Board.ID+"/people/"+linda.session().Person.ID, obj{"role": role}, nil)
		var one board
		var all struct{ Boards []board }
		m := bot.mcp("2026-07-28")
		m.call("get_board", obj{"boardId": b.Board.ID}, &one)
		m.call("list_boards", nil, &all)
		for _, v := range append(all.Boards, one) {
			if v.ReadOnly != (role == "read") || len(v.People) != 2 {
				t.Errorf("%s: %+v", role, v)
			}
		}
	}
}

func TestQuiet(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	recap := func(c *client) bool {
		var s struct{ Person struct{ Recap bool } }
		c.ok("GET", "/api/v1/session", nil, &s)
		return s.Person.Recap
	}
	if !recap(owner) || !recap(linda) {
		t.Fatal("the message is on at first")
	}
	linda.ok("PATCH", "/api/v1/me", obj{"recap": false}, nil)
	linda.ok("PATCH", "/api/v1/me", obj{"color": "teal"}, nil) // this leaves it alone
	if recap(linda) || !recap(owner) {
		t.Fatal("it is off for her only")
	}
	linda.ok("PATCH", "/api/v1/me", obj{"recap": true}, nil)
	if !recap(linda) {
		t.Fatal("it is on again")
	}
}

func TestGravatar(t *testing.T) {
	var asked atomic.Int32
	var wide bytes.Buffer
	png.Encode(&wide, image.NewRGBA(image.Rect(0, 0, 900, 300)))
	// The hash of sam@example.com.
	hash := fmt.Sprintf("%x", sha256.Sum256([]byte("sam@example.com")))
	elsewhere := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Error("it followed to another place")
	}))
	defer elsewhere.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked.Add(1)
		if r.UserAgent() != "boardie" || r.URL.Query().Get("d") != "404" || strings.Contains(r.URL.String(), "@") {
			t.Errorf("%v %v", r.URL, r.Header)
		}
		of := func(email string) string { return fmt.Sprintf("/avatar/%x", sha256.Sum256([]byte(email))) }
		switch r.URL.Path {
		case "/avatar/" + hash:
			w.Write(wide.Bytes())
		case of("moved@example.com"):
			http.Redirect(w, r, elsewhere.URL, http.StatusFound)
		case of("page@example.com"):
			w.Write([]byte("<html>"))
		case of("huge@example.com"):
			w.Write(make([]byte, 6<<20))
		default:
			http.NotFound(w, r)
		}
	}))
	in, owner := trusting(t, func(c *config.Config) { c.Gravatar = srv.URL + "/avatar/" })
	at := "/api/v1/me/picture/gravatar"
	owner.fails(422, "POST", at, obj{}) // no address to use
	owner.fails(422, "POST", at, obj{"email": "sam"})
	if asked.Load() != 0 {
		t.Fatal("it asked without an address")
	}
	var me who
	owner.ok("POST", at, obj{"email": " Sam@Example.com "}, &me)
	if me.Picture == "" {
		t.Fatal(me)
	}
	status, _, small := owner.send("GET", "/api/v1/people/"+me.ID+"/picture/"+me.Picture, nil)
	if c, _, err := image.DecodeConfig(bytes.NewReader(small)); status != 200 || err != nil || c.Width != c.Height {
		t.Fatal(status, err, c)
	}
	if said := owner.fails(422, "POST", at, obj{"email": "nobody@example.com"}); !strings.Contains(said, "no picture for nobody@example.com") {
		t.Fatal(said)
	}
	owner.fails(422, "POST", at, obj{"email": "page@example.com"})
	owner.fails(422, "POST", at, obj{"email": "huge@example.com"})
	owner.fails(424, "POST", at, obj{"email": "moved@example.com"})
	if now := owner.session().Person.Picture; now != me.Picture {
		t.Fatal("a failure changed the picture", now)
	}
	// With an account, its own address is used.
	owner.ok("PUT", "/api/v1/password", obj{"email": "sam@example.com", "password": "long enough 1"}, nil)
	owner.ok("POST", at, obj{}, nil)
	in.from(outside).fails(401, "POST", at, obj{"email": "sam@example.com"})
	srv.Close()
	owner.fails(424, "POST", at, obj{})
}

// Whoever is signed in could try the password of somebody else, and leave out the cookie that
// says so to seem new each time.
func TestAttemptsCountForThePerson(t *testing.T) {
	in, owner := trusting(t)
	owner.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
	right, wrong := obj{"email": email, "password": password}, obj{"email": email, "password": "wrong password"}
	id, code := owner.invite("Linda")
	member := in.from("198.51.100.4")
	member.ok("POST", "/api/v1/invites/"+code+"/join", obj{"email": "linda@example.com", "password": password}, nil)
	picked := in.from("192.168.1.31")
	picked.ok("POST", "/api/v1/people", obj{"name": "Noor"}, nil)

	for name, c := range map[string]*client{"with a password": member, "without one": picked} {
		at, _ := url.Parse(in.url)
		last := 0
		for range 25 {
			var keep []*http.Cookie
			for _, k := range c.http.Jar.Cookies(at) {
				if !strings.HasSuffix(k.Name, "-known") {
					keep = append(keep, k)
				}
			}
			c.http.Jar, _ = cookiejar.New(nil)
			c.http.Jar.SetCookies(at, keep)
			c.ok("GET", "/api/v1/session", nil, nil) // a new cookie
			last, _, _ = c.send("POST", "/api/v1/session", wrong)
		}
		if last != 429 {
			t.Errorf("somebody %s has attempts without end: %d", name, last)
		}
	}

	// Nobody else loses theirs, and another browser of the same person doesn't have more.
	owner.ok("DELETE", "/api/v1/session", nil, nil)
	owner.ok("POST", "/api/v1/session", right, nil)
	if owner.session().Person.ID == id {
		t.Fatal("it is Linda")
	}
}
