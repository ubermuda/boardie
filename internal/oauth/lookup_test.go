package oauth

import (
	"context"
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"authelia.com/provider/oauth2"

	"github.com/ubermuda/boardie/internal/core"
)

type counting struct{ n int }

func (c *counting) ResolveClientIDMetadataDocumentClient(context.Context, string) (oauth2.Client, error) {
	c.n++
	return nil, errors.New("their server is down")
}

type empty struct{ Store }

func (empty) Client(context.Context, string) ([]byte, time.Time, error) {
	return nil, time.Time{}, core.NotFound("no")
}

// A program's own server is never asked while a transaction is open.
func TestLookupOutsideTransactions(t *testing.T) {
	const id = "https://agent.example/client.json"
	asked := &counting{}
	l := lookup{asked}
	s := &Service{store: &storage{Store: empty{}}, config: &oauth2.Config{Issuer: "https://boardie.example", ClientIDMetadataDocumentResolver: l}}
	r := httptest.NewRequest("POST", "/oauth/token", strings.NewReader("client_id="+id))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	ctx := s.lookedUp(r)
	if asked.n != 1 {
		t.Fatalf("asked %d times before the transaction", asked.n)
	}
	for _, x := range []string{id, "https://other.example/client.json"} {
		if _, err := oauth2.GetClient(ctx, s.config, s.store, x); err == nil {
			t.Errorf("%s was found", x)
		}
	}
	if asked.n != 1 {
		t.Errorf("asked again inside the transaction")
	}
}
