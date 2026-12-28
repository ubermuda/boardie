package access

import (
	"context"
	"slices"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Where nobody signs in, anyone can pick a name from the list. So it matters how a browser
// became somebody: one that added them, came in with their invite, or signed in is trusted,
// and may add their first password. Any other has to ask the owner.

// BrowserTime is how long a browser stays somebody without another visit to pick who it is.
const BrowserTime = 180 * 24 * time.Hour

const askTime = 7 * 24 * time.Hour

type BrowserState string

const (
	Trusted BrowserState = "trusted"
	Asking  BrowserState = "asking"
	Refused BrowserState = "refused"
)

// Browser is what one browser is to one person who can't sign in.
type Browser struct {
	ID     core.ID // for the owner, who answers what it asks
	Key    string  // what its session goes by, which nobody else gets to see
	Name   string  // such as Firefox on Windows
	Person core.ID
	State  BrowserState
	At     time.Time
}

type browserKey struct{}

// WithBrowser says which browser a visit comes from. Only its key and name count.
func WithBrowser(ctx context.Context, b Browser) context.Context {
	return context.WithValue(ctx, browserKey{}, b)
}

func thisBrowser(ctx context.Context) Browser {
	b, _ := ctx.Value(browserKey{}).(Browser)
	return b
}

type roundKey struct{}

// WithRound says which round the browser's session was in when its request came in. A person
// can get a way to sign in while the request is under way, which ends that round.
func WithRound(ctx context.Context, p Person) context.Context {
	return context.WithValue(ctx, roundKey{}, Person{PersonRef: core.PersonRef{ID: p.ID}, Round: p.Round})
}

// ended says whether the session of this request, as this person, has ended since it came in.
func ended(ctx context.Context, p Person) bool {
	was, _ := ctx.Value(roundKey{}).(Person)
	return was.ID == p.ID && was.Round != p.Round
}

func (s *Service) browsers(ctx context.Context, fits func(Browser) bool) ([]Browser, error) {
	all, err := s.store.Browsers(ctx, core.Now().Add(-BrowserTime))
	return slices.DeleteFunc(all, func(b Browser) bool { return !fits(b) }), err
}

// Standing is what this browser is to a person, or empty when it only picked them. Whoever
// can sign in had to, so there it is always trusted.
func (s *Service) Standing(ctx context.Context, p Person) (BrowserState, error) {
	if ended(ctx, p) {
		return "", nil
	}
	if p.CanSignIn() {
		return Trusted, nil
	}
	me := thisBrowser(ctx).Key
	found, err := s.browsers(ctx, func(b Browser) bool { return me != "" && b.Key == me && b.Person == p.ID })
	if err != nil || len(found) == 0 {
		return "", err
	}
	return found[0].State, nil
}

// onlyPicked says whether the actor is in a browser that only picked them.
func (s *Service) onlyPicked(ctx context.Context, a core.Actor) (bool, error) {
	p, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return false, err
	}
	is, err := s.Standing(ctx, p)
	return is != Trusted, err
}

// mustKnow refuses a browser that only picked the person.
func (s *Service) mustKnow(ctx context.Context, p Person) error {
	is, err := s.Standing(ctx, p)
	if err == nil && is != Trusted {
		return core.Forbidden("This browser only picked the name %s, so the owner has to allow this first.", p.Name)
	}
	return err
}

// MayLink says whether the actor can connect another way to sign in from this browser, so
// that they hear it before they go there.
func (s *Service) MayLink(ctx context.Context) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	p, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return err
	}
	return s.mustKnow(ctx, p)
}

// asKnownOwner is for what lets somebody in as another person. Somebody who only picked the
// owner's name can't do it.
func (s *Service) asKnownOwner(ctx context.Context) (core.Actor, error) {
	a, err := s.asOwner(ctx)
	if err != nil {
		return a, err
	}
	p, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return a, err
	}
	is, err := s.Standing(ctx, p)
	if err == nil && is != Trusted {
		return a, core.Forbidden("This browser only picked your name. Do this in the one where you set up Boardie.")
	}
	return a, err
}

func (s *Service) save(ctx context.Context, p core.ID, state BrowserState) error {
	b := thisBrowser(ctx)
	if b.Key == "" {
		return nil
	}
	b.ID, b.Person, b.State, b.At = core.NewID(), p, state, core.Now()
	return s.store.SaveBrowser(ctx, b, b.At.Add(-BrowserTime))
}

// Trust remembers that this browser is really the person's. The caller has just seen why.
func (s *Service) Trust(ctx context.Context, p Person) error {
	if p.CanSignIn() {
		return nil
	}
	return s.save(ctx, p.ID, Trusted)
}

// Picked is a visit by a browser that says who it is. A trusted one stays so for longer.
func (s *Service) Picked(ctx context.Context, p Person) error {
	is, err := s.Standing(ctx, p)
	if err != nil || is != Trusted {
		return err
	}
	return s.Trust(ctx, p)
}

// claim trusts this browser when no other is trusted yet.
func (s *Service) claim(ctx context.Context, p Person) error {
	others, err := s.browsers(ctx, func(b Browser) bool { return b.Person == p.ID && b.State == Trusted })
	if err != nil || len(others) > 0 {
		return err
	}
	return s.Trust(ctx, p)
}

// Remembered returns the person whose trusted browser this is, when they can't sign in yet.
// With several, it is the one who was here last.
func (s *Service) Remembered(ctx context.Context) (p Person, ok bool, err error) {
	me := thisBrowser(ctx).Key
	if me == "" {
		return p, false, nil
	}
	all, err := s.browsers(ctx, func(b Browser) bool { return b.Key == me && b.State == Trusted })
	if err != nil || len(all) == 0 {
		return p, false, err
	}
	p, err = s.store.Person(ctx, all[len(all)-1].Person)
	return p, err == nil && !p.CanSignIn(), err
}

// AskOwner asks to trust this browser as the actor.
func (s *Service) AskOwner(ctx context.Context) error {
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		me, err := core.ActorFrom(ctx)
		if err != nil {
			return err
		}
		if me.Automated() {
			return core.Forbidden("Only a person can do this.")
		}
		if _, err := s.lock(ctx, me.OwnerID); err != nil {
			return err
		}
		p, err := s.store.Person(ctx, me.PersonID)
		if err != nil {
			return err
		}
		if is, err := s.Standing(ctx, p); err != nil || is == Trusted || is == Asking {
			return err
		}
		if err := s.save(ctx, p.ID, Asking); err != nil {
			return err
		}
		return s.tellOwner(ctx, me, "person.asked", p.ID)
	})
}

// tellOwner makes the owner's open pages look again at who asks.
func (s *Service) tellOwner(ctx context.Context, by core.Actor, event string, person core.ID) error {
	return core.Publish(ctx, s.journal, by, core.Event{Type: event, To: []core.ID{by.OwnerID}, Changes: []core.Change{core.Gone("asking", person)}})
}

// Asks are the browsers that wait for an answer. Only a trusted browser of the owner gets them.
func (s *Service) Asks(ctx context.Context) ([]Browser, error) {
	a, err := s.asKnownOwner(ctx)
	if err != nil {
		return nil, err
	}
	since := core.Now().Add(-askTime)
	all, err := s.browsers(ctx, func(b Browser) bool { return b.State == Asking && b.At.After(since) })
	if err != nil || len(all) == 0 {
		return nil, err
	}
	people, err := s.store.People(ctx, a.OwnerID)
	return slices.DeleteFunc(all, func(b Browser) bool {
		return !slices.ContainsFunc(people, func(p Person) bool { return p.ID == b.Person })
	}), err
}

// Answer lets a browser add the first password of the person it picked, or not.
func (s *Service) Answer(ctx context.Context, id core.ID, allow bool) error {
	me, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, me.OwnerID); err != nil {
			return err
		}
		asks, err := s.Asks(ctx)
		if err != nil {
			return err
		}
		i := slices.IndexFunc(asks, func(b Browser) bool { return b.ID == id.Clean() })
		if i < 0 {
			return core.NotFound("Nobody is waiting for this answer any more.")
		}
		b := asks[i]
		b.State, b.At = Refused, core.Now()
		if allow {
			b.State = Trusted
		}
		if err := s.store.SaveBrowser(ctx, b, b.At.Add(-BrowserTime)); err != nil {
			return err
		}
		return s.tellOwner(ctx, me, "person.answered", b.Person)
	})
}

// TrustedPeople says who has a browser that can add their first password.
func (s *Service) TrustedPeople(ctx context.Context) (map[core.ID]bool, error) {
	all, err := s.browsers(ctx, func(b Browser) bool { return b.State == Trusted })
	out := map[core.ID]bool{}
	for _, b := range all {
		out[b.Person] = true
	}
	return out, err
}
