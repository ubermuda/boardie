package mcpserver

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"sync"
	"time"

	"golang.org/x/sync/semaphore"

	"github.com/ubermuda/boardie/internal/core"
)

// MCP has no way to send a file in pieces: it is in memory as a whole, a few times over
// while it is made into text and JSON. See ADR-016.
const (
	mostMB   = 3 // of one file, in either direction
	mostFile = mostMB << 20
	mostBody = mostFile*4/3 + 256<<10 // the same file as base64, and what is around it
	least    = 64 << 10               // so little that it doesn't count, or counts as this

	// What all agents together can have in memory at once.
	allFiles  = 4 * mostFile
	allBodies = 4 * mostBody
)

// These are variables for tests, which can't wait that long.
var (
	patience = 15 * time.Second // for others to be done
	transfer = 2 * time.Minute  // for one large message to go over the network
)

// room limits how much large messages take together. A share is kept until the answer is
// sent, because somebody who reads slowly keeps it in memory all that time.
type room struct{ files, bodies *semaphore.Weighted }

func newRoom() *room {
	return &room{files: semaphore.NewWeighted(allFiles), bodies: semaphore.NewWeighted(allBodies)}
}

var errBusy = core.Unavailable("Other large files are being sent right now. Wait a moment and try again.")

func take(ctx context.Context, from *semaphore.Weighted, n int64) error {
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	if from.Acquire(ctx, n) != nil {
		return errBusy
	}
	return nil
}

// share is what one request holds.
type share struct {
	room *room
	out  *http.ResponseController

	mu   sync.Mutex
	file int64
	over bool
}

type shareKey struct{}

// forFile waits until there is room for a file of this size. The room is free again when
// the answer is sent.
func forFile(ctx context.Context, size int64) error {
	s := ctx.Value(shareKey{}).(*share)
	size = max(size, least)
	if err := take(ctx, s.room.files, size); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.over { // the agent is gone already
		s.room.files.Release(size)
		return context.Canceled
	}
	s.file += size
	s.out.SetWriteDeadline(time.Now().Add(transfer))
	return nil
}

func (s *share) end() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.over = true
	s.room.files.Release(s.file)
}

func (m *room) limit(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		size := r.ContentLength
		if size > mostBody {
			w.Header().Set("Connection", "close")
			http.Error(w, "This message is too large. "+tooMuch, http.StatusRequestEntityTooLarge)
			return
		}
		out := http.NewResponseController(w)
		if size < 0 { // it doesn't say
			size = mostBody
		}
		if size > least {
			if err := take(r.Context(), m.bodies, size); err != nil {
				w.Header().Set("Retry-After", "5")
				http.Error(w, err.Error(), http.StatusServiceUnavailable)
				return
			}
			defer m.bodies.Release(size)
			out.SetReadDeadline(time.Now().Add(transfer))
		}
		// Several calls in one message are from a version of the protocol that isn't
		// supported here, but the library takes them when no version is given. All their
		// answers would be in memory together.
		body := bufio.NewReader(r.Body)
		if several(body) {
			http.Error(w, "Send one call at a time.", http.StatusBadRequest)
			return
		}
		r.Body = struct {
			io.Reader
			io.Closer
		}{body, r.Body}
		s := &share{room: m, out: out}
		defer s.end()
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), shareKey{}, s)))
	})
}

// several tells whether the message is a list. An error comes again when it is read.
func several(body *bufio.Reader) bool {
	for {
		b, err := body.ReadByte()
		if err != nil {
			return false
		}
		if !bytes.ContainsRune([]byte(" \t\r\n"), rune(b)) {
			body.UnreadByte()
			return b == '['
		}
	}
}

var tooMuch = fmt.Sprintf("A file can be %d MB at most over MCP. Attach a larger one with the command line: boardie file add <card> <path>. Or ask the person to attach it.", mostMB)
