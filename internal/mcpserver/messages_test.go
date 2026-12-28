package mcpserver

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

func TestRoomForMessages(t *testing.T) {
	before := patience
	patience = 50 * time.Millisecond
	t.Cleanup(func() { patience = before })
	inside, leave := make(chan bool), make(chan bool)
	h := limit(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { inside <- true; <-leave }))
	person := core.ID("sam")
	send := func(size int64) *httptest.ResponseRecorder {
		w, r := httptest.NewRecorder(), httptest.NewRequest("POST", "/mcp", strings.NewReader("{}"))
		r.ContentLength = size
		h.ServeHTTP(w, r.WithContext(core.WithActor(r.Context(), core.Actor{OwnerID: person, PersonID: person, AgentID: "bot"})))
		return w
	}
	if w := send(mostBody + 1); w.Code != http.StatusRequestEntityTooLarge || !strings.Contains(w.Body.String(), "boardie file add") {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	// One that doesn't say how large it is counts as the largest.
	for range allBodies / mostBody {
		go send(-1)
		<-inside
	}
	if w := send(mostBody); w.Code != http.StatusServiceUnavailable || w.Header().Get("Retry-After") == "" {
		t.Fatalf("one too many got %d", w.Code)
	}
	go send(100) // small ones never wait
	<-inside
	person = "linda" // and neither do the agents of others
	go send(mostBody)
	<-inside
	for range allBodies/mostBody + 2 {
		leave <- true
	}
}
