package oauth

import (
	"context"
	"net/http"

	"authelia.com/provider/oauth2"
)

// lookup gets the description of a program that is known by a web address.
// That may take as long as somebody else's server likes, and changes wait for
// each other, so it never happens inside a transaction.
type lookup struct {
	oauth2.ClientIDMetadataDocumentResolver
}

type foundKey struct{}

type foundClient struct {
	id     string
	client oauth2.Client
	err    error
}

// lookedUp finds the program that sent a request, and returns a context in
// which no other is looked up.
func (s *Service) lookedUp(r *http.Request) context.Context {
	ctx := r.Context()
	f := foundClient{err: oauth2.ErrInvalidClient}
	// The library reads the form again, and answers when there is something wrong with it.
	if r.ParseForm() == nil {
		f.id = r.PostForm.Get("client_id")
	}
	if oauth2.IsClientIdentifierURL(f.id) {
		f.client, f.err = oauth2.GetClient(ctx, s.config, s.store, f.id)
	}
	return context.WithValue(ctx, foundKey{}, f)
}

func (l lookup) ResolveClientIDMetadataDocumentClient(ctx context.Context, id string) (oauth2.Client, error) {
	f, ok := ctx.Value(foundKey{}).(foundClient)
	if !ok {
		return l.ClientIDMetadataDocumentResolver.ResolveClientIDMetadataDocumentClient(ctx, id)
	}
	if f.id != id {
		return nil, oauth2.ErrInvalidClient
	}
	return f.client, f.err
}
