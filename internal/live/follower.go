package live

import (
	"context"
	"maps"

	"github.com/ubermuda/boardie/internal/core"
)

// Follower is one reader of the live updates. It only wakes up for what its person may
// get to see, because waking everybody for every change is most of the work when many
// people are online. It can still get other events along with those, so whoever reads
// them checks each one.
type Follower struct {
	hub    *Hub
	owner  core.ID
	topic  *topic
	person core.ID
	board  core.ID // the only one it follows, or empty

	// The rest is guarded by topic.mu.
	after  int64     // the last event it had
	due    int64     // the first one after that which may be for it, or 0
	nudged bool      // see Hub.Nudge
	on     []core.ID // the boards that wake it
	// moved is the last event that may have changed which boards the person sees. Until See
	// says which ones those are, every event wakes it: what comes next can be about a
	// board that it doesn't know of yet.
	moved  int64
	unsure bool
	wake   chan struct{} // has room for one
}

type set map[*Follower]struct{}

// readers are the followers of a topic, by what wakes them.
type readers struct {
	all      set
	unsure   set
	byPerson map[core.ID]set
	byBoard  map[core.ID]set
}

func newTopic(last int64) *topic {
	return &topic{last: last, readers: readers{all: set{}, unsure: set{}, byPerson: map[core.ID]set{}, byBoard: map[core.ID]set{}}}
}

func put(in map[core.ID]set, id core.ID, f *Follower) {
	if in[id] == nil {
		in[id] = set{}
	}
	in[id][f] = struct{}{}
}

func drop(in map[core.ID]set, id core.ID, f *Follower) {
	delete(in[id], f)
	if len(in[id]) == 0 {
		delete(in, id)
	}
}

// Follow starts after an event, for a person who may see some boards, or one of them.
// Call See before the first Next, and Close at the end.
func (h *Hub) Follow(ctx context.Context, owner, person, board core.ID, after int64) (*Follower, error) {
	t, err := h.topic(ctx, owner)
	if err != nil {
		return nil, err
	}
	f := &Follower{hub: h, owner: owner, topic: t, person: person, board: board, after: after, due: after + 1, unsure: true, wake: make(chan struct{}, 1)}
	t.mu.Lock()
	defer t.mu.Unlock()
	t.all[f], t.unsure[f] = struct{}{}, struct{}{}
	put(t.byPerson, person, f)
	return f, nil
}

func (f *Follower) Close() {
	t := f.topic
	t.mu.Lock()
	defer t.mu.Unlock()
	delete(t.all, f)
	delete(t.unsure, f)
	drop(t.byPerson, f.person, f)
	f.leaveBoards()
}

func (f *Follower) leaveBoards() {
	for _, b := range f.on {
		drop(f.topic.byBoard, b, f)
	}
	f.on = nil
}

// See says which boards the person sees, read after the last Next returned.
func (f *Follower) See(boards map[core.ID]bool) {
	t := f.topic
	t.mu.Lock()
	defer t.mu.Unlock()
	f.leaveBoards()
	for b := range boards {
		if f.board == "" || f.board == b {
			f.on = append(f.on, b)
			put(t.byBoard, b, f)
		}
	}
	// What was read can be from before an event that is still to come.
	if f.moved <= f.after {
		f.unsure = false
		delete(t.unsure, f)
	}
}

// Restart goes on after another event. Call See after it.
func (f *Follower) Restart(after int64) {
	t := f.topic
	t.mu.Lock()
	defer t.mu.Unlock()
	f.after, f.due, f.unsure = after, after+1, true
	t.unsure[f] = struct{}{}
}

func (f *Follower) ring() {
	select {
	case f.wake <- struct{}{}:
	default: // it is awake
	}
}

// Next returns what is new, waiting until there is something. ok is false when events
// that it didn't have are no longer kept, and the reader must start over. Without events, it
// was nudged.
func (f *Follower) Next(ctx context.Context) (events []core.Event, ok bool, err error) {
	t, journal := f.topic, f.hub.journal
	for {
		t.mu.Lock()
		nudged := f.nudged
		f.nudged = false
		if f.due == 0 {
			t.mu.Unlock()
			if nudged {
				return nil, true, nil
			}
			select {
			case <-ctx.Done():
				return nil, false, ctx.Err()
			case <-f.wake:
			}
			continue
		}
		// Nothing before that is for it.
		f.after = max(f.after, f.due-1)
		after, last := f.after, t.last
		if n := len(t.events); n > 0 && t.events[0].Seq <= after+1 && after < last {
			held := t.events[after+1-t.events[0].Seq:]
			f.after, f.due = last, 0
			t.mu.Unlock()
			return held, true, nil
		}
		if after == last {
			f.due = 0
		}
		t.mu.Unlock()
		if after < last {
			events, ok, err := journal.Since(ctx, f.owner, after, batch, batchSize)
			if err != nil || !ok {
				return nil, ok, err
			}
			t.mu.Lock()
			if len(events) > 0 {
				f.after = events[len(events)-1].Seq
			}
			if f.due = 0; f.after < t.last && len(events) > 0 {
				f.due = f.after + 1
			}
			t.mu.Unlock()
			if len(events) > 0 {
				return events, true, nil
			}
		}
		if after > last {
			// The reader is ahead, for example after a backup was restored. The
			// database knows better than this process, which may be behind.
			now, err := journal.LastSeq(ctx, f.owner)
			if err != nil || after > now {
				return nil, false, err
			}
			t.mu.Lock()
			if f.due = 0; after < t.last {
				f.due = after + 1
			}
			t.mu.Unlock()
		}
		if nudged {
			return nil, true, nil
		}
	}
}

// wake rings for those whom an event may be for. The caller holds the lock.
func (t *topic) wake(e core.Event) {
	ring := func(f *Follower) {
		if e.Seq <= f.after {
			return // read from the database already
		}
		if f.due == 0 {
			f.due = e.Seq
		}
		if e.Moves(f.person) {
			f.moved, f.unsure = e.Seq, true
			t.unsure[f] = struct{}{}
		}
		f.ring()
	}
	each := func(s set) {
		for f := range s {
			ring(f)
		}
	}
	each(t.unsure)
	for _, person := range e.Moved() {
		each(t.byPerson[person])
	}
	switch {
	case len(e.To) > 0:
		for _, person := range e.To {
			each(t.byPerson[person])
		}
	case e.BoardID != "":
		each(t.byBoard[e.BoardID])
	default:
		each(t.all)
	}
}

// missed rings for everybody, because events from one on are gone before anybody saw
// what they were about. The caller holds the lock.
func (t *topic) missed(from int64) {
	for f := range t.all {
		if from <= f.after {
			continue
		}
		if f.due == 0 {
			f.due = from
		}
		f.ring()
	}
}

// Nudge wakes those who see a board for something that isn't an event.
func (h *Hub) Nudge(board core.ID) {
	h.mu.Lock()
	all := maps.Clone(h.topics)
	h.mu.Unlock()
	for _, t := range all {
		t.mu.Lock()
		for _, s := range []set{t.byBoard[board], t.unsure} {
			for f := range s {
				f.nudged = true
				f.ring()
			}
		}
		t.mu.Unlock()
	}
}
