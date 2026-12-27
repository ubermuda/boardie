// Package live pushes events to whoever follows them: open boards, scripts,
// and other modules.
package live

import (
	"context"
	"log/slog"
	"slices"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

const (
	// Recent events held in memory for each owner. Older ones come from the database.
	kept     = 1024
	keptSize = 8 << 20
	// A batch is small because an event can have a whole description in it, and many
	// readers can hold one at the same time.
	batch     = 50
	batchSize = 256 << 10
)

type Hub struct {
	journal core.Journal
	feed    core.Feed

	mu       sync.Mutex
	topics   map[core.ID]*topic
	handlers []func(ctx context.Context, owner core.ID, e core.Event)
	access   context.Context // see Access
	doubt    context.CancelFunc

	pulling sync.Mutex // so that events are handled one at a time
}

type topic struct {
	mu     sync.Mutex
	events []core.Event  // the most recent ones, without holes
	last   int64         // sequence number of the newest event seen
	wake   chan struct{} // closed when events arrive
	again  *time.Timer   // when to try again after an error, see pull
}

func NewHub(j core.Journal, f core.Feed) *Hub {
	h := &Hub{journal: j, feed: f, topics: map[core.ID]*topic{}}
	h.access, h.doubt = context.WithCancel(context.Background())
	return h
}

// Access returns a context that ends as soon as somebody may have lost access.
// Whoever passes events on takes it first, then checks that the reader still has
// access, and does both again when it ends.
func (h *Hub) Access() context.Context {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.access
}

// On calls fn for each event, one at a time. Call it before Run. An event may
// be missed while the server is down, so handlers also need a way to catch up.
func (h *Hub) On(fn func(ctx context.Context, owner core.ID, e core.Event)) {
	h.handlers = append(h.handlers, fn)
}

// Run follows the feed until ctx ends.
func (h *Hub) Run(ctx context.Context) {
	for ctx.Err() == nil {
		err := h.feed.Listen(ctx, func(owner core.ID, seq int64) { h.notify(ctx, owner, seq) })
		if ctx.Err() == nil {
			slog.Warn("live updates lost the database, trying again", "error", err)
			select {
			case <-ctx.Done():
			case <-time.After(time.Second):
			}
		}
	}
}

func (h *Hub) notify(ctx context.Context, owner core.ID, seq int64) {
	if owner == "" {
		h.mu.Lock()
		h.doubt()
		h.access, h.doubt = context.WithCancel(context.Background())
		all := make(map[core.ID]*topic, len(h.topics))
		for id, t := range h.topics {
			all[id] = t
		}
		h.mu.Unlock()
		for id, t := range all {
			h.pull(ctx, id, t)
		}
		return
	}
	h.mu.Lock()
	t, ok := h.topics[owner]
	if !ok {
		t = &topic{last: seq - 1, wake: make(chan struct{})}
		h.topics[owner] = t
	}
	h.mu.Unlock()
	h.pull(ctx, owner, t)
}

// retry is how long to wait after new events couldn't be read.
const retry = time.Second

// pull loads what is new. After an error it tries again by itself, because the
// next event, which would bring the others along, can be a long time away.
func (h *Hub) pull(ctx context.Context, owner core.ID, t *topic) {
	h.pulling.Lock()
	defer h.pulling.Unlock()
	if t.again != nil {
		t.again.Stop()
		t.again = nil
	}
	if err := h.load(ctx, owner, t); err != nil && ctx.Err() == nil {
		slog.Warn("reading new events failed, trying again", "error", err)
		t.again = time.AfterFunc(retry, func() { h.pull(ctx, owner, t) })
	}
}

func (h *Hub) load(ctx context.Context, owner core.ID, t *topic) error {
	for {
		t.mu.Lock()
		last := t.last
		t.mu.Unlock()
		events, ok, err := h.journal.Since(ctx, owner, last, batch, batchSize)
		if err != nil {
			return err
		}
		if len(events) == 0 {
			return nil
		}
		t.mu.Lock()
		if !ok {
			t.events = nil
		}
		t.events = append(forget(t.events, events), events...)
		if n := tooMany(t.events); n > 0 {
			t.events = append([]core.Event(nil), t.events[n:]...)
		}
		t.last = events[len(events)-1].Seq
		close(t.wake)
		t.wake = make(chan struct{})
		t.mu.Unlock()
		for _, e := range events {
			for _, fn := range h.handlers {
				fn(ctx, owner, e)
			}
		}
		// Large ones can be fewer.
		if len(events) < batch && size(events) < batchSize/16 {
			return nil
		}
	}
}

// size is roughly how much memory events take.
func size(events []core.Event) (n int) {
	for _, e := range events {
		n += 512 // for everything but the new values
		for _, c := range e.Changes {
			n += 64 + len(c.Value)
		}
	}
	return n
}

// forget does to the events in memory what the database did to the kept ones. Readers may
// hold the old ones, so it returns others.
func forget(events, later []core.Event) []core.Event {
	for _, l := range later {
		if !l.Deletes() {
			continue
		}
		events = slices.Clone(events)
		for i, e := range events {
			events[i], _ = e.Without(l)
		}
	}
	return events
}

// tooMany returns how many of the oldest events have to go.
func tooMany(events []core.Event) int {
	all := 0
	for i := len(events) - 1; i >= 0; i-- {
		if all += size(events[i : i+1]); all > keptSize || len(events)-i > kept {
			return i + 1
		}
	}
	return 0
}

func (h *Hub) topic(ctx context.Context, owner core.ID) (*topic, error) {
	h.mu.Lock()
	t, ok := h.topics[owner]
	h.mu.Unlock()
	if ok {
		return t, nil
	}
	last, err := h.journal.LastSeq(ctx, owner)
	if err != nil {
		return nil, err
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if t, ok := h.topics[owner]; ok {
		return t, nil
	}
	t = &topic{last: last, wake: make(chan struct{})}
	h.topics[owner] = t
	return t, nil
}

// Next returns the events after seq, waiting until there is one. ok is false
// when events after seq are no longer kept, and the reader must start over.
func (h *Hub) Next(ctx context.Context, owner core.ID, after int64) (events []core.Event, ok bool, err error) {
	t, err := h.topic(ctx, owner)
	if err != nil {
		return nil, false, err
	}
	for {
		t.mu.Lock()
		last, wake := t.last, t.wake
		var held []core.Event
		if n := len(t.events); n > 0 && t.events[0].Seq <= after+1 && after < last {
			held = t.events[after+1-t.events[0].Seq:]
		}
		t.mu.Unlock()
		if len(held) > 0 {
			return held, true, nil
		}
		if after < last {
			events, ok, err := h.journal.Since(ctx, owner, after, batch, batchSize)
			if err != nil || len(events) > 0 || !ok {
				return events, ok, err
			}
		}
		if after > last {
			// The reader is ahead, for example after a backup was restored. The
			// database knows better than this process, which may be behind.
			now, err := h.journal.LastSeq(ctx, owner)
			if err != nil {
				return nil, false, err
			}
			if after > now {
				return nil, false, nil
			}
		}
		select {
		case <-ctx.Done():
			return nil, false, ctx.Err()
		case <-wake:
		}
	}
}
