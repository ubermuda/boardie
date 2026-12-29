package app_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// secret is in everything that the first team writes, so it shows where any of that ends up.
const secret = "zebra"

// team is one team of a shared install: its owner, somebody they invited, and an agent.
type team struct {
	owner, other, bot *client
	board             boardView
	ids               map[string]string // of one thing of each kind
}

func shared(t *testing.T, change ...func(*config.Config)) *install {
	port, mails := mailbox(t)
	in := start(t, append([]func(*config.Config){func(c *config.Config) {
		c.Teams, c.SMTP = true, config.SMTP{Host: "127.0.0.1", Port: port, From: "Boardie <boardie@example.com>"}
	}}, change...)...)
	in.mails = mails
	return in
}

var sixDigits = regexp.MustCompile(`(?m)^(\d{6})\r?$`)

// code waits for the next email, which has to have a code, and be for this address.
func (in *install) code(to string) string {
	in.t.Helper()
	m := nextMail(in.t, in.mails)
	code := sixDigits.FindStringSubmatch(m)
	if code == nil || !strings.Contains(m, "To: <"+to+">") || !regexp.MustCompile(regexp.QuoteMeta(in.url)+`/(join/[\w-]+|settings)#code=`+code[1]+`&email=`+regexp.QuoteMeta(url.QueryEscape(to))).MatchString(m) {
		in.t.Fatalf("no code for %s in %s", to, m)
	}
	return code[1]
}

// confirm does what adds an email address, twice: the second time with the code from the email.
func (c *client) confirm(method, path string, body obj) {
	c.in.t.Helper()
	var v struct{ Emailed bool }
	if c.ok(method, "/api/v1"+path, body, &v); !v.Emailed {
		c.in.t.Fatal("the address wasn't asked to be confirmed")
	}
	body["emailCode"] = c.in.code(body["email"].(string))
	if c.ok(method, "/api/v1"+path, body, &v); v.Emailed {
		c.in.t.Fatal("the code didn't work")
	}
}

// come uses an invite.
func (in *install) come(code, name string) *client {
	in.t.Helper()
	c := in.from(outside)
	c.confirm("POST", "/invites/"+code+"/join", obj{"name": name, "email": strings.ReplaceAll(name, " ", ".") + "@example.com", "password": password})
	return c
}

func (in *install) addTeam(name string) (link string, err error) {
	if in.other != nil {
		return in.command(in.app.Config, "add-team", name)
	}
	_, link, err = in.app.Access.AddTeam(in.t.Context(), name)
	return link, err
}

func (in *install) resetLink(email string) (string, error) {
	if in.other != nil {
		return in.command(in.app.Config, "reset-password", email)
	}
	return in.app.Access.NewResetLink(in.t.Context(), email)
}

func (in *install) newTeam(name string) *client {
	in.t.Helper()
	link, err := in.addTeam(name)
	if err != nil {
		in.t.Fatal(err)
	}
	return in.come(link[strings.LastIndex(link, "/")+1:], name)
}

// team makes a team with one of everything.
func (in *install) team(word string) *team {
	in.t.Helper()
	v := &team{owner: in.newTeam(word + " Ann"), ids: map[string]string{}}
	id := func(what, method, path string, body any) string {
		in.t.Helper()
		var is thing
		v.owner.ok(method, "/api/v1"+path, body, &is)
		v.ids[what] = is.ID
		return is.ID
	}
	_, code := v.owner.invite(word + " Bo")
	v.other = in.come(code, word+" Bo")
	v.ids["person"], v.ids["owner"] = v.other.session().Person.ID, v.owner.session().Person.ID
	v.ids["invited"], _ = v.owner.invite(word + " Cy")
	v.bot, v.ids["agent"] = in.agent(v.owner, word+" bot")

	v.board = v.owner.board(word + " plans")
	v.ids["board"], v.ids["list"] = v.board.Board.ID, v.board.Lists[0].ID
	v.owner.ok("PATCH", "/api/v1/boards/"+v.ids["board"], obj{"code": strings.ToUpper(word)}, nil)
	v.owner.ok("PUT", "/api/v1/boards/"+v.ids["board"]+"/people/"+v.ids["person"], obj{"role": "write"}, nil)
	card := id("card", "POST", "/lists/"+v.ids["list"]+"/cards", obj{"title": word + " card", "description": word + " first"})
	v.owner.ok("PATCH", "/api/v1/cards/"+card, obj{"description": word + " second", "assignee": word + " bot"}, nil)
	id("checklist", "POST", "/cards/"+card+"/checklists", obj{"name": word + " checklist"})
	id("item", "POST", "/checklists/"+v.ids["checklist"]+"/items", obj{"text": word + " item"})
	id("link", "POST", "/cards/"+card+"/links", obj{"url": "https://example.com/" + word, "name": word + " link"})
	id("comment", "POST", "/cards/"+card+"/comments", obj{"text": word + " comment"})
	status, file := v.owner.upload(card, "", word+".png", picture(400, 300))
	if status != 201 && status != 200 {
		in.t.Fatal(status)
	}
	v.ids["attachment"] = file.ID
	gone := id("archived", "POST", "/lists/"+v.ids["list"]+"/cards", obj{"title": word + " old card"})
	v.owner.ok("POST", "/api/v1/cards/"+gone+"/archive", nil, nil)
	var c struct {
		History []struct {
			ID          string
			HasPrevious bool
		}
	}
	v.owner.ok("GET", "/api/v1/cards/"+card, nil, &c)
	for _, h := range c.History {
		if h.HasPrevious {
			v.ids["history"] = h.ID
		}
	}
	if v.ids["history"] == "" {
		in.t.Fatalf("%+v", c)
	}
	var me who
	v.other.setPicture(picture(60, 60), &me)
	v.ids["version"] = me.Picture
	return v
}

func (c *client) setPicture(data []byte, into *who) {
	c.in.t.Helper()
	var body bytes.Buffer
	f := multipart.NewWriter(&body)
	w, _ := f.CreateFormFile("file", "me.png")
	w.Write(data)
	f.Close()
	req := c.request("PUT", "/api/v1/me/picture", nil)
	req.Body, req.ContentLength = io.NopCloser(&body), int64(body.Len())
	req.Header.Set("Content-Type", f.FormDataContentType())
	res, err := c.http.Do(req)
	if err != nil {
		c.in.t.Fatal(err)
	}
	defer res.Body.Close()
	if err := json.NewDecoder(res.Body).Decode(into); err != nil || into.Picture == "" {
		c.in.t.Fatal(res.Status, err)
	}
}

// all is everything that a team can see of itself, to compare it later.
func (v *team) all() string {
	var out strings.Builder
	for _, c := range []*client{v.owner, v.other} {
		for _, path := range []string{"/boards", "/boards/" + v.ids["board"] + "?include=descriptions&include=comments", "/boards/" + v.ids["board"] + "/activity", "/cards/" + v.ids["card"], "/cards/" + v.ids["archived"], "/archive", "/people", "/agents", "/settings/sign-in"} {
			_, _, b := c.send("GET", "/api/v1"+path, nil)
			out.WriteString(path + "\n" + string(b) + "\n")
		}
	}
	return out.String()
}

// kinds says what an {id} in a path is, by what comes before it.
var kinds = map[string]string{"agents": "agent", "attachments": "attachment", "boards": "board", "cards": "card", "checklists": "checklist", "comments": "comment", "history": "history", "items": "item", "links": "link", "lists": "list", "people": "person"}

const nothing = "0197b2c4-5d6e-7f80-9a1b-2c3d4e5f6071" // an ID that is nobody's

// fill puts the right IDs in a path, or the one that is nobody's.
func (v *team) fill(t *testing.T, path string, real bool) string {
	parts := strings.Split(path, "/")
	for i, p := range parts {
		if !strings.HasPrefix(p, "{") {
			continue
		}
		kind := strings.Trim(p, "{}")
		if kind == "id" {
			kind = kinds[parts[i-1]]
		}
		if v.ids[kind] == "" {
			t.Fatalf("what is %s in %s? Add it to kinds, and to what a team has", p, path)
		}
		if parts[i] = v.ids[kind]; !real && kind != "version" {
			parts[i] = nothing
		}
	}
	return strings.Join(parts, "/")
}

// Whatever somebody calls with an ID of another team, the answer is the same as for an ID that
// doesn't exist. This goes through the whole API, so what is added later is tried too.
func TestTeamsCantReachEachOther(t *testing.T) {
	in := shared(t)
	us, them := in.team(secret), in.team("yak")
	before := us.all()
	if !strings.Contains(before, secret+" second") || !strings.Contains(before, secret+" comment") {
		t.Fatal("the test doesn't see what it compares:", before)
	}
	live := them.owner.follow("")
	visitors := map[string]*client{"their owner": them.owner, "somebody they invited": them.other, "their agent": them.bot}

	// Not by ID. The codes of invites and of agents that ask to connect are secrets
	// themselves, and questions only come from where nobody signs in.
	apart := []string{"/invites/{code}", "/approvals/{id}", "/people/asks/{id}", "/people/{id}/pick"}
	tried := 0
	in.operations(t, nothing, func(method, path string, body any) {
		if !strings.Contains(path, "{") || slices.ContainsFunc(apart, func(p string) bool { return strings.Contains(path, p) }) {
			return
		}
		tried++
		if b, ok := body.(obj); ok {
			delete(b, "after") // not together with first
			delete(b, "replace")
			delete(b, "color")
			for k, v := range map[string]any{"code": "XY", "assignee": "me", "url": "https://example.com"} {
				if b[k] != nil {
					b[k] = v
				}
			}
			if strings.HasSuffix(path, "/activity/seen") {
				b["after"] = 0
			}
		}
		for who, c := range visitors {
			status, _, answer := c.send(method, us.fill(t, path, true), body)
			same, _, other := c.send(method, us.fill(t, path, false), body)
			if status != same || !bytes.Equal(answer, other) {
				t.Errorf("%s %s by %s: %d %.200q, but for nothing %d %.200q", method, path, who, status, answer, same, other)
			}
			if status < 400 || status >= 500 {
				t.Errorf("%s %s by %s: %d %.200q", method, path, who, status, answer)
			}
			// Refused for another reason, it would say nothing about teams.
			if who == "their owner" && status != 404 && !strings.HasSuffix(path, "/attachments") {
				t.Errorf("%s %s by %s: %d %.200q, want 404", method, path, who, status, answer)
			}
		}
	})
	if tried < 40 {
		t.Fatalf("only %d calls were tried", tried)
	}
	if status, _ := them.owner.upload(us.ids["card"], "", "x.png", picture(10, 10)); status != 404 {
		t.Errorf("attaching a file: %d", status)
	}
	// It works for the team itself, so the IDs were right.
	for _, path := range []string{"/boards/{id}", "/boards/{id}/activity", "/cards/{id}", "/cards/{id}/history", "/lists/{id}/cards", "/attachments/{id}/file", "/attachments/{id}/preview", "/history/{id}/description", "/people/{id}/picture/{version}"} {
		us.owner.ok("GET", us.fill(t, "/api/v1"+path, true), nil, nil)
	}

	// Things of another team inside what somebody sends, together with their own.
	mine, his := them.ids, us.ids
	for _, c := range visitors {
		for _, x := range []struct {
			method, path string
			body         any
		}{
			{"POST", "/cards/" + mine["card"] + "/move", obj{"listId": his["list"]}},
			{"POST", "/cards/" + mine["card"] + "/move", obj{"listId": mine["list"], "after": his["card"]}},
			{"POST", "/cards/" + his["card"] + "/move", obj{"listId": mine["list"]}},
			{"POST", "/lists/" + mine["list"] + "/move", obj{"after": his["list"]}},
			{"POST", "/lists/" + mine["list"] + "/cards", obj{"title": "x", "after": his["card"]}},
			{"POST", "/lists/" + mine["list"] + "/cards", obj{"title": "x", "assignee": his["person"]}},
			{"POST", "/lists/" + mine["list"] + "/cards", obj{"title": "x", "assignee": his["agent"]}},
			{"PATCH", "/cards/" + mine["card"], obj{"assignee": his["person"]}},
			{"PATCH", "/cards/" + mine["card"], obj{"assignee": his["agent"]}},
			{"PATCH", "/cards/" + mine["card"], obj{"assignee": secret + " Bo"}},
			{"PATCH", "/cards", obj{"cards": []any{obj{"card": mine["card"], "title": "x"}, obj{"card": his["card"], "title": "x"}}}},
			{"PATCH", "/cards", obj{"cards": []any{obj{"card": his["card"], "comment": "x"}}}},
			{"PATCH", "/cards", obj{"cards": []any{obj{"card": mine["card"], "listId": his["list"]}}}},
			{"PUT", "/boards/" + mine["board"] + "/people/" + his["person"], obj{"role": "read"}},
			{"PUT", "/boards/" + mine["board"] + "/people/" + his["owner"], obj{"role": "admin"}},
			{"PUT", "/boards/" + mine["board"] + "/people/" + his["invited"], obj{"role": "read"}},
			{"PUT", "/boards/" + his["board"] + "/people/" + mine["person"], obj{"role": "admin"}},
			{"GET", "/cards?text=" + secret + "&board=" + his["board"], nil},
			{"GET", "/events?board=" + his["board"], nil},
			{"GET", "/events?board=" + strings.ToUpper(secret), nil},
			{"GET", "/boards/" + strings.ToUpper(secret), nil},
			{"GET", "/cards/" + strings.ToUpper(secret) + "-1", nil},
			{"GET", "/b/" + strings.ToUpper(secret), nil},
			{"POST", "/password", obj{"current": password, "password": password, "pauseAgents": []string{his["agent"]}}},
			{"POST", "/boards", obj{"name": "x", "id": his["board"]}},
			{"POST", "/lists/" + mine["list"] + "/cards", obj{"title": "x", "id": his["card"]}},
			{"POST", "/cards/" + mine["card"] + "/comments", obj{"text": "x", "id": his["comment"]}},
			{"POST", "/cards/" + mine["card"] + "/links", obj{"url": "https://example.com/x", "name": "x", "id": his["link"]}},
		} {
			status, _, answer := c.send(x.method, "/api/v1"+x.path, x.body)
			if status < 400 || status >= 500 || strings.Contains(strings.ReplaceAll(string(answer), secret+" Bo", ""), secret) {
				t.Errorf("%s %s %v: %d %s", x.method, x.path, x.body, status, answer)
			}
		}
		// What lists things has only their own.
		for _, path := range []string{"/api/v1/session", "/api/v1/boards", "/api/v1/people", "/api/v1/agents", "/api/v1/archive", "/api/v1/cards?text=" + secret, "/", "/b/" + strings.ToUpper(secret), "/b/" + strings.ToUpper(secret) + "-1"} {
			if _, _, answer := c.send("GET", path, nil); strings.Contains(strings.ToLower(string(answer)), secret) {
				t.Errorf("GET %s: %s", path, answer)
			}
		}
	}

	if now := us.all(); steady(now) != steady(before) {
		t.Errorf("something changed:\n%s\n\nwas\n%s", now, before)
	}

	// The first team works on, and the second one hears nothing of it.
	us.owner.ok("POST", "/api/v1/cards/"+his["card"]+"/working", obj{}, nil)
	us.owner.ok("POST", "/api/v1/cards/"+his["card"]+"/comments", obj{"text": secret + " news"}, nil)
	us.owner.ok("PATCH", "/api/v1/me", obj{"name": secret + " Annie"}, nil)
	us.owner.invite(secret + " Di")
	us.owner.ok("PATCH", "/api/v1/me", obj{"name": secret + " Ann"}, nil)
	them.owner.ok("PATCH", "/api/v1/cards/"+mine["card"], obj{"title": "the end"}, nil)
	for {
		e := next(t, live)
		if strings.Contains(e.data, secret) || strings.Contains(e.data, his["owner"]) {
			t.Fatal(e)
		}
		if strings.Contains(e.data, "the end") {
			break
		}
	}
}

// The same for every MCP tool.
func TestTeamsCantReachEachOtherOverMCP(t *testing.T) {
	in := shared(t)
	us, them := in.team(secret), in.team("yak")
	before := us.all()
	m := them.bot.mcp("2025-11-25")
	list, err := m.s.ListTools(t.Context(), &mcp.ListToolsParams{})
	if err != nil {
		t.Fatal(err)
	}
	props := map[string]string{"boardId": "board", "cardId": "card", "listId": "list", "checklistId": "checklist", "itemId": "item", "linkId": "link", "commentId": "comment", "attachmentId": "attachment", "historyId": "history"}
	tried := 0
	for _, tool := range list.Tools {
		var schema struct {
			Properties map[string]json.RawMessage
			Required   []string
		}
		b, _ := json.Marshal(tool.InputSchema)
		if err := json.Unmarshal(b, &schema); err != nil {
			t.Fatal(err)
		}
		args := func(id func(kind string) string) (all []map[string]any) {
			one := map[string]any{}
			for _, name := range schema.Required {
				switch kind := props[name]; {
				case kind != "":
					one[name] = id(kind)
				case name == "cards":
					one[name] = []any{obj{"cardId": id("card"), "comment": "x"}}
				case name == "url":
					one[name] = "https://example.com"
				default:
					one[name] = "x"
				}
			}
			if _, ok := schema.Properties["title"]; ok {
				one["title"] = "x"
			}
			if tool.Name == "find_cards" {
				one["boardId"] = id("board")
			}
			if _, ok := one["type"]; ok {
				for _, kind := range []string{"card", "list", "board"} {
					all = append(all, map[string]any{"type": kind, "id": id(kind)})
				}
				return all
			}
			return []map[string]any{one}
		}
		real, none := args(func(kind string) string { return us.ids[kind] }), args(func(string) string { return nothing })
		for i := range real {
			r, text := m.try(tool.Name, real[i])
			if strings.Contains(text, secret) {
				t.Errorf("%s: %s", tool.Name, text)
			}
			if fmt.Sprint(real[i]) == fmt.Sprint(none[i]) {
				if tool.Name != "list_boards" && tool.Name != "list_archive" && tool.Name != "create_board" && tool.Name != "assigned_cards" {
					t.Errorf("%s takes no ID that this test knows: %v", tool.Name, real[i])
				}
				continue
			}
			tried++
			if _, other := m.try(tool.Name, none[i]); !r.IsError || !strings.Contains(text, "doesn’t exist") || text != other {
				t.Errorf("%s %v: %q, but for nothing %q", tool.Name, real[i], text, other)
			}
		}
	}
	if tried < 25 {
		t.Fatalf("only %d calls were tried", tried)
	}
	// By code, which looks the same in every team.
	for _, code := range []string{strings.ToUpper(secret), strings.ToUpper(secret) + "-1"} {
		tool, name := "get_board", "boardId"
		if strings.Contains(code, "-") {
			tool, name = "get_card", "cardId"
		}
		m.fails("doesn’t exist", tool, map[string]any{name: code})
		us.bot.mcp("2025-11-25").call(tool, map[string]any{name: code}, nil)
	}
	if now := us.all(); steady(now) != steady(before) {
		t.Errorf("something changed:\n%s\n\nwas\n%s", now, before)
	}
}

var lately = regexp.MustCompile(`,"lastActiveAt":"[^"]*"`)

// steady leaves out when somebody was last there.
func steady(all string) string { return lately.ReplaceAllString(all, "") }

// Two teams can use the same names and codes, and each owner is one only for their own.
func TestTeamsLiveSideBySide(t *testing.T) {
	in := shared(t)
	ann, bob := in.newTeam("Ann"), in.newTeam("Bob")
	for _, c := range []*client{ann, bob} {
		if s := c.session(); s.State != "open" || !s.Person.Owner || s.AskLocal {
			t.Fatalf("%+v", s)
		}
		c.ok("POST", "/api/v1/boards", obj{"name": "Home", "code": "HOME"}, nil)
		c.invite("Linda")
		in.agent(c, "Codex")
		if n := len(c.people()); n != 2 {
			t.Fatalf("%d people", n)
		}
	}
	// An address signs in to one team.
	_, code := bob.invite("Noor")
	noor := in.from(outside)
	noor.ok("POST", "/api/v1/invites/"+code+"/join", obj{"name": "Noor", "email": "Ann@example.com", "password": password}, nil)
	if m := nextMail(t, in.mails); sixDigits.MatchString(m) || !strings.Contains(m, "already sign in") {
		t.Fatal(m)
	}

	// Whose invite it is. The first person of a team joins nobody.
	var v struct{ Name, By string }
	in.from(outside).ok("GET", "/api/v1/invites/"+code, nil, &v)
	if v.Name != "Noor" || v.By != "Bob" {
		t.Fatalf("%+v", v)
	}
	link, err := in.addTeam("Cleo")
	if err != nil {
		t.Fatal(err)
	}
	v.By = ""
	in.from(outside).ok("GET", "/api/v1/invites/"+link[strings.LastIndex(link, "/")+1:], nil, &v)
	if v.Name != "Cleo" || v.By != "" {
		t.Fatalf("%+v", v)
	}
	// Removing somebody gives their boards to the owner of their own team.
	noor = in.come(code, "Noor")
	noor.ok("POST", "/api/v1/boards", obj{"name": "Hers", "code": "HERS"}, nil)
	bob.ok("DELETE", "/api/v1/people/"+noor.session().Person.ID, nil, nil)
	bob.ok("GET", "/api/v1/boards/HERS", nil, nil)
	ann.fails(404, "GET", "/api/v1/boards/HERS", nil)
}

func second(_, code string) string { return code }

// What is about the whole install is nobody's who signs in, and nobody gets in without an invite.
func TestSharedInstallIsNobodys(t *testing.T) {
	in := shared(t)
	near := in.from(home)
	near.want("signed-out") // not setup, although it is empty
	ann := in.newTeam("Ann")
	near.want("signed-out")
	if s := near.session(); s.People != nil || s.NoPassword {
		t.Fatalf("%+v", s)
	}
	bo := in.come(second(ann.invite("Bo")), "Bo")
	bot, _ := in.agent(ann, "Codex")
	// Not refused, but not there at all: for strangers, for the owner of a team, and for anybody else.
	for _, c := range []*client{near, in.from(outside), ann, bo, bot} {
		for _, x := range []struct {
			method, path string
			body         any
		}{
			{"POST", "/setup", obj{"email": email, "password": password}},
			{"POST", "/setup/skip", obj{"hiddenIsLocal": true}},
			{"POST", "/people", obj{"name": "Eve"}},
			{"POST", "/people/" + ann.session().Person.ID + "/pick", obj{}},
			{"POST", "/me/ask", nil},
			{"GET", "/people/asks", nil},
			{"POST", "/people/asks/" + nothing, obj{"allow": true}},
			{"PATCH", "/settings/sign-in", obj{"localSignIn": "skip"}},
			{"PATCH", "/settings/sign-in", obj{"hiddenIsLocal": true}},
			{"GET", "/updates", nil},
			{"PATCH", "/updates", obj{"daily": true}},
			{"POST", "/updates/check", nil},
			{"POST", "/updates/dismiss", obj{"version": "1.0.0"}},
		} {
			c.fails(404, x.method, "/api/v1"+x.path, x.body)
		}
	}
	if n := len(ann.people()); n != 2 {
		t.Fatalf("%d people", n)
	}
	// Nor by way of something else, and before an email is sent.
	ann.fails(403, "PUT", "/api/v1/password", obj{"email": "eve@example.com", "password": password, "localSignIn": "skip"})
	var how obj
	near2 := in.from(home)
	near2.ok("POST", "/api/v1/session", obj{"email": "ann@example.com", "password": password}, nil)
	near2.ok("GET", "/api/v1/settings/sign-in", nil, &how)
	if how["localSignIn"] != "ask" || how["local"] != false || how["hiddenIsLocal"] != false || how["notLocal"] != nil {
		t.Fatal(how)
	}

	// A link for a password is for one person.
	if _, err := in.resetLink(""); core.KindOf(err) != core.KindInvalid {
		t.Fatal(err)
	}
	link, err := in.resetLink("ann@example.com")
	if err != nil {
		t.Fatal(err)
	}
	_, token, _ := strings.Cut(link, "#")
	near.ok("POST", "/api/v1/password/reset", obj{"token": token, "password": "another good one"}, nil)
	ann.want("signed-out")
}

// Turning it on or off later would mix people up, so the server doesn't start then.
func TestTeamsAreChosenAtTheStart(t *testing.T) {
	again := func(in *install, teams bool) error {
		c := in.app.Config
		c.Teams = teams
		if in.other != nil {
			c.SMTP = config.SMTP{Host: "127.0.0.1", Port: 25, From: "boardie@example.com"} // needed with teams
			_, err := in.command(c, "reset-password", "nobody@example.com")
			if err == nil || strings.Contains(err.Error(), "Nobody here") {
				return nil
			}
			return err
		}
		a, err := app.New(t.Context(), c, "test")
		if err == nil {
			a.Close()
		}
		return err
	}
	one, several := start(t), shared(t)
	for _, teams := range []bool{true, false} {
		if err := again(one, teams); err != nil {
			t.Fatal("an empty database works with both:", err)
		}
	}
	if _, err := one.addTeam("Ann"); core.KindOf(err) != core.KindInvalid {
		t.Fatal(err)
	}
	owner := one.setUp()
	owner.invite("Linda")
	several.newTeam("Ann")
	if again(one, false) != nil || again(several, true) != nil {
		t.Fatal("it doesn't start again")
	}
	if err := again(one, true); err == nil || !strings.Contains(err.Error(), "BOARDIE_TEAMS") {
		t.Fatal(err)
	}
	if err := again(several, false); err == nil || !strings.Contains(err.Error(), "BOARDIE_TEAMS") {
		t.Fatal(err)
	}
}

// Somebody on a full board can still change what they do there, or leave. An invite that
// wasn't used counts too.
func TestABoardCanBeFull(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.BoardPeople = 3 })
	ann := in.newTeam("Ann")
	boID, code := ann.invite("Bo")
	bo := in.come(code, "Bo")
	cyID, _ := ann.invite("Cy")
	dee, _ := ann.invite("Dee")
	b := "/api/v1/boards/" + ann.board("Plans").Board.ID + "/people/"
	ann.ok("PUT", b+boID, obj{"role": "read"}, nil)
	ann.ok("PUT", b+cyID, obj{"role": "read"}, nil)
	ann.fails(409, "PUT", b+dee, obj{"role": "read"})
	ann.ok("PUT", b+boID, obj{"role": "write"}, nil)
	bo.ok("DELETE", b+boID, nil, nil)
	ann.ok("PUT", b+dee, obj{"role": "read"}, nil)
}

// What is told about Boardie leaves out what only somebody who runs their own can do.
func TestGuidesForTeams(t *testing.T) {
	one, several := start(t), shared(t)
	about := func(in *install) (guide, reference string) {
		_, _, b := in.from(outside).send("GET", "/api", nil)
		_, _, doc := in.from(outside).send("GET", "/api/openapi.json", nil)
		return read(t, in.url+"/agents.md"), string(b) + string(doc)
	}
	guide, reference := about(one)
	theirs, short := about(several)
	if !strings.Contains(guide, "local network") || strings.Contains(theirs, "local network") {
		t.Error(theirs)
	}
	for _, s := range []string{"New versions", "/updates/check", "/setup/skip", "/people/asks", "/people/{id}/pick", "Turn sign-in on the local network"} {
		if !strings.Contains(reference, s) || strings.Contains(short, s) {
			t.Errorf("%s: %v with one team, %v with several", s, strings.Contains(reference, s), strings.Contains(short, s))
		}
	}
	if !strings.Contains(short, "/settings/sign-in") || !strings.Contains(short, "list-people") {
		t.Error("too much is gone")
	}
}
