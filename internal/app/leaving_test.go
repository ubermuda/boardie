package app_test

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"io"
	"maps"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// download returns the files in somebody's zip.
func (c *client) download() map[string]string {
	c.in.t.Helper()
	status, h, b := c.send("GET", "/api/v1/me/export", nil)
	if status != 200 || h.Get("Content-Type") != "application/zip" {
		c.in.t.Fatalf("%d %.300s", status, b)
	}
	z, err := zip.NewReader(bytes.NewReader(b), int64(len(b)))
	if err != nil {
		c.in.t.Fatal(err)
	}
	all := map[string]string{}
	for _, f := range z.File {
		r, err := f.Open()
		if err != nil {
			c.in.t.Fatal(err)
		}
		text, err := io.ReadAll(r)
		if err != nil {
			c.in.t.Fatal(err)
		}
		all[f.Name] = string(text)
		if strings.HasSuffix(f.Name, ".json") && !json.Valid(text) {
			c.in.t.Fatalf("%s isn't JSON: %s", f.Name, text)
		}
	}
	return all
}

func TestDownloadYourData(t *testing.T) {
	in := shared(t)
	us, them := in.team(secret), in.team("yak")
	us.owner.board("Private") // of the owner, and nobody else's
	for _, name := range []string{"../../evil.txt", "CON", "a:b?.txt", "A-b-.txt", "a:b?.txt"} {
		if status, _ := us.owner.upload(us.ids["card"], "", name, []byte(name)); status != 201 && status != 200 {
			t.Fatal(status)
		}
	}
	us.owner.ok("POST", "/api/v1/cards/"+us.ids["card"]+"/links", obj{"url": "https://example.com/plan", "name": "The plan"}, nil)
	all := us.other.download()
	names := slices.Sorted(maps.Keys(all))
	const at = "ZEBRA zebra plans/"
	want := []string{"account.json", "picture.jpg"}
	for _, n := range []string{"board.json", "board.md", "files/ZEBRA-1 CON", "files/ZEBRA-1 a-b-.txt", "files/ZEBRA-1 A-b- (2).txt", "files/ZEBRA-1 a-b- (3).txt", "files/ZEBRA-1 evil.txt", "files/ZEBRA-1 zebra.png"} {
		want = append(want, at+n)
	}
	slices.Sort(want)
	// Which of those with the same name gets a number goes by when they were added.
	if !slices.Equal(names, want) {
		t.Fatalf("got %q, want %q", names, want)
	}
	same(t, all[at+"files/ZEBRA-1 zebra.png"], string(picture(400, 300)))
	var b struct {
		Board struct{ Code string }
		Cards []struct {
			Code, Description string
			ArchivedAt        *time.Time
			Comments          []struct{ Text string }
			Checklists        []struct{ Items []struct{ Text string } }
			Files             []struct{ File string }
			Links             []struct{ URL string }
			History           []struct{ Text, PreviousDescription string }
		}
	}
	if err := json.Unmarshal([]byte(all[at+"board.json"]), &b); err != nil {
		t.Fatal(err)
	}
	same(t, len(b.Cards), 2)
	c := b.Cards[0]
	same(t, c.Description+", "+c.Comments[0].Text+", "+c.Checklists[0].Items[0].Text, "zebra second, zebra comment, zebra item")
	same(t, b.Cards[1].ArchivedAt != nil, true)
	if !slices.Contains(c.Links, struct{ URL string }{"https://example.com/plan"}) || !strings.Contains(all[at+"board.md"], "Link: [The plan](<https://example.com/plan>)") {
		t.Fatalf("%+v", c.Links)
	}
	same(t, len(c.Files), 6)
	for _, f := range c.Files {
		if all[at+f.File] == "" {
			t.Fatalf("%s isn't there", f.File)
		}
	}
	if !slices.ContainsFunc(c.History, func(h struct{ Text, PreviousDescription string }) bool {
		return h.PreviousDescription == "zebra first"
	}) {
		t.Fatalf("%+v", c.History)
	}
	for _, part := range []string{"# zebra plans", "### ZEBRA-1 zebra card", "- [ ] zebra item", "> zebra comment", "### ZEBRA-2 zebra old card\n\nArchived on"} {
		if !strings.Contains(all[at+"board.md"], part) {
			t.Fatalf("no %q in %s", part, all[at+"board.md"])
		}
	}
	if a := all["account.json"]; !strings.Contains(a, "zebra.Bo@example.com") || strings.Contains(a, "argon") || strings.Contains(a, "Hash") {
		t.Fatal(a)
	}
	private := func(all map[string]string) bool {
		return slices.ContainsFunc(slices.Collect(maps.Keys(all)), func(n string) bool { return strings.HasSuffix(n, " Private/board.json") })
	}
	if private(all) || !private(us.owner.download()) {
		t.Fatal("a board that is only the owner’s has to be in their download, and in nobody else’s")
	}
	for n, text := range them.owner.download() {
		if strings.Contains(strings.ToLower(n+text), secret) {
			t.Fatalf("%s has something of another team", n)
		}
	}
	us.bot.fails(403, "GET", "/api/v1/me/export", nil)
	in.from(outside).fails(401, "GET", "/api/v1/me/export", nil)
}

func TestOneDownloadAtATime(t *testing.T) {
	in := start(t, func(c *config.Config) { c.MaxUploadMB = 40 })
	owner := in.setUp()
	_, card := owner.card()
	owner.upload(card, "", "large.bin", bytes.Repeat([]byte("x"), 30<<20)) // more than the network keeps
	res, err := owner.http.Do(owner.request("GET", "/api/v1/me/export", nil))
	if err != nil {
		t.Fatal(err)
	}
	owner.fails(429, "GET", "/api/v1/me/export", nil)
	res.Body.Close()
	for range 50 {
		if status, _, _ := owner.send("GET", "/api/v1/me/export", nil); status == 200 {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("it never works again")
}

type leaving struct {
	Deleted, Invited []string
	Passed           []struct {
		ID, Board string
		To        []struct{ ID, Name string }
	}
	Stay int
}

func TestDeleteYourAccount(t *testing.T) {
	in := shared(t)
	v := in.team(secret)
	boards := v.other.board("Alone")
	v.other.ok("GET", "/api/v1/boards/"+boards.Board.ID, nil, nil)
	bot, _ := in.agent(v.other, "Codex")
	passed := v.other.board("Passed")
	v.other.ok("PUT", "/api/v1/boards/"+passed.Board.ID+"/people/"+v.ids["owner"], obj{"role": "read"}, nil)
	v.other.ok("POST", "/api/v1/cards/"+v.ids["card"]+"/comments", obj{"text": "bye"}, nil)

	var is leaving
	v.other.ok("GET", "/api/v1/me/leaving", nil, &is)
	if is.Stay != 1 || !slices.Equal(is.Deleted, []string{"Alone"}) || len(is.Passed) != 1 || is.Passed[0].ID != passed.Board.ID || is.Passed[0].To[0].Name != "zebra Ann" || len(is.Invited) != 0 {
		t.Fatalf("%+v", is)
	}
	v.other.fails(422, "POST", "/api/v1/me/delete", obj{})
	v.other.fails(422, "POST", "/api/v1/me/delete", obj{"password": "wrong password"})
	v.other.fails(409, "POST", "/api/v1/me/delete", obj{"password": password, "admins": obj{passed.Board.ID: nothing}})
	bot.fails(403, "POST", "/api/v1/me/delete", obj{"password": password})
	second := in.from(outside)
	second.ok("POST", "/api/v1/session", obj{"email": "zebra.Bo@example.com", "password": password}, nil)
	live := second.follow("")
	v.other.ok("POST", "/api/v1/me/delete", obj{"password": password, "forgetName": true, "admins": obj{passed.Board.ID: v.ids["owner"]}}, nil)

	for _, c := range []*client{v.other, second, bot} {
		c.fails(401, "GET", "/api/v1/boards", nil)
	}
	for end := time.After(5 * time.Second); ; {
		select {
		case _, open := <-live:
			if open {
				continue
			}
		case <-end:
			t.Fatal("another browser still follows the changes")
		}
		break
	}
	in.from(outside).fails(401, "POST", "/api/v1/session", obj{"email": "zebra.Bo@example.com", "password": password})
	var b boardView
	v.owner.ok("GET", "/api/v1/boards/"+passed.Board.ID, nil, &b)
	v.owner.ok("PATCH", "/api/v1/boards/"+passed.Board.ID, obj{"name": "Mine now"}, nil)
	_, _, card := v.owner.send("GET", "/api/v1/cards/"+v.ids["card"], nil)
	if !strings.Contains(string(card), "bye") || !strings.Contains(string(card), "Someone who left") || strings.Contains(string(card), "zebra Bo") {
		t.Fatalf("%s", card)
	}
	kept := v.owner.follow("?after=0")
	for e := next(t, kept); ; e = next(t, kept) {
		if strings.Contains(e.data, "zebra Bo") {
			t.Fatalf("%s", e.data)
		}
		if strings.Contains(e.data, `"person.removed"`) {
			break
		}
	}
}

// Whoever sends invites while they leave, or while their team is deleted, leaves none behind.
func TestInvitesWhileLeaving(t *testing.T) {
	in := shared(t)
	in.seats(100)
	left := in.left().Left
	for range 3 {
		ann := in.newTeam("Ann")
		id := core.ID(ann.session().Person.ID)
		var all sync.WaitGroup
		for i := range 12 {
			all.Go(func() { ann.send("POST", "/api/v1/invites", obj{"name": "Guest " + strconv.Itoa(i)}) })
		}
		if err := in.app.Access.DeleteTeam(t.Context(), id); err != nil {
			t.Fatal(err)
		}
		all.Wait()
		if _, people, err := in.app.Access.Team(t.Context(), string(id)); core.KindOf(err) != core.KindNotFound {
			t.Fatal(people, err)
		}
	}
	same(t, in.left().Left, left)
}

func TestTheOwnerOfAnInstallStays(t *testing.T) {
	in, owner := trusting(t)
	owner.fails(409, "GET", "/api/v1/me/leaving", nil)
	owner.fails(409, "POST", "/api/v1/me/delete", obj{"password": password})
	linda := in.linda()
	linda.board("Hers")
	// Somebody who picked her name isn't her.
	eve := in.from(home)
	eve.ok("POST", "/api/v1/people/"+linda.session().Person.ID+"/pick", nil, nil)
	eve.fails(403, "POST", "/api/v1/me/delete", obj{})
	linda.ok("POST", "/api/v1/me/delete", obj{}, nil)
	if _, there := owner.people()["Linda"]; there {
		t.Fatal("she is still there")
	}
	same(t, linda.session().State, "who")
}

func TestATeamWithoutItsOwner(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.BetaInvitesEach = 1 })
	ann := in.newTeam("Ann")
	_, code := ann.invite("Bo")
	bo := in.come(code, "Bo")
	ann.board("Hers")
	ann.ok("POST", "/api/v1/me/delete", obj{"password": password}, nil)

	bo.board("His")
	_, code = bo.invite("Cy")
	var who struct{ By string }
	in.from(outside).ok("GET", "/api/v1/invites/"+code, nil, &who)
	same(t, who.By, "Bo")
	cy := in.come(code, "Cy")
	dee, code := cy.invite("Dee")
	var is leaving
	cy.ok("GET", "/api/v1/me/leaving", nil, &is)
	same(t, strings.Join(is.Invited, ","), "Dee")
	cy.ok("POST", "/api/v1/me/delete", obj{"password": password}, nil)
	in.from(outside).fails(404, "GET", "/api/v1/invites/"+code, nil)
	bo.fails(404, "DELETE", "/api/v1/people/"+dee, nil) // gone with Cy, who invited them
}

// rows counts what is in every table, by its name.
func (in *install) rows() map[string]int {
	in.t.Helper()
	tx, err := in.app.DB.Dump(in.t.Context())
	if err != nil {
		in.t.Fatal(err)
	}
	defer tx.Rollback()
	all := map[string]int{}
	for _, table := range strings.Fields("people accepted_terms pictures reset_links browsers agents boards board_codes board_people lists cards checklists checklist_items links paused_teams comments card_history attachments events event_things unseen oauth_grants") {
		n := 0
		from := table
		if table == "events" { // the changes to the seats belong to no team
			from += " WHERE owner_id <> '00000000-0000-0000-0000-000000000000'"
		}
		if err := tx.QueryRow("SELECT count(*) FROM " + from).Scan(&n); err != nil {
			in.t.Fatal(err)
		}
		all[table] = n
	}
	return all
}

// gone makes a team next to another one. What it returns checks that nothing is left of it, and
// that the other one still has everything.
func gone(t *testing.T) (in *install, us *team, check func()) {
	in = shared(t)
	in.seats(10)
	them := in.team("yak")
	before, files, left := in.rows(), stored(in.app.Config.Files), in.left().Left
	theirs := them.all()
	us = in.team(secret)
	in.app.Access.Terms.Version = "1"
	for _, c := range []*client{us.owner, us.other} {
		c.ok("POST", "/api/v1/me/terms", obj{"version": "1"}, nil)
	}
	if a := us.other.download()["account.json"]; strings.Count(a, `"version": "1"`) != 1 {
		t.Error("the terms they agreed to aren't in it: " + a)
	}
	return in, us, func() {
		t.Helper()
		for end := time.Now().Add(5 * time.Second); len(stored(in.app.Config.Files)) != len(files); time.Sleep(20 * time.Millisecond) {
			if time.Now().After(end) {
				t.Fatalf("files are left: %q", stored(in.app.Config.Files))
			}
		}
		after := in.rows()
		for table, n := range before {
			if after[table] != n {
				t.Errorf("%s: %d, not %d", table, after[table], n)
			}
		}
		same(t, in.left().Left, left)
		same(t, them.all(), theirs)
	}
}

func TestTheLastOneTakesTheTeam(t *testing.T) {
	_, us, check := gone(t)
	_, gone := us.owner.upload(us.ids["card"], "", "gone.txt", []byte("in the trash"))
	us.owner.ok("DELETE", "/api/v1/attachments/"+gone.ID, nil, nil)
	us.other.ok("POST", "/api/v1/me/delete", obj{"password": password}, nil)
	us.owner.ok("POST", "/api/v1/me/delete", obj{"password": password}, nil)
	us.owner.fails(401, "GET", "/api/v1/boards", nil)
	check()
}

// The same by whoever runs the server, also for a team that nobody came to.
func TestDeleteATeam(t *testing.T) {
	in, us, check := gone(t)
	live := us.other.follow("")
	id, people, err := in.app.Access.Team(t.Context(), "zebra.bo@example.com")
	if err != nil || len(people) != 3 || string(id) != us.ids["owner"] {
		t.Fatal(id, people, err)
	}
	if err := in.app.Access.PauseTeam(t.Context(), id, ""); err != nil {
		t.Fatal(err)
	}
	if err := in.app.Access.DeleteTeam(t.Context(), id); err != nil {
		t.Fatal(err)
	}
	for range live {
	}
	us.other.fails(401, "GET", "/api/v1/boards", nil)
	p, link, err := in.app.Access.AddTeam(t.Context(), "Nobody")
	if err != nil {
		t.Fatal(err)
	}
	if err := in.app.Access.DeleteTeam(t.Context(), p.ID); err != nil {
		t.Fatal(err)
	}
	in.from(outside).fails(404, "GET", "/api/v1/invites/"+link[strings.LastIndex(link, "/")+1:], nil)
	check()
	for _, which := range []string{nothing, "nobody@example.com", us.ids["person"]} {
		if _, _, err := in.app.Access.Team(t.Context(), which); core.KindOf(err) != core.KindNotFound {
			t.Errorf("%s: %v", which, err)
		}
	}
}
