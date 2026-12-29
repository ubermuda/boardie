package boards

import (
	"context"
	"errors"
	"math"
	"slices"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/room"
)

type Service struct {
	store   Store
	tx      core.Transactor
	journal core.Journal
	signs   Signs
	// Finding cards reads all text on the boards of a person.
	searches *room.Lanes
	// Titles of links come from other servers, which can be slow.
	asks *room.Lanes
	// Text is for everything that a team writes. nil is no limit.
	Text *limits.Limit
	// Titles names links after their pages. nil names them after their site.
	Titles Titles
	// MostPeople is how many can be on one board. 0 is no limit.
	MostPeople int
}

func NewService(store Store, tx core.Transactor, journal core.Journal, signs Signs) *Service {
	return &Service{store: store, tx: tx, journal: journal, signs: signs, asks: newAsks(), searches: &room.Lanes{
		Most: 2, Wait: 15 * time.Second, Full: core.Busy("You’re searching for too much at the same time. Wait a moment and try again."),
	}}
}

// write is one change being made: who makes it, and what it does.
type write struct {
	s        *Service
	actor    core.Actor
	owner    core.ID   // of the install
	person   core.ID   // whose boards there are
	needs    core.Role // what they have to be on the board
	role     core.Role // what they are, once that is checked
	to       []core.ID // who gets to know, when that isn't everyone on the board
	board    core.ID
	card     core.ID
	title    string         // of the card
	code     string         // of the card
	list     core.ID        // of the card, or the one that changes
	from     *core.ListRef  // where a card was before it moved to another list
	assignee *core.ActorRef // who a card was given to
	comment  core.ID
	excerpt  string // of what was written
	did      []string
	changes  []core.Change
	unsaid   int64 // bytes that were saved and aren't in the changes
}

// tell adds what was done, in words that read after the actor's name.
func (w *write) tell(text string) { w.did = append(w.did, text) }

func (w *write) setList(l List) {
	w.list = l.ID
	w.set("list", l.ID, l)
}

func (w *write) set(kind string, id core.ID, v any) {
	w.changes = append(w.changes, core.Set(kind, id, v))
}

func (w *write) gone(kind string, id core.ID) {
	w.changes = append(w.changes, core.Gone(kind, id))
}

func (w *write) setCard(c Card) {
	w.title, w.code, w.list = c.Title, c.Code, c.ListID
	w.set("card", c.ID, c)
}

// history records a line in the card's history. previous is the description
// from before the change, when there was one.
func (w *write) history(ctx context.Context, card core.ID, text string, previous *string) error {
	h := HistoryEntry{ID: core.NewID(), CardID: card, Actor: w.actor.Ref(), Text: text, At: core.Now(), HasPrevious: previous != nil}
	if err := w.s.store.InsertHistory(ctx, h, previous); err != nil {
		return err
	}
	w.set("history", h.ID, h)
	w.tell(text)
	return nil
}

// write saves a change, its history and its event together. An fn that changes
// nothing publishes nothing. It is for whoever may change cards and lists.
func (s *Service) write(ctx context.Context, event string, fn func(ctx context.Context, w *write) error) error {
	return s.change(ctx, core.Write, event, fn)
}

// manage is write for what only an admin of the board may do.
func (s *Service) manage(ctx context.Context, event string, fn func(ctx context.Context, w *write) error) error {
	return s.change(ctx, core.Admin, event, fn)
}

func (s *Service) change(ctx context.Context, needs core.Role, event string, fn func(ctx context.Context, w *write) error) error {
	actor, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if err := actor.MayChange(); err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, actor.OwnerID); err != nil {
			return err
		}
		w := s.newWrite(actor, needs)
		if err := fn(ctx, w); err != nil {
			return err
		}
		if len(w.changes) == 0 {
			return nil
		}
		if w.role == "" {
			return errors.New(event + " didn’t check who may change the board")
		}
		e := core.Event{Type: event, To: w.to, BoardID: w.board, CardID: w.card, ListID: w.list, From: w.from, Did: w.did, Assignee: w.assignee, Comment: w.comment, Excerpt: w.excerpt, Changes: w.changes}
		if w.card != "" {
			e.Title, e.Code = w.title, w.code
		}
		// Deleting is how a team makes room, and only what is archived can be deleted. Taking
		// somebody off a board always works too.
		if !strings.HasSuffix(event, ".archived") && !slices.ContainsFunc(w.changes, func(c core.Change) bool { return c.Value == nil }) {
			if err := s.Text.Add(ctx, w.owner, limits.Size(e)+w.unsaid); err != nil {
				return err
			}
		}
		return core.Publish(ctx, s.journal, actor, e)
	})
}

func (s *Service) newWrite(a core.Actor, needs core.Role) *write {
	return &write{s: s, actor: a, owner: a.OwnerID, person: a.PersonID, needs: needs}
}

// enter loads the board that changes, and refuses when the actor may not do this there.
func (w *write) enter(ctx context.Context, id core.ID) (Board, error) {
	b, role, err := w.s.board(ctx, w.actor, id)
	if err != nil {
		return b, err
	}
	if !role.Includes(w.needs) {
		if role == core.Read {
			return b, core.Forbidden("You can only look at this board. One of its admins can change that.")
		}
		return b, core.Forbidden("Only an admin of this board can do that.")
	}
	w.board, w.role = b.ID, role
	return b, nil
}

// activeBoard, activeList and activeCard load something to change it, and
// refuse when it or what contains it is archived.
func (w *write) activeBoard(ctx context.Context, id core.ID) (Board, error) {
	b, err := w.enter(ctx, id)
	if err != nil {
		return b, err
	}
	if b.ArchivedAt != nil {
		return b, core.Conflict("This board is archived. Restore it first.")
	}
	return b, nil
}

func (w *write) activeList(ctx context.Context, id core.ID) (List, error) {
	l, err := w.s.store.List(ctx, w.person, id)
	if err != nil {
		return l, err
	}
	if l.ArchivedAt != nil {
		return l, core.Conflict("This list is archived. Restore it first.")
	}
	_, err = w.activeBoard(ctx, l.BoardID)
	return l, err
}

func (w *write) activeCard(ctx context.Context, id core.ID) (Card, error) {
	c, err := w.s.card(ctx, w.actor, id)
	if err != nil {
		return c, err
	}
	w.card, w.title, w.code, w.list = c.ID, c.Title, c.Code, c.ListID
	if c.ArchivedAt != nil {
		return c, core.Conflict("This card is archived. Restore it first.")
	}
	_, err = w.activeList(ctx, c.ListID)
	return c, err
}

// Boards

func (s *Service) Boards(ctx context.Context) ([]BoardSummary, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	var all []BoardSummary
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		if all, err = s.store.Boards(ctx, a.PersonID); err != nil {
			return err
		}
		people, err := s.store.AllBoardPeople(ctx, a.PersonID)
		for i := range all {
			all[i].People = people[all[i].ID]
			if a.ReadOnly {
				all[i].Role = core.Read
			}
		}
		return err
	})
	return all, err
}

// HasAny says whether somebody is on any board, also an archived one.
func (s *Service) HasAny(ctx context.Context, person core.ID) (bool, error) {
	all, err := s.store.BoardsOf(ctx, person)
	return len(all) > 0, err
}

// Part says what to read of a board. The zero value is all lists, with only the
// front of their cards.
type Part struct {
	Lists        []string // by ID or name
	Descriptions bool
	Comments     bool
	Recent       bool // without the older cards of lists that show only their last ones. Not together with Lists.
}

func (s *Service) Board(ctx context.Context, id core.ID) (BoardView, error) {
	return s.BoardPart(ctx, id, Part{})
}

func (s *Service) BoardPart(ctx context.Context, id core.ID, p Part) (v BoardView, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	if p.Descriptions || p.Comments {
		if err := s.roomFor(ctx, a, id, p); err != nil {
			return v, err
		}
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		if v.Board, v.Role, err = s.board(ctx, a, id); err != nil {
			return err
		}
		if v.People, err = s.store.BoardPeople(ctx, v.Board.ID); err != nil {
			return err
		}
		if v.Seq, err = s.journal.LastSeq(ctx, a.OwnerID); err != nil {
			return err
		}
		if v.Lists, err = s.store.Lists(ctx, v.Board.ID); err != nil {
			return err
		}
		if p.Recent && len(p.Lists) == 0 {
			v.Cards = []Card{}
			for _, l := range v.Lists {
				cards, older, err := s.recent(ctx, l)
				if err != nil {
					return err
				}
				v.Cards = append(v.Cards, cards...)
				if older != nil {
					v.Older = append(v.Older, *older)
				}
			}
			slices.SortFunc(v.Cards, inOrder)
		} else if v.Cards, err = s.store.Cards(ctx, v.Board.ID); err != nil {
			return err
		}
		if len(p.Lists) > 0 {
			if v.Lists, err = pickLists(v.Lists, p.Lists); err != nil {
				return err
			}
			v.Cards = slices.DeleteFunc(v.Cards, func(c Card) bool {
				return !slices.ContainsFunc(v.Lists, func(l List) bool { return l.ID == c.ListID })
			})
		}
		for _, l := range v.Lists {
			if p.Descriptions {
				all, err := s.store.Descriptions(ctx, l.ID)
				if err != nil {
					return err
				}
				v.Descriptions = append(v.Descriptions, all...)
			}
			if p.Comments {
				all, err := s.store.ListComments(ctx, l.ID)
				if err != nil {
					return err
				}
				v.Comments = append(v.Comments, all...)
			}
		}
		if len(v.Older) > 0 {
			v.Descriptions = without(v.Descriptions, v.Cards, func(d Description) core.ID { return d.CardID })
			v.Comments = without(v.Comments, v.Cards, func(c Comment) core.ID { return c.CardID })
		}
		return nil
	})
	return v, err
}

// mostText is how much text can be read from the cards of a board at once, in bytes.
const mostText = 5 << 20

// roomFor waits until the server has room for the texts on a board, because there can be
// any number of them.
func (s *Service) roomFor(ctx context.Context, a core.Actor, board core.ID, p Part) error {
	b, _, err := s.board(ctx, a, board)
	if err != nil {
		return err
	}
	lists, err := s.store.Lists(ctx, b.ID)
	if err == nil && len(p.Lists) > 0 {
		lists, err = pickLists(lists, p.Lists)
	}
	if err != nil {
		return err
	}
	all := int64(0)
	for _, l := range lists {
		if p.Descriptions {
			n, err := s.store.DescriptionsSize(ctx, l.ID)
			if err != nil {
				return err
			}
			all += n
		}
		if p.Comments {
			n, err := s.store.ListCommentsSize(ctx, l.ID)
			if err != nil {
				return err
			}
			all += n
		}
	}
	if all > mostText {
		return core.TooLarge("These cards have %.1f MB of text, and %d MB is the most to read at once. Choose fewer lists, or read the cards one by one.", float64(all)/(1<<20), mostText>>20)
	}
	return room.Take(ctx, all)
}

func pickLists(all []List, refs []string) (chosen []List, err error) {
	for _, ref := range refs {
		l, err := pickList(all, ref)
		if err != nil {
			return nil, err
		}
		if !slices.Contains(chosen, l) {
			chosen = append(chosen, l)
		}
	}
	return chosen, nil
}

// pickList finds a list of a board by its ID or name, and never guesses.
func pickList(all []List, ref string) (List, error) {
	if id, err := core.ParseID(ref); err == nil {
		for _, l := range all {
			if l.ID == id {
				return l, nil
			}
		}
		return List{}, core.NotFound("That list isn’t on this board.")
	}
	ref = strings.Join(strings.Fields(ref), " ")
	var same []List
	var names, ids []string
	for _, l := range all {
		names = append(names, "“"+short(l.Name)+"”")
		if strings.EqualFold(l.Name, ref) {
			same = append(same, l)
			ids = append(ids, string(l.ID))
		}
	}
	switch len(same) {
	case 1:
		return same[0], nil
	case 0:
		return List{}, core.NotFound("There is no list called “%s” on this board. It has: %s.", short(ref), strings.Join(names, ", "))
	}
	return List{}, core.Conflict("More than one list is called “%s”. Use the ID of the one you mean: %s.", short(ref), strings.Join(ids, ", "))
}

// listOn is activeList for a list given by ID, or by name when its board is known.
func (w *write) listOn(ctx context.Context, board, ref core.ID) (List, error) {
	if _, err := core.ParseID(string(ref)); err != nil {
		if board == "" {
			return List{}, core.Invalid("%q is not a valid ID. To give a list by its name, also say which board.", ref)
		}
		all, err := w.s.store.Lists(ctx, board)
		if err != nil {
			return List{}, err
		}
		l, err := pickList(all, string(ref))
		if err != nil {
			return l, err
		}
		ref = l.ID
	}
	return w.activeList(ctx, ref)
}

// Activity is what was done on a board, up to and including Seq.
type Activity struct {
	Seq    int64        `json:"seq" doc:"Last event included. Follow the event stream from here."`
	Events []core.Event `json:"events" doc:"In order, without their changes"`
}

// Unseen is what others did on a board, and the actor's own agents and scripts, that
// they haven't seen on any device.
func (s *Service) Unseen(ctx context.Context, id core.ID) (v Activity, err error) {
	return s.activity(ctx, id, func(ctx context.Context, a core.Actor, board core.ID) ([]core.Event, error) {
		return s.journal.Unseen(ctx, a.PersonID, board, activityPage)
	})
}

// See marks events of a board as seen by the actor, on every device.
func (s *Service) See(ctx context.Context, id core.ID, seen core.Seen) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if err := a.MayChange(); err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		b, _, err := s.board(ctx, a, id)
		if err != nil {
			return err
		}
		// Two devices can have seen the same.
		if n, err := s.journal.See(ctx, a.PersonID, b.ID, seen); err != nil || n == 0 {
			return err
		}
		return core.Publish(ctx, s.journal, a, core.Event{Type: "activity.seen", To: []core.ID{a.PersonID}, BoardID: b.ID, Seen: &seen, Changes: []core.Change{}})
	})
}

const activityPage = 500

// Activity is what was done on a board after one event and before another. No before is up to now.
func (s *Service) Activity(ctx context.Context, id core.ID, after, before int64) (v Activity, err error) {
	if before == 0 {
		before = math.MaxInt64
	}
	return s.activity(ctx, id, func(ctx context.Context, a core.Actor, board core.ID) ([]core.Event, error) {
		return s.journal.Told(ctx, a.OwnerID, board, after, before, activityPage)
	})
}

func (s *Service) activity(ctx context.Context, id core.ID, events func(ctx context.Context, a core.Actor, board core.ID) ([]core.Event, error)) (v Activity, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		b, _, err := s.board(ctx, a, id)
		if err != nil {
			return err
		}
		if v.Seq, err = s.journal.LastSeq(ctx, a.OwnerID); err != nil {
			return err
		}
		v.Events, err = events(ctx, a, b.ID)
		return err
	})
	return v, err
}

// unused refuses a chosen ID when something of what had it before is still kept. Otherwise the
// history of a deleted board, or the files of a deleted card, would turn up in the new one.
func unused(leftovers bool, err error) error {
	if err == nil && leftovers {
		return core.Conflict("That ID was used before. Choose another one.")
	}
	return err
}

type NewBoard struct {
	ID    *core.ID
	Name  string
	Code  string   // made from the name when empty
	Color string   // chosen in turn when empty
	Lists []string // To do, Doing and Done when nil
	// ListIDs are optional and match Lists.
	ListIDs []core.ID
}

func (s *Service) CreateBoard(ctx context.Context, n NewBoard) (b Board, err error) {
	name, err := line("The board name", n.Name, maxName)
	if err != nil {
		return b, err
	}
	id, err := core.OrNew(n.ID)
	if err != nil {
		return b, err
	}
	first := n.Lists == nil
	if first {
		n.Lists = firstLists
	}
	if len(n.ListIDs) > 0 && len(n.ListIDs) != len(n.Lists) {
		return b, core.Invalid("Give one ID for each list.")
	}
	err = s.write(ctx, "board.created", func(ctx context.Context, w *write) error {
		if n.Color == "" {
			existing, err := s.store.Boards(ctx, w.person)
			if err != nil {
				return err
			}
			n.Color = BoardColors[len(existing)%len(BoardColors)]
		}
		if err := oneOf("The color", n.Color, BoardColors); err != nil {
			return err
		}
		used, err := s.store.Codes(ctx, w.owner)
		if err != nil {
			return err
		}
		code := FreeCode(name, used)
		if n.Code != "" {
			if code, err = cleanCode(n.Code); err != nil {
				return err
			}
		}
		// They may have left while this waited.
		if _, err := s.store.PersonRef(ctx, w.owner, w.person); core.KindOf(err) == core.KindNotFound {
			return core.Unauthorized("Sign in first.")
		} else if err != nil {
			return err
		}
		b = Board{ID: id, Code: code, Name: name, Color: n.Color, CreatedAt: core.Now()}
		w.board, w.role = b.ID, core.Admin
		if err := s.store.InsertBoard(ctx, w.owner, b); err != nil {
			return err
		}
		if n.ID != nil {
			if err := unused(s.store.BoardLeftovers(ctx, w.owner, id)); err != nil {
				return err
			}
		}
		if err := s.store.SetBoardPerson(ctx, b.ID, w.person, core.Admin); err != nil {
			return err
		}
		if err := w.claim(ctx, b.ID, b.Code); err != nil {
			return err
		}
		w.set("board", b.ID, b)
		pos := ""
		for i, name := range n.Lists {
			if name, err = line("The list name", name, maxName); err != nil {
				return err
			}
			var lid *core.ID
			if len(n.ListIDs) > 0 {
				lid = &n.ListIDs[i]
			}
			listID, err := core.OrNew(lid)
			if err != nil {
				return err
			}
			if pos, err = between(pos, ""); err != nil {
				return err
			}
			l := List{ID: listID, BoardID: b.ID, Name: name, Color: "none", Position: pos}
			if first && i == len(firstLists)-1 {
				l.ShowLast, l.Done = firstShown, true
			}
			if err := s.store.InsertList(ctx, l); err != nil {
				return err
			}
			w.set("list", l.ID, l)
		}
		return nil
	})
	return b, err
}

type BoardPatch struct {
	Name  *string
	Code  *string
	Color *string
}

func (s *Service) UpdateBoard(ctx context.Context, id core.ID, p BoardPatch) (b Board, err error) {
	err = s.manage(ctx, "board.updated", func(ctx context.Context, w *write) error {
		if b, err = w.activeBoard(ctx, id); err != nil {
			return err
		}
		was := b
		if p.Name != nil {
			if b.Name, err = line("The board name", *p.Name, maxName); err != nil {
				return err
			}
		}
		if p.Code != nil {
			if b.Code, err = cleanCode(*p.Code); err != nil {
				return err
			}
			if err := w.claim(ctx, b.ID, b.Code); err != nil {
				return err
			}
		}
		if p.Color != nil {
			if err := oneOf("The color", *p.Color, BoardColors); err != nil {
				return err
			}
			b.Color = *p.Color
		}
		if b == was {
			return nil
		}
		if b.Name != was.Name {
			w.tell("renamed this board from “" + short(was.Name) + "”")
		}
		if b.Code != was.Code {
			w.tell("changed the code of this board from " + was.Code + " to " + b.Code)
		}
		if b.Color != was.Color {
			w.tell("changed the color of this board")
		}
		w.set("board", b.ID, b)
		return s.store.UpdateBoard(ctx, b)
	})
	return b, err
}

// MoveBoard puts a board somewhere else among those of the actor. Everyone has their own
// order, so this needs no more than seeing the board, and nobody else is told.
func (s *Service) MoveBoard(ctx context.Context, id core.ID, to Placement) error {
	if err := to.check(); err != nil {
		return err
	}
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if err := a.MayChange(); err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		b, _, err := s.board(ctx, a, id)
		if err != nil {
			return err
		}
		if b.ArchivedAt != nil {
			return core.Conflict("This board is archived. Restore it first.")
		}
		if to.After != nil && to.After.Clean() == b.ID {
			return nil
		}
		all, err := s.store.Boards(ctx, a.PersonID)
		if err != nil {
			return err
		}
		was := slices.IndexFunc(all, func(x BoardSummary) bool { return x.ID == b.ID })
		moved := all[was]
		all = slices.Delete(all, was, was+1)
		i := len(all)
		if to.After != nil {
			if i = slices.IndexFunc(all, func(x BoardSummary) bool { return x.ID == to.After.Clean() }) + 1; i == 0 {
				return core.Invalid("The board to place it after isn’t one of yours.")
			}
		} else if to.First {
			i = 0
		}
		if i == was {
			return nil
		}
		e := core.Event{Type: "boards.sorted", To: []core.ID{a.PersonID}}
		for n, x := range slices.Insert(all, i, moved) {
			if x.Place == n+1 {
				continue
			}
			if err := s.store.PlaceBoard(ctx, x.ID, a.PersonID, n+1); err != nil {
				return err
			}
			e.Changes = append(e.Changes, core.Set("place", x.ID, map[string]int{"place": n + 1}))
		}
		return core.Publish(ctx, s.journal, a, e)
	})
}

func (s *Service) ArchiveBoard(ctx context.Context, id core.ID) error {
	return s.manage(ctx, "board.archived", func(ctx context.Context, w *write) error {
		b, err := w.activeBoard(ctx, id)
		if err != nil {
			return err
		}
		b.ArchivedAt = ptr(core.Now())
		w.tell("archived this board")
		w.set("board", b.ID, b)
		return s.store.UpdateBoard(ctx, b)
	})
}

func (s *Service) RestoreBoard(ctx context.Context, id core.ID) error {
	return s.manage(ctx, "board.restored", func(ctx context.Context, w *write) error {
		b, err := w.enter(ctx, id)
		if err != nil || b.ArchivedAt == nil {
			return err
		}
		b.ArchivedAt = nil
		w.tell("restored this board")
		w.set("board", b.ID, b)
		return s.store.UpdateBoard(ctx, b)
	})
}

const archiveFirst = "Only archived items can be deleted. Archive it first."

func (s *Service) DeleteBoard(ctx context.Context, id core.ID) error {
	return s.manage(ctx, "board.deleted", func(ctx context.Context, w *write) error {
		b, err := w.enter(ctx, id)
		if err != nil {
			return err
		}
		if b.ArchivedAt == nil {
			return core.Conflict(archiveFirst)
		}
		// Afterwards, nobody is on it.
		people, err := s.store.BoardPeople(ctx, b.ID)
		if err != nil {
			return err
		}
		for _, p := range people {
			w.to = append(w.to, p.ID)
		}
		w.gone("board", b.ID)
		return s.store.DeleteBoard(ctx, b.ID)
	})
}

// Lists

type NewList struct {
	ID        *core.ID
	Name      string
	Color     string
	CardLimit int
	ShowLast  int
	ShowDays  bool
	Done      bool
	Placement Placement
}

func (s *Service) CreateList(ctx context.Context, board core.ID, n NewList) (l List, err error) {
	id, err := core.OrNew(n.ID)
	if err != nil {
		return l, err
	}
	if n.Color == "" {
		n.Color = "none"
	}
	err = s.write(ctx, "list.created", func(ctx context.Context, w *write) error {
		b, err := w.activeBoard(ctx, board)
		if err != nil {
			return err
		}
		l = List{ID: id, BoardID: b.ID}
		if err := l.apply(ListPatch{Name: &n.Name, Color: &n.Color, CardLimit: &n.CardLimit, ShowLast: &n.ShowLast, ShowDays: &n.ShowDays, Done: &n.Done}); err != nil {
			return err
		}
		siblings, err := s.store.Lists(ctx, b.ID)
		if err != nil {
			return err
		}
		if l.Position, err = place(siblings, n.Placement); err != nil {
			return err
		}
		w.setList(l)
		w.tell("added the list " + short(l.Name))
		return s.store.InsertList(ctx, l)
	})
	return l, err
}

type ListPatch struct {
	Name      *string
	Color     *string
	CardLimit *int
	ShowLast  *int
	ShowDays  *bool
	Done      *bool
	Collapsed *bool
}

func (l *List) apply(p ListPatch) (err error) {
	if p.Name != nil {
		if l.Name, err = line("The list name", *p.Name, maxName); err != nil {
			return err
		}
	}
	if p.Color != nil {
		if err := oneOf("The color", *p.Color, ListColors); err != nil {
			return err
		}
		l.Color = *p.Color
	}
	if p.CardLimit != nil {
		if *p.CardLimit < 0 || *p.CardLimit > maxCardLimit {
			return core.Invalid("The card limit must be between 0 and %d. 0 means no limit.", maxCardLimit)
		}
		l.CardLimit = *p.CardLimit
	}
	if p.ShowLast != nil {
		if *p.ShowLast < 0 || *p.ShowLast > maxCardLimit {
			return core.Invalid("The number of cards or days to show must be between 0 and %d. 0 shows all cards.", maxCardLimit)
		}
		l.ShowLast = *p.ShowLast
	}
	if p.ShowDays != nil {
		l.ShowDays = *p.ShowDays
	}
	if p.Done != nil {
		l.Done = *p.Done
	}
	if p.Collapsed != nil {
		l.Collapsed = *p.Collapsed
	}
	return nil
}

func (s *Service) UpdateList(ctx context.Context, id core.ID, p ListPatch) (l List, err error) {
	err = s.write(ctx, "list.updated", func(ctx context.Context, w *write) error {
		if l, err = w.activeList(ctx, id); err != nil {
			return err
		}
		was := l
		if err := l.apply(p); err != nil || l == was {
			return err
		}
		if l.Name != was.Name {
			w.tell("renamed the list " + short(was.Name) + " to " + short(l.Name))
		}
		if l.Color != was.Color {
			w.tell("changed the color of the list " + short(l.Name))
		}
		if l.CardLimit != was.CardLimit {
			w.tell("changed the card limit of the list " + short(l.Name))
		}
		if l.ShowLast != was.ShowLast || l.ShowDays != was.ShowDays {
			w.tell("changed which cards the list " + short(l.Name) + " shows")
		}
		if l.Done != was.Done && l.Done {
			w.tell("marked the cards in the list " + short(l.Name) + " as done")
		} else if l.Done != was.Done {
			w.tell("stopped counting the cards in the list " + short(l.Name) + " as done")
		}
		w.setList(l)
		return s.store.UpdateList(ctx, l)
	})
	return l, err
}

func (s *Service) MoveList(ctx context.Context, id core.ID, to Placement) (l List, err error) {
	err = s.write(ctx, "list.moved", func(ctx context.Context, w *write) error {
		if l, err = w.activeList(ctx, id); err != nil {
			return err
		}
		if to.After != nil && to.After.Clean() == l.ID {
			return nil
		}
		siblings, err := s.store.Lists(ctx, l.BoardID)
		if err != nil {
			return err
		}
		siblings = slices.DeleteFunc(siblings, func(x List) bool { return x.ID == l.ID })
		if l.Position, err = place(siblings, to); err != nil {
			return err
		}
		w.tell("moved the list " + short(l.Name))
		w.setList(l)
		return s.store.UpdateList(ctx, l)
	})
	return l, err
}

func (s *Service) ArchiveList(ctx context.Context, id core.ID) error {
	return s.write(ctx, "list.archived", func(ctx context.Context, w *write) error {
		l, err := w.activeList(ctx, id)
		if err != nil {
			return err
		}
		l.ArchivedAt = ptr(core.Now())
		w.tell("archived the list " + short(l.Name))
		w.setList(l)
		return s.store.UpdateList(ctx, l)
	})
}

// RestoreList puts a list back at the end of its board, with its cards.
func (s *Service) RestoreList(ctx context.Context, id core.ID) error {
	return s.write(ctx, "list.restored", func(ctx context.Context, w *write) error {
		l, err := s.store.List(ctx, w.person, id)
		if err != nil || l.ArchivedAt == nil {
			return err
		}
		if err := w.homeBoard(ctx, l.BoardID); err != nil {
			return err
		}
		siblings, err := s.store.Lists(ctx, l.BoardID)
		if err != nil {
			return err
		}
		if l.Position, err = place(siblings, Placement{}); err != nil {
			return err
		}
		l.ArchivedAt = nil
		w.tell("restored the list " + short(l.Name))
		if err := s.store.UpdateList(ctx, l); err != nil {
			return err
		}
		w.setList(l)
		cards, err := s.store.Cards(ctx, l.BoardID)
		if err != nil {
			return err
		}
		for _, c := range cards {
			if c.ListID == l.ID {
				w.setCard(c)
			}
		}
		return nil
	})
}

func (w *write) homeBoard(ctx context.Context, id core.ID) error {
	b, err := w.enter(ctx, id)
	if err != nil {
		return err
	}
	if b.ArchivedAt != nil {
		return core.Conflict("Restore its board first.")
	}
	return nil
}

func (s *Service) DeleteList(ctx context.Context, id core.ID) error {
	return s.write(ctx, "list.deleted", func(ctx context.Context, w *write) error {
		l, err := s.store.List(ctx, w.person, id)
		if err != nil {
			return err
		}
		if _, err := w.enter(ctx, l.BoardID); err != nil {
			return err
		}
		if l.ArchivedAt == nil {
			return core.Conflict(archiveFirst)
		}
		cards, err := s.store.CardsIn(ctx, l.ID)
		if err != nil {
			return err
		}
		w.list = l.ID
		w.gone("list", l.ID)
		for _, c := range cards {
			w.gone("card", c)
		}
		w.tell("deleted the list " + short(l.Name))
		return s.store.DeleteList(ctx, l.ID)
	})
}

// Archived lists what is in the archive and the actor may bring back, newest first. kind is card, list,
// board or empty for everything.
func (s *Service) Archived(ctx context.Context, kind string, before time.Time, limit int) ([]ArchivedItem, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	if kind != "" {
		if err := oneOf("The type", kind, []string{"card", "list", "board"}); err != nil {
			return nil, err
		}
	}
	if before.IsZero() {
		before = core.Now().Add(time.Hour)
	}
	if limit <= 0 || limit > 200 {
		limit = 100
	}
	return s.store.Archived(ctx, a.PersonID, kind, before, limit)
}

func ptr[T any](v T) *T { return &v }
