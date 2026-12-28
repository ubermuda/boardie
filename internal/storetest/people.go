package storetest

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// with adds somebody, and shares a board with them.
func (f *fixture) with(t testing.TB, board core.ID, name string, role core.Role) (context.Context, core.ID) {
	t.Helper()
	id := core.NewID()
	ctx := f.person(t, f.owner, id, name)
	must(f.s.SetPerson(f.ctx, board, id, role))(t)
	return ctx, id
}

func testRoles(t *testing.T, f *fixture) {
	v := f.board(t)
	board, todo := v.Board.ID, v.Lists[0].ID
	c, old := f.add(t, todo, "a"), f.add(t, todo, "old")
	ok(t, f.s.ArchiveCard(f.ctx, old.ID))
	mine := must(f.s.CreateComment(f.ctx, c.ID, nil, "mine"))(t)
	reader, _ := f.with(t, board, "Rita", core.Read)
	writer, _ := f.with(t, board, "Wim", core.Write)
	admin, _ := f.with(t, board, "Ada", core.Admin)
	name := "x"
	yes := true
	k := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "k"))(t)
	i := must(f.s.CreateItem(f.ctx, k.ID, nil, "i"))(t)

	for _, ctx := range []context.Context{reader, agent(reader, "Bot")} {
		equal(t, must(f.s.Board(ctx, board))(t).Role, core.Read)
		must(f.s.Card(ctx, c.ID))(t)
		equal(t, len(must(f.s.Archived(ctx, "", time.Time{}, 0))(t)), 0) // they can't bring it back
		for what, err := range map[string]error{
			"card":         second(f.s.CreateCard(ctx, todo, boards.NewCard{Title: "x"})),
			"change":       second(f.s.UpdateCard(ctx, c.ID, boards.CardPatch{Title: &name})),
			"move":         second(f.s.MoveCard(ctx, c.ID, v.Lists[1].ID, boards.Placement{})),
			"archive":      f.s.ArchiveCard(ctx, c.ID),
			"restore":      f.s.RestoreCard(ctx, old.ID),
			"delete":       f.s.DeleteCard(ctx, old.ID),
			"list":         second(f.s.CreateList(ctx, board, boards.NewList{Name: "x"})),
			"change list":  second(f.s.UpdateList(ctx, todo, boards.ListPatch{Name: &name})),
			"archive list": f.s.ArchiveList(ctx, todo),
			"checklist":    second(f.s.CreateChecklist(ctx, c.ID, nil, "x")),
			"tick":         second(f.s.UpdateItem(ctx, i.ID, boards.ItemPatch{Done: &yes})),
			"comment":      second(f.s.CreateComment(ctx, c.ID, nil, "x")),
			"link":         second(f.s.CreateLink(ctx, c.ID, nil, "https://example.com", "")),
			"title":        second(f.s.LinkTitle(ctx, c.ID, "https://example.com")),
			"file":         second(f.s.CheckCard(ctx, c.ID)),
			"batch":        second(f.s.UpdateCards(ctx, []boards.CardChange{{Card: c.ID, Comment: &name}})),
			"board":        second(f.s.UpdateBoard(ctx, board, boards.BoardPatch{Name: &name})),
		} {
			if core.KindOf(err) != core.KindForbidden {
				t.Errorf("%s: got %v, want forbidden", what, err)
			}
		}
	}

	equal(t, must(f.s.Board(writer, board))(t).Role, core.Write)
	theirs := f.add(t, todo, "b")
	must(f.s.UpdateCard(writer, theirs.ID, boards.CardPatch{Title: &name}))(t)
	ok(t, f.s.ArchiveCard(writer, theirs.ID))
	ok(t, f.s.DeleteCard(writer, theirs.ID))
	said := must(f.s.CreateComment(agent(writer, "Codex"), c.ID, nil, "by a bot"))(t)
	equal(t, said.Author.For, "Wim")
	must(f.s.UpdateComment(writer, said.ID, "by my bot"))(t)
	for what, err := range map[string]error{
		"rename":           second(f.s.UpdateBoard(writer, board, boards.BoardPatch{Name: &name})),
		"archive":          f.s.ArchiveBoard(writer, board),
		"edit a comment":   second(f.s.UpdateComment(writer, mine.ID, "x")),
		"delete a comment": f.s.DeleteComment(writer, mine.ID),
		"edit as an admin": second(f.s.UpdateComment(admin, mine.ID, "x")),
	} {
		if core.KindOf(err) != core.KindForbidden {
			t.Errorf("%s: got %v, want forbidden", what, err)
		}
	}
	ok(t, f.s.DeleteComment(admin, said.ID))
	equal(t, must(f.s.Card(f.ctx, c.ID))(t).History[0].Text, "deleted a comment by Codex for Wim")
	ok(t, f.s.DeleteComment(admin, mine.ID))
	equal(t, must(f.s.Card(f.ctx, c.ID))(t).History[0].Text, "deleted a comment by Sam")

	must(f.s.UpdateBoard(admin, board, boards.BoardPatch{Name: &name}))(t)
	ok(t, f.s.ArchiveBoard(admin, board))
	for _, ctx := range []context.Context{reader, writer} {
		fails(t, f.s.RestoreBoard(ctx, board), core.KindForbidden)
		fails(t, f.s.DeleteBoard(ctx, board), core.KindForbidden)
		equal(t, len(must(f.s.Archived(ctx, "board", time.Time{}, 0))(t)), 0)
	}
	ok(t, f.s.DeleteBoard(admin, board))
}

func testSharing(t *testing.T, f *fixture) {
	v := f.board(t)
	board := v.Board.ID
	last := func() core.Event {
		t.Helper()
		events, _, err := f.db.Since(f.ctx, f.owner, must(f.db.LastSeq(f.ctx, f.owner))(t)-1, 1, 1<<20)
		ok(t, err)
		return events[0]
	}
	one := core.NewID()
	linda := f.person(t, f.owner, one, "Linda")
	fails(t, second(f.s.Board(linda, board)), core.KindNotFound)

	// A board of hers has a code that he can't take, and doesn't learn about.
	hers := must(f.s.CreateBoard(linda, boards.NewBoard{Name: "Secret plans", Code: "PLANS"}))(t)
	_, err := f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "x", Code: "PLANS"})
	fails(t, err, core.KindConflict)
	if strings.Contains(err.Error(), "Secret") {
		t.Fatal(err)
	}
	equal(t, len(must(f.s.Boards(f.ctx))(t)), 1)

	m := must(f.s.SetPerson(f.ctx, board, one, core.Write))(t)
	equal(t, m.Name+" "+string(m.Role), "Linda write")
	e := last()
	equal(t, e.Type+": "+strings.Join(e.Did, ","), "board.shared: shared this board with Linda")
	equal(t, len(must(f.s.Board(linda, board))(t).People), 2)
	equal(t, len(must(f.s.Boards(linda))(t)), 2)
	for _, b := range must(f.s.Boards(linda))(t) {
		equal(t, len(b.People), map[core.ID]int{board: 2, hers.ID: 1}[b.ID])
	}
	seq := must(f.db.LastSeq(f.ctx, f.owner))(t)
	must(f.s.SetPerson(f.ctx, board, one, core.Write))(t)
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), seq) // nothing changed

	fails(t, second(f.s.SetPerson(linda, board, one, core.Admin)), core.KindForbidden)
	fails(t, second(f.s.SetPerson(f.agent, board, one, core.Admin)), core.KindForbidden)
	fails(t, second(f.s.SetPerson(f.ctx, board, core.NewID(), core.Read)), core.KindNotFound)
	fails(t, second(f.s.SetPerson(f.ctx, board, one, "boss")), core.KindInvalid)
	fails(t, second(f.s.SetPerson(f.ctx, hers.ID, one, core.Read)), core.KindNotFound)

	// Everyone is told what the others did, and what their own agents did.
	list := v.Lists[0].ID
	unseen := func(ctx context.Context, want string) {
		t.Helper()
		var got []string
		for _, e := range must(f.s.Unseen(ctx, board))(t).Events {
			if e.Title != "" {
				got = append(got, e.Title)
			}
		}
		equal(t, strings.Join(got, " "), want)
	}
	add := func(ctx context.Context, title string) {
		must(f.s.CreateCard(ctx, list, boards.NewCard{Title: title}))(t)
	}
	add(f.ctx, "sam")
	add(linda, "linda")
	add(agent(linda, "Codex"), "codex")
	unseen(f.ctx, "linda codex")
	unseen(linda, "sam codex")
	ok(t, f.s.See(f.ctx, board, core.Seen{Through: 1 << 40}))
	if to := last().To; len(to) != 1 || to[0] != f.owner {
		t.Fatalf("everyone hears what Sam has seen: %v", to)
	}
	unseen(f.ctx, "")
	unseen(linda, "sam codex")

	// A board always keeps an admin.
	fails(t, f.s.RemovePerson(f.ctx, board, f.owner), core.KindConflict)
	fails(t, second(f.s.SetPerson(f.ctx, board, f.owner, core.Read)), core.KindConflict)
	fails(t, f.s.RemovePerson(linda, board, f.owner), core.KindForbidden)
	fails(t, f.s.RemovePerson(f.agent, board, one), core.KindForbidden)
	fails(t, f.s.RemovePerson(f.ctx, board, core.NewID()), core.KindNotFound)
	ok(t, f.s.RemovePerson(linda, board, one)) // she leaves
	fails(t, second(f.s.Board(linda, board)), core.KindNotFound)
	e = last()
	if e.Type != "board.removed" || len(e.To) != 1 || e.To[0] != one {
		t.Fatalf("%+v", e)
	}
	must(f.s.SetPerson(f.ctx, board, one, core.Admin))(t)
	unseen(linda, "")
	ok(t, f.s.RemovePerson(linda, board, f.owner))
	fails(t, second(f.s.Board(f.ctx, board)), core.KindNotFound)

	// What only she managed goes to the owner when she is removed.
	equal(t, must(f.s.ManagedAlone(f.ctx, one))(t), 2)
	ok(t, f.s.Leave(f.ctx, one))
	ok(t, f.db.RemovePerson(f.ctx, one, core.Now()))
	equal(t, len(must(f.s.Boards(linda))(t)), 0)
	equal(t, must(f.s.Board(f.ctx, hers.ID))(t).Role, core.Admin)
	equal(t, len(must(f.s.Board(f.ctx, hers.ID))(t).People), 1)
	for _, c := range must(f.s.Board(f.ctx, board))(t).Cards {
		if c.Title == "linda" {
			equal(t, must(f.s.Card(f.ctx, c.ID))(t).History[0].Actor.Name, "Linda")
		}
	}
	fails(t, second(f.s.SetPerson(f.ctx, board, one, core.Read)), core.KindNotFound)

	// Those who were on a board hear that it is gone.
	other, two := f.with(t, board, "Noor", core.Read)
	ok(t, f.s.ArchiveBoard(f.ctx, board))
	equal(t, len(must(f.s.Boards(other))(t)), 0)
	ok(t, f.s.DeleteBoard(f.ctx, board))
	equal(t, last().For(two, func(core.ID) bool { return false }), true)
}

func testPeople(t *testing.T, f *fixture) {
	db, ctx := f.db, f.ctx
	now := core.Now()
	until := now.Add(time.Hour)
	noor := access.Person{PersonRef: core.PersonRef{ID: core.NewID(), Name: "Noor", Color: "teal"}, OwnerID: f.owner, Named: true, InviteUntil: &until, CreatedAt: now.Add(time.Second)}
	ok(t, db.InsertPerson(ctx, noor, []byte("code")))
	got := must(db.PersonByInvite(ctx, []byte("code")))(t)
	equal(t, got.ID, noor.ID)
	equal(t, got.Invited(), true)
	equal(t, got.CanSignIn(), false)
	fails(t, second(db.PersonByInvite(ctx, []byte("other"))), core.KindNotFound)
	b := f.board(t)
	equal(t, must(f.s.SetPerson(ctx, b.Board.ID, noor.ID, core.Admin))(t).Invited, true)
	fails(t, f.s.RemovePerson(ctx, b.Board.ID, f.owner), core.KindConflict) // nobody could manage it yet

	// So when Lea is removed, the owner gets her board, although Noor is an admin of it too.
	lea, two := f.with(t, b.Board.ID, "Lea", core.Read)
	plans := must(f.s.CreateBoard(lea, boards.NewBoard{Name: "Hers"}))(t).ID
	must(f.s.SetPerson(lea, plans, noor.ID, core.Admin))(t)
	equal(t, must(f.s.ManagedAlone(ctx, two))(t), 1)
	ok(t, f.s.Leave(ctx, two))
	ok(t, db.RemovePerson(ctx, two, now))
	equal(t, must(f.s.Board(ctx, plans))(t).Role, core.Admin)
	equal(t, must(f.s.ManagedAlone(ctx, noor.ID))(t), 0)

	ok(t, db.SetInvite(ctx, noor.ID, nil, nil, ""))
	got.Name, got.Email, got.PasswordHash, got.OIDCIssuer, got.OIDCSubject = "Noor B", "Noor@example.com", "hash", "https://id", "7"
	ok(t, db.UpdatePerson(ctx, got))
	ok(t, db.TouchPerson(ctx, noor.ID, now))
	for _, p := range []access.Person{must(db.PersonByEmail(ctx, "noor@EXAMPLE.com"))(t), must(db.PersonByOIDC(ctx, "https://id", "7"))(t), must(db.Person(ctx, noor.ID))(t), must(db.People(ctx, f.owner))(t)[1]} {
		if p.Name != "Noor B" || p.Email != "Noor@example.com" || !p.CanSignIn() || p.Invited() || p.LastActiveAt == nil || p.Round != 0 {
			t.Fatalf("%+v", p)
		}
	}
	// Empty is nobody's, and an email or sign-in is one person's.
	fails(t, second(db.PersonByEmail(ctx, "")), core.KindNotFound)
	fails(t, second(db.PersonByOIDC(ctx, "", "")), core.KindNotFound)
	sam := must(db.Person(ctx, f.owner))(t)
	sam.Email = "NOOR@example.com"
	fails(t, db.UpdatePerson(ctx, sam), core.KindConflict)
	sam.Email, sam.OIDCIssuer, sam.OIDCSubject = "", "https://id", "7"
	fails(t, db.UpdatePerson(ctx, sam), core.KindConflict)

	// What a browser is to somebody is kept once, until their sessions end or it is too old.
	b1 := access.Browser{ID: core.NewID(), Key: "one", Name: "Firefox", Person: noor.ID, State: access.Asking, At: now}
	ok(t, db.SaveBrowser(ctx, b1, now.Add(-time.Hour)))
	other := b1
	other.ID, other.Person = core.NewID(), f.owner
	ok(t, db.SaveBrowser(ctx, other, now.Add(-time.Hour)))
	b1.ID, b1.State, b1.At = core.NewID(), access.Trusted, now.Add(time.Minute)
	ok(t, db.SaveBrowser(ctx, b1, now.Add(-time.Hour)))
	kept := must(db.Browsers(ctx, now.Add(-time.Hour)))(t)
	if len(kept) != 2 || kept[0].Person != f.owner || kept[1].State != access.Trusted || !kept[1].At.Equal(b1.At) || kept[1].Key != "one" || kept[1].Name != "Firefox" {
		t.Fatalf("%+v", kept)
	}
	equal(t, len(must(db.Browsers(ctx, now))(t)), 1)
	b1.Key, b1.ID = "two", core.NewID()
	ok(t, db.SaveBrowser(ctx, b1, now))
	equal(t, len(must(db.Browsers(ctx, now.Add(-time.Hour)))(t)), 2)

	fails(t, second(db.Picture(ctx, f.owner, noor.ID)), core.KindNotFound)
	ok(t, db.SetPicture(ctx, noor.ID, []byte("one")))
	ok(t, db.SetPicture(ctx, noor.ID, []byte("two")))
	equal(t, string(must(db.Picture(ctx, f.owner, noor.ID))(t)), "two")
	ok(t, db.SetPicture(ctx, noor.ID, nil))
	fails(t, second(db.Picture(ctx, f.owner, noor.ID)), core.KindNotFound)

	ok(t, db.AddResetLink(ctx, noor.ID, []byte("a"), until, now))
	ok(t, db.AddResetLink(ctx, f.owner, []byte("b"), until, now))
	equal(t, must(db.ResetLink(ctx, []byte("a"), now))(t), noor.ID)
	fails(t, second(db.ResetLink(ctx, []byte("a"), until.Add(time.Second))), core.KindNotFound)
	ok(t, db.DeleteResetLinks(ctx, noor.ID))
	fails(t, second(db.ResetLink(ctx, []byte("a"), now)), core.KindNotFound)
	equal(t, must(db.ResetLink(ctx, []byte("b"), now))(t), f.owner)

	// Two people can have an agent with the same name.
	bot := func() access.Agent {
		return access.Agent{ID: core.NewID(), Name: "Codex", Color: "rose", CreatedAt: now}
	}
	hers, his := bot(), bot()
	ok(t, db.InsertAgent(ctx, noor.ID, hers, []byte("k1")))
	ok(t, db.InsertAgent(ctx, f.owner, his, []byte("k2")))
	whose, a, err := db.AgentByKey(ctx, []byte("k1"))
	ok(t, err)
	equal(t, whose.ID+a.ID, noor.ID+hers.ID)
	equal(t, len(must(db.Agents(ctx, f.owner))(t)), 1)
	db.DeleteAgent(ctx, f.owner, hers.ID) // it isn't his
	equal(t, len(must(db.Agents(ctx, noor.ID))(t)), 1)

	ok(t, db.EndSessions(ctx, noor.ID))
	equal(t, must(db.Person(ctx, noor.ID))(t).Round, 1)
	equal(t, len(must(db.Browsers(ctx, now.Add(-time.Hour)))(t)), 0)
	equal(t, must(db.Person(ctx, f.owner))(t).Round, 0)
	ok(t, db.RemovePerson(ctx, noor.ID, now))
	fails(t, second(db.Person(ctx, noor.ID)), core.KindNotFound)
	equal(t, len(must(db.People(ctx, f.owner))(t)), 1)
	_, _, err = db.AgentByKey(ctx, []byte("k1"))
	fails(t, err, core.KindNotFound)
	// Their email can be used again.
	sam.Email, sam.OIDCIssuer, sam.OIDCSubject = "noor@example.com", "", ""
	ok(t, db.UpdatePerson(ctx, sam))
}

// Two teams in one database: nobody is found through the owner of the other one.
func testTeams(t *testing.T, f *fixture) {
	db, ctx := f.db, f.ctx
	ok(t, db.InsertAccount(ctx, access.Account{OwnerID: f.owner, LocalSignIn: access.Ask, CreatedAt: core.Now()}))
	mine := f.board(t)
	_, linda := f.with(t, mine.Board.ID, "Linda", core.Read)
	equal(t, must(db.HasTeams(ctx))(t), false)
	two := core.NewID()
	them := f.person(t, two, two, "Sam") // the same name as ours
	equal(t, must(db.HasTeams(ctx))(t), true)
	equal(t, len(must(db.People(ctx, f.owner))(t)), 2)
	equal(t, len(must(db.People(ctx, two))(t)), 1)
	equal(t, must(db.PersonOf(ctx, f.owner, linda))(t).ID, linda)
	equal(t, must(db.PersonRef(ctx, f.owner, linda))(t).ID, linda)
	ok(t, db.SetPicture(ctx, linda, []byte("face")))
	equal(t, string(must(db.Picture(ctx, f.owner, linda))(t)), "face")
	fails(t, second(db.PersonOf(ctx, two, linda)), core.KindNotFound)
	fails(t, second(db.PersonRef(ctx, two, linda)), core.KindNotFound)
	fails(t, second(db.Picture(ctx, two, linda)), core.KindNotFound)

	// Nobody can be put on a board of another team, from either side.
	theirs := must(f.s.CreateBoard(them, boards.NewBoard{Name: "Work"}))(t).ID
	fails(t, second(f.s.SetPerson(them, theirs, linda, core.Admin)), core.KindNotFound)
	fails(t, second(f.s.SetPerson(ctx, mine.Board.ID, two, core.Admin)), core.KindNotFound)
	fails(t, second(f.s.SetPerson(them, mine.Board.ID, two, core.Admin)), core.KindNotFound)
	fails(t, f.s.Leave(them, linda), core.KindNotFound)
	equal(t, len(must(f.s.Board(ctx, mine.Board.ID))(t).People), 2)
}

func testPausedTeams(t *testing.T, f *fixture) {
	db, ctx, at := f.db, f.ctx, core.Now()
	fails(t, second(db.TeamPause(ctx, f.owner)), core.KindNotFound)
	ok(t, db.PauseTeam(ctx, f.owner, access.Pause{At: at}))
	ok(t, db.PauseTeam(ctx, f.owner, access.Pause{Message: "why", At: at}))
	p := must(db.TeamPause(ctx, f.owner))(t)
	equal(t, p.Message, "why")
	equal(t, p.At.Equal(at), true)
	fails(t, second(db.TeamPause(ctx, core.NewID())), core.KindNotFound)
	equal(t, must(db.PausedTeams(ctx))(t)[f.owner].Message, "why")
	other := core.NewID()
	f.person(t, other, other, "Sam")
	g := access.Agent{ID: core.NewID(), Name: "Bot", Color: "blue", Kind: access.ByKey, CreatedAt: at}
	ok(t, db.InsertAgent(ctx, other, g, []byte("hash")))
	found := false
	for _, p := range must(db.Everybody(ctx))(t) {
		found = found || p.ID == other && p.OwnerID == other
	}
	equal(t, found, true)
	equal(t, must(db.EveryAgent(ctx))(t)[other][0].Name, "Bot")
	ok(t, db.ResumeTeam(ctx, f.owner))
	fails(t, second(db.TeamPause(ctx, f.owner)), core.KindNotFound)
}
