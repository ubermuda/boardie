package access

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Terms are what people agree to before they come in, on a server for several teams that has
// some. Without a version nobody is asked. See ADR-025.
type Terms struct{ Version, URL, Privacy string }

// Accepted is who agreed to which version, and when.
type Accepted struct {
	Person  core.ID
	Version string
	At      time.Time
}

// agree saves that somebody agreed. version is what they saw, which has to be the one of now.
func (s *Service) agree(ctx context.Context, person core.ID, version string) error {
	switch {
	case s.Terms.Version == "":
		return nil
	case version == "":
		return core.Invalid("Agree to the terms of use to go on.")
	case version != s.Terms.Version:
		return core.Invalid("The terms of use have changed. Reload this page to see the new ones.")
	}
	return s.store.AcceptTerms(ctx, Accepted{Person: person, Version: version, At: core.Now()})
}

// AcceptTerms is for the actor, when the terms changed after they came in.
func (s *Service) AcceptTerms(ctx context.Context, version string) error {
	_, err := s.updateMe(ctx, func(ctx context.Context, p *Person) error { return s.agree(ctx, p.ID, version) })
	return err
}

// MustAgree says whether somebody hasn't agreed to the terms of now yet.
func (s *Service) MustAgree(ctx context.Context, person core.ID) (bool, error) {
	if s.Terms.Version == "" {
		return false, nil
	}
	ok, err := s.store.HasAccepted(ctx, person, s.Terms.Version)
	return !ok, err
}

// AcceptedTerms is about everybody, the oldest first. It is only for whoever runs the server.
func (s *Service) AcceptedTerms(ctx context.Context) ([]Accepted, error) {
	return s.store.AcceptedTerms(ctx)
}

// TermsOf returns what one person agreed to, the oldest first.
func (s *Service) TermsOf(ctx context.Context, person core.ID) ([]Accepted, error) {
	return s.store.TermsOf(ctx, person)
}
