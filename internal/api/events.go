package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"reflect"
	"strings"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/live"
	"github.com/ubermuda/boardie/internal/room"
)

// heartbeat is how long a stream says nothing at most. That keeps the connection
// open, and lets the other side notice when it is gone. Access is checked again then too, because a session or token can expire
// without anything happening. When access is taken away, that is noticed at once.
const heartbeat = 15 * time.Second

const eventsDoc = `Follow every change as it happens, as [server-sent events](https://developer.mozilla.org/docs/Web/API/Server-sent_events).

- ` + "`change`" + `: something changed. The data is an Event and the ID is its sequence number.
- ` + "`working`" + `: somebody is busy on a card right now, or not any more. The data has ` + "`cardId`, `boardId`, `who`" + `, and ` + "`on`" + `: ` + "`thinking`, `comment`, or `description`" + `. Without ` + "`on`" + ` they stopped. It isn’t a change: it has no ID, and isn’t kept. After connecting you get the ones there are, so forget those from before. You don’t get your own.
- ` + "`reset`" + `: events after the one you gave are no longer kept. Load what you need again and continue from the ` + "`seq`" + ` in the data.
- ` + "`ping`" + `: sent when there was nothing else to send for 15 seconds, also while other boards change. The first one comes at once, and its ` + "`seq`" + ` is the last event from before you connected. Its ` + "`version`" + ` is the version of Boardie that is running.

To miss nothing, load a board or card first, then pass its ` + "`seq`" + ` as ` + "`after`" + `. When reconnecting, pass the last ID you saw, as ` + "`after`" + ` or in the Last-Event-ID header. Events are kept for 7 days. You only get what happens on boards you are on, and the last thing about one you are taken off is ` + "`board.removed`" + `. The stream ends as soon as you lose access.`

func (s *Server) eventRoutes(api huma.API) {
	op := operation("GET", "/events", "follow-events", "Live updates", "Follow changes", eventsDoc)
	event := api.OpenAPI().Components.Schemas.Schema(reflect.TypeFor[core.Event](), true, "Event")
	op.Responses = map[string]*huma.Response{"200": {
		Description: "A stream that stays open",
		Content:     map[string]*huma.MediaType{"text/event-stream": {Schema: event}},
	}}
	huma.Register(api, op, func(ctx context.Context, in *struct {
		After       int64   `query:"after" default:"-1" minimum:"-1" doc:"Sequence number to continue after. Without it, only new events are sent."`
		LastEventID string  `header:"Last-Event-ID"`
		Board       core.ID `query:"board" doc:"Only events of this board, by ID or code"`
	}) (*huma.StreamResponse, error) {
		a, err := core.ActorFrom(ctx)
		if err != nil {
			return nil, answer(err)
		}
		if in.Board != "" {
			if in.Board, err = s.Boards.BoardID(ctx, in.Board); err != nil {
				return nil, answer(err)
			}
		}
		var after int64
		if _, err := fmt.Sscan(in.LastEventID, &after); err != nil {
			if after = in.After; after >= 0 {
				// as asked
			} else if after, err = s.Journal.LastSeq(ctx, a.OwnerID); err != nil {
				return nil, answer(err)
			}
		}
		leave, err := s.streams.Enter(ctx, room.Whose(a), 1)
		if err != nil {
			return nil, answer(err)
		}
		return &huma.StreamResponse{Body: func(hc huma.Context) {
			defer leave()
			r, w := humachi.Unwrap(hc)
			s.stream(r.Context(), w, a, after, in.Board)
		}}, nil
	})
}

func (s *Server) stream(ctx context.Context, w http.ResponseWriter, a core.Actor, after int64, board core.ID) {
	ctx, stop := context.WithCancel(ctx)
	defer stop()
	defer context.AfterFunc(s.Stopping, stop)()
	out := http.NewResponseController(w)
	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-store")
	h.Set("X-Accel-Buffering", "no") // nginx
	var said time.Time
	send := func(format string, args ...any) bool {
		said = time.Now()
		out.SetWriteDeadline(said.Add(heartbeat))
		_, err := fmt.Fprintf(w, format, args...)
		return err == nil
	}
	var access context.Context
	var checked time.Time
	check := func() bool {
		access, checked = s.Hub.Access(), time.Now()
		return visitor(ctx).Still(ctx)
	}
	// It may have ended since the request came in.
	if !check() {
		return
	}
	now, err := s.Journal.LastSeq(ctx, a.OwnerID)
	if err != nil {
		return
	}
	// Somebody can be put on a board or taken off it at any time. An event says so, and is
	// always before the ones that depend on it.
	f, err := s.Hub.Follow(ctx, a.OwnerID, a.PersonID, board, after)
	if err != nil {
		return
	}
	defer f.Close()
	var on map[core.ID]bool
	look := func() bool {
		if on, err = s.Boards.Sees(ctx, a.PersonID); err != nil {
			return false
		}
		f.See(on)
		return true
	}
	sees := func(board core.ID) bool { return on[board] }
	if !look() {
		return
	}
	// Something to read at once tells the other side it is connected, and which
	// of the events that follow are from before that. A page that was open during an
	// update sees by the version that it is from before it.
	if !send("event: ping\ndata: {\"seq\":%d,\"version\":%q}\n\n", now, s.Version) || out.Flush() != nil {
		return
	}
	// told are the signs that the reader has. Only what is different is sent.
	told := map[live.SignKey]core.Sign{}
	signed := func() bool {
		all := s.Signs.On(func(b core.ID) bool { return sees(b) && (board == "" || b == board) })
		shown := func(is core.Sign) bool { return !a.Ref().Is(is.Who) }
		say := func(is core.Sign) bool {
			b, err := json.Marshal(is)
			return err == nil && send("event: working\ndata: %s\n\n", b)
		}
		before := len(told)
		for k, was := range told {
			if is, ok := all[k]; !ok || !shown(is.Sign) {
				delete(told, k)
				was.On = ""
				if !say(was) {
					return false
				}
			}
		}
		var fresh []live.SignKey
		for k, is := range all {
			if shown(is.Sign) && told[k].On != is.On {
				fresh = append(fresh, k)
			}
		}
		more := false
		if len(fresh) > 0 {
			// Signs come at once, but the event that takes the reader off a board may still be
			// on its way.
			still, err := s.Boards.Sees(ctx, a.PersonID)
			if err != nil {
				return false
			}
			for _, k := range fresh {
				is := all[k]
				if !still[is.BoardID] {
					continue
				}
				told[k], more = is.Sign, true
				if !say(is.Sign) {
					return false
				}
			}
		}
		return !more && len(told) == before || out.Flush() == nil
	}
	for {
		if !signed() {
			return
		}
		wait, cancel := context.WithDeadline(ctx, said.Add(s.Heartbeat))
		unhook := context.AfterFunc(access, cancel)
		events, ok, err := f.Next(wait)
		unhook()
		woken := wait.Err() != nil
		cancel()
		if ctx.Err() != nil {
			return
		}
		// Also when there is always something new to send.
		if (access.Err() != nil || time.Since(checked) >= s.Heartbeat) && !check() {
			return
		}
		switch {
		case err != nil && woken:
			// Nothing is new, or it is read again.
		case err != nil:
			return // the reader reconnects
		case !ok:
			if after, err = s.Journal.LastSeq(ctx, a.OwnerID); err != nil || !send("event: reset\ndata: {\"seq\":%d}\n\n", after) {
				return
			}
			f.Restart(after)
			// What isn't kept any more may have been about the reader, or about who is on a board.
			if !check() || !look() {
				return
			}
			if board != "" && !sees(board) {
				out.Flush()
				return
			}
			events = nil // the reader starts over from the number in the reset
		}
		for _, e := range events {
			if e.Moves(a.PersonID) && !look() {
				return
			}
			if !e.For(a.PersonID, sees) {
				continue
			}
			// This may have been about the reader itself.
			if (strings.HasPrefix(e.Type, "agent.") || e.Type == "person.removed") && !check() {
				return
			}
			// Agents and scripts only follow boards.
			if a.Automated() && e.BoardID == "" {
				continue
			}
			// Only the devices of the person need to know what was seen.
			if e.Seen != nil && a.Automated() {
				continue
			}
			if board != "" && e.BoardID != board {
				continue
			}
			e.To = nil
			b, err := json.Marshal(e)
			if err != nil || !send("event: change\nid: %d\ndata: %s\n\n", e.Seq, b) {
				return
			}
			if e.Type == "board.removed" && board != "" {
				out.Flush()
				return
			}
		}
		// What happened may all be about something that this reader doesn't follow.
		if time.Since(said) >= s.Heartbeat && !send("event: ping\ndata: {}\n\n") {
			return
		}
		if out.Flush() != nil {
			return
		}
	}
}
