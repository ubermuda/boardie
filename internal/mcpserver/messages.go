package mcpserver

import (
	"bufio"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

// MCP has no way to send a file in pieces: it is in memory as a whole, a few times over
// while it is made into text and JSON. See ADR-016.
const (
	mostMB   = 3 // of one file, in either direction
	mostFile = mostMB << 20
	mostBody = mostFile*4/3 + 256<<10 // the same file as base64, and what is around it
	least    = 64 << 10               // a message this small never waits

	// What the agents of one person can send at once.
	allBodies = 4 * mostBody
)

// These are variables for tests, which can't wait that long.
var (
	patience = 15 * time.Second // for others to be done
	transfer = 2 * time.Minute  // for one large message to arrive
)

var errBusy = core.Busy("Other large messages are being sent right now. Wait a moment and try again.")

// limit keeps large messages from agents from using up the memory. What they get back
// is counted in the room package.
func limit(next http.Handler) http.Handler {
	bodies := &room.Lanes{Most: allBodies, Wait: patience, Full: errBusy}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		size := r.ContentLength
		if size > mostBody {
			w.Header().Set("Connection", "close")
			http.Error(w, "This message is too large. "+tooMuch, http.StatusRequestEntityTooLarge)
			return
		}
		if size < 0 { // it doesn't say
			size = mostBody
		}
		if size > least {
			a, _ := core.ActorFrom(r.Context())
			leave, err := bodies.Enter(r.Context(), room.Whose(a), size)
			if err != nil {
				w.Header().Set("Retry-After", "5")
				http.Error(w, errBusy.Error(), http.StatusServiceUnavailable)
				return
			}
			defer leave()
			http.NewResponseController(w).SetReadDeadline(time.Now().Add(transfer))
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
		next.ServeHTTP(w, r)
	})
}

// several tells whether the message is a list. An error comes again when it is read.
func several(body *bufio.Reader) bool {
	for {
		b, err := body.ReadByte()
		if err != nil {
			return false
		}
		if !strings.ContainsRune(" \t\r\n", rune(b)) {
			body.UnreadByte()
			return b == '['
		}
	}
}

var tooMuch = fmt.Sprintf("A file can be %d MB at most over MCP. Attach a larger one with the command line: boardie file add <card> <path>. Or ask the person to attach it.", mostMB)
