package core

import (
	"context"
	"encoding/json"
	"slices"
	"sync/atomic"
	"time"
)

// Event is something that happened. Every change publishes exactly one, saved
// together with the change itself. Live updates are built on events, and
// plugins will be.
type Event struct {
	Seq      int64     `json:"seq" doc:"Increases by one with every event. Pass the last one you saw as after to continue from there."`
	Type     string    `json:"type" doc:"What happened, for example card.moved"`
	At       time.Time `json:"at"`
	Actor    ActorRef  `json:"actor"`
	BoardID  ID        `json:"boardId,omitempty"`
	CardID   ID        `json:"cardId,omitempty"`
	Title    string    `json:"title,omitempty" doc:"Title of the card, when it is about one"`
	Code     string    `json:"code,omitempty" doc:"Code of that card at the time, such as HOME-42"`
	ListID   ID        `json:"listId,omitempty" doc:"The list it is about, or the one that the card is in from then on"`
	From     *ListRef  `json:"from,omitempty" doc:"With card.moved to another list: the one it was in. Absent when only its place in the list changed."`
	Did      []string  `json:"did,omitempty" doc:"What was done, in words that read after the name of the actor. Absent for what isn't worth telling, such as another place in the same list."`
	Assignee *ActorRef `json:"assignee,omitempty" doc:"With card.assigned: who has the card from then on. Absent when nobody does"`
	Comment  ID        `json:"commentId,omitempty" doc:"The comment it is about"`
	Excerpt  string    `json:"excerpt,omitempty" doc:"The start of a new or edited comment, or of what is new in the description, as plain text"`
	Client   string    `json:"client,omitempty" doc:"What the caller sent as Boardie-Client, so a program can recognize its own changes"`
	Seen     *Seen     `json:"seen,omitempty" doc:"With activity.seen: which events of the board count as seen from now on"`
	// To is who gets to see it. When empty, that is everyone on its board, or everyone
	// when it has none.
	To      []ID     `json:"to,omitempty" hidden:"true"`
	Changes []Change `json:"changes" doc:"New values of everything that changed. Apply them in order."`
}

// Sign says that somebody is busy on a card right now. It isn't an event: it has no
// number, and isn't kept.
type Sign struct {
	CardID  ID       `json:"cardId"`
	BoardID ID       `json:"boardId"`
	Who     ActorRef `json:"who"`
	On      string   `json:"on,omitempty"`
}

// What a sign can be on.
const (
	OnThinking    = "thinking"
	OnComment     = "comment"
	OnDescription = "description"
)

// ListRef names a list in an event.
type ListRef struct {
	ID   ID     `json:"id"`
	Name string `json:"name" doc:"Its name at the time"`
}

// Seen are the events after one and up to and including another.
type Seen struct {
	After   int64 `json:"after" minimum:"0"`
	Through int64 `json:"through" minimum:"0"`
}

// Unseen says whether an event waits until those on its board have seen it.
func (e Event) Unseen() bool { return e.BoardID != "" && len(e.Did) > 0 && len(e.To) == 0 }

// nobody is a valid ID that no person has.
const nobody ID = "00000000-0000-0000-0000-000000000000"

// SeenBy is the person who needs no telling, on any device: the one who did it. What
// their agents and scripts did, they do want to know.
func (e Event) SeenBy() ID {
	if e.Actor.Automated {
		return nobody
	}
	return e.Actor.PersonID
}

// For says whether an event is for a person, who sees some of the boards.
func (e Event) For(person ID, sees func(board ID) bool) bool {
	switch {
	case len(e.To) > 0:
		return slices.Contains(e.To, person)
	case e.BoardID != "":
		return sees(e.BoardID)
	}
	return true
}

// Moved returns the people who may see another board from then on, or one less.
func (e Event) Moved() []ID {
	switch e.Type {
	case "board.created":
		return []ID{e.Actor.PersonID}
	case "board.removed":
		return e.To
	case "board.shared":
		var people []ID
		for _, c := range e.Changes {
			if c.Kind == "member" {
				people = append(people, c.ID)
			}
		}
		return people
	}
	return nil
}

// Moves says whether a person is one of them.
func (e Event) Moves(person ID) bool { return slices.Contains(e.Moved(), person) }

// Change is the new value of one thing, or its removal.
type Change struct {
	Kind  string          `json:"kind" enum:"board,list,card,description,checklist,item,link,comment,history,attachment,agent,update,person,member,asking,place"`
	ID    ID              `json:"id"`
	Value json.RawMessage `json:"value,omitempty" doc:"The new value. Absent when it is gone."`
}

func Set(kind string, id ID, v any) Change {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err) // only our own plain structs get here
	}
	return Change{Kind: kind, ID: id, Value: b}
}

func Gone(kind string, id ID) Change { return Change{Kind: kind, ID: id} }

// Deletes says whether an event is the end of something that others hold texts of.
func (e Event) Deletes() bool {
	return slices.ContainsFunc(e.Changes, func(c Change) bool { return c.gone() })
}

func (c Change) gone() bool {
	return c.Value == nil && slices.Contains([]string{"card", "checklist", "item", "link", "comment", "attachment"}, c.Kind)
}

// Gone returns the things that an event deletes.
func (e Event) Gone() []ID {
	var ids []ID
	for _, c := range e.Changes {
		if c.gone() {
			ids = append(ids, c.ID)
		}
	}
	return ids
}

// Things returns what an event holds texts of, each once. The journal keeps them next to
// it, so that Without gets every event it has to change when one of them is deleted.
func (e Event) Things() []ID {
	var ids []ID
	add := func(id ID) {
		if id != "" {
			ids = append(ids, id)
		}
	}
	add(e.CardID)
	for _, c := range e.Changes {
		if c.Value != nil && slices.Contains([]string{"card", "description", "checklist", "item", "link", "comment", "attachment"}, c.Kind) {
			add(c.ID)
		}
	}
	slices.Sort(ids)
	return slices.Compact(ids)
}

// Without returns an event as it is once a later one has deleted things: without their
// values and texts, so that nobody can read them back. changed is false when it had none.
func (e Event) Without(later Event) (kept Event, changed bool) {
	gone := func(id ID) bool {
		return id != "" && slices.ContainsFunc(later.Changes, func(c Change) bool { return c.gone() && c.ID == id })
	}
	card := gone(e.CardID)
	kept = e
	kept.Changes = []Change{}
	for _, c := range e.Changes {
		if c.Value == nil || !gone(c.ID) && (!card || slices.Contains([]string{"board", "list", "card", "member"}, c.Kind)) {
			kept.Changes = append(kept.Changes, c)
		}
	}
	if card || gone(e.Comment) {
		kept.Excerpt = ""
	}
	return kept, kept.Excerpt != e.Excerpt || len(kept.Changes) != len(e.Changes)
}

// Transactor runs work as one unit. Calls nest: an inner call joins the outer one.
type Transactor interface {
	// InTx runs changes. Others wait until it ends, so fn uses only the
	// database: no network, no files.
	InTx(ctx context.Context, fn func(ctx context.Context) error) error
	// InSnapshot runs reads that all see the same moment.
	InSnapshot(ctx context.Context, fn func(ctx context.Context) error) error
}

// Journal stores events in order, one sequence per install, which goes by its owner.
type Journal interface {
	// Lock makes the caller's transaction the owner's only writer until it ends,
	// so events are numbered in the order they become visible.
	Lock(ctx context.Context, owner ID) error
	Append(ctx context.Context, owner ID, e Event) (Event, error)
	// Forget rewrites the events before one that deletes something, see Event.Without.
	Forget(ctx context.Context, owner ID, e Event) error
	LastSeq(ctx context.Context, owner ID) (int64, error)
	// Since returns events after seq, at most limit, and none after they are size bytes
	// together. ok is false when some have been pruned.
	Since(ctx context.Context, owner ID, seq int64, limit, size int) (events []Event, ok bool, err error)
	// Told returns the newest events of a board between two others that say what was
	// done, in order and without their changes.
	Told(ctx context.Context, owner, board ID, after, before int64, limit int) ([]Event, error)
	// Unseen returns the newest events of a board that a person hasn't seen yet, like Told.
	Unseen(ctx context.Context, person, board ID, limit int) ([]Event, error)
	// See marks them as seen, and returns how many weren't.
	See(ctx context.Context, person, board ID, s Seen) (int64, error)
	Prune(ctx context.Context, olderThan time.Time) error
}

// Feed reports that an owner has events up to seq, from any server process.
// An empty owner means: catch up with everyone, and check again who has access.
// That comes after changes that can end access, and when something may have been
// missed. It blocks until ctx ends.
type Feed interface {
	Listen(ctx context.Context, notify func(owner ID, seq int64)) error
}

// Receipt collects the sequence number of the last event a request caused.
type Receipt struct{ seq atomic.Int64 }

func (r *Receipt) Seq() int64 { return r.seq.Load() }

type receiptKey struct{}

func WithReceipt(ctx context.Context) (context.Context, *Receipt) {
	r := &Receipt{}
	return context.WithValue(ctx, receiptKey{}, r), r
}

type clientKey struct{}

// WithClient remembers which program is making the changes.
func WithClient(ctx context.Context, name string) context.Context {
	return context.WithValue(ctx, clientKey{}, name)
}

// Publish appends an event to the journal on behalf of the actor, who has to be
// allowed to change things.
func Publish(ctx context.Context, j Journal, a Actor, e Event) error {
	if err := a.MayChange(); err != nil {
		return err
	}
	e.Actor = a.Ref()
	e.Client, _ = ctx.Value(clientKey{}).(string)
	if e.At.IsZero() {
		e.At = Now()
	}
	e, err := j.Append(ctx, a.OwnerID, e)
	if err != nil {
		return err
	}
	if e.Deletes() {
		if err := j.Forget(ctx, a.OwnerID, e); err != nil {
			return err
		}
	}
	// The caller waits for this one in their live stream, so it has to get there.
	if r, ok := ctx.Value(receiptKey{}).(*Receipt); ok && (len(e.To) == 0 || slices.Contains(e.To, a.PersonID)) {
		r.seq.Store(e.Seq)
	}
	return nil
}

// Now is the current time at the precision the database keeps.
func Now() time.Time { return time.Now().UTC().Truncate(time.Microsecond) }
