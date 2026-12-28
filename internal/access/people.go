package access

import (
	"context"
	"crypto/rand"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
)

const (
	// InviteTime is how long the link of an invite works.
	InviteTime = 7 * 24 * time.Hour
	maxPerson  = 40
)

// People are all who use the install, or are in one team, the owner first, with those who
// were invited.
func (s *Service) People(ctx context.Context, owner core.ID) ([]Person, error) {
	return s.store.People(ctx, owner)
}

// Person returns a core not-found error for somebody who was removed. It finds people in
// every team, so the ID has to come from a session or an actor, not from a request.
func (s *Service) Person(ctx context.Context, id core.ID) (Person, error) {
	return s.store.Person(ctx, id)
}

// Active notes that a person is here now.
func (s *Service) Active(ctx context.Context, p Person) error {
	now := core.Now()
	if p.LastActiveAt != nil && now.Sub(*p.LastActiveAt) <= time.Minute {
		return nil
	}
	return s.store.TouchPerson(ctx, p.ID, now)
}

// Pick returns the person that somebody on the local network says they are. Whoever can sign
// in has to enter their password. The caller makes sure that people can pick from there.
func (s *Service) Pick(ctx context.Context, id core.ID, password string) (Person, error) {
	p, err := s.store.Person(ctx, id)
	if err != nil {
		return Person{}, err
	}
	switch {
	case p.Invited():
		return Person{}, core.NotFound("That person doesn’t exist.")
	case !p.CanSignIn():
		return p, nil
	case p.PasswordHash == "":
		return Person{}, core.Unauthorized("%s has no password here. Sign in the other way.", p.Name)
	}
	return s.checkPassword(ctx, p, password, "That password isn’t right.")
}

// Face is what people see of a person.
type Face struct {
	Name  string `json:"name" maxLength:"200"`
	Color string `json:"color,omitempty" enum:"blue,rose,green,violet,teal,orange,amber,lime" doc:"Without one, they get one that few others have"`
}

func (f Face) clean(ctx context.Context, s *Service, owner, self core.ID) (core.PersonRef, error) {
	r := core.PersonRef{ID: self, Name: strings.Join(strings.Fields(f.Name), " "), Color: f.Color}
	if r.Name == "" {
		return r, core.Invalid("Enter a name.")
	}
	if len([]rune(r.Name)) > maxPerson {
		return r, core.Invalid("The name can’t be longer than %d characters.", maxPerson)
	}
	if err := savable(r.Name); err != nil {
		return r, err
	}
	all, err := s.store.People(ctx, owner)
	if err != nil {
		return r, err
	}
	used := map[string]int{}
	for _, p := range all {
		if p.ID == self {
			continue
		}
		used[p.Color]++
		if strings.EqualFold(p.Name, r.Name) {
			return r, core.Conflict("There is already somebody called %s here. Choose another name.", p.Name)
		}
	}
	if r.Color == "" {
		r.Color = slices.MinFunc(PersonColors, func(a, b string) int { return used[a] - used[b] })
	}
	if !slices.Contains(PersonColors, r.Color) {
		return r, core.Invalid("There is no such color.")
	}
	return r, nil
}

// add saves a new person of an owner. An invited one can't get in yet.
func (s *Service) add(ctx context.Context, owner core.ID, f Face, invite []byte, until *time.Time, email string, by *core.Actor) (p Person, err error) {
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, owner); err != nil {
			return err
		}
		r, err := f.clean(ctx, s, owner, core.NewID())
		if err != nil {
			return err
		}
		var invitedBy *core.ID
		if by != nil {
			// They may have left while this waited.
			if _, err := s.store.PersonOf(ctx, owner, by.PersonID); core.KindOf(err) == core.KindNotFound {
				return core.Unauthorized("Sign in first.")
			} else if err != nil {
				return err
			}
			if err := s.inviteLeft(ctx, *by); err != nil {
				return err
			}
			if err := s.Door.Take(ctx); err != nil {
				return err
			}
			invitedBy = &by.PersonID
		}
		p = Person{PersonRef: r, OwnerID: owner, Named: true, InviteUntil: until, InviteEmail: email, InvitedBy: invitedBy, CreatedAt: core.Now()}
		if err := s.store.InsertPerson(ctx, p, invite); err != nil {
			return err
		}
		if by == nil {
			me := p.Actor()
			by = &me
		}
		c := core.Set("person", p.ID, p.PersonRef)
		if err := s.Text.Add(ctx, owner, limits.Size(core.Event{Changes: []core.Change{c}})); err != nil {
			return err
		}
		return s.tell(ctx, *by, "person.added", c)
	})
	return p, err
}

func (s *Service) tell(ctx context.Context, by core.Actor, event string, c core.Change) error {
	return core.Publish(ctx, s.journal, by, core.Event{Type: event, Changes: []core.Change{c}})
}

// AddMyself is for somebody new on the local network. The caller makes sure that people can
// come in from there without signing in.
func (s *Service) AddMyself(ctx context.Context, f Face) (Person, error) {
	if s.Teams {
		return Person{}, core.Forbidden("Only somebody with an invite can come in here.")
	}
	a, err := s.store.Account(ctx)
	if err != nil {
		return Person{}, err
	}
	return s.add(ctx, a.OwnerID, f, nil, nil, "", nil)
}

// ChangeMe changes how others see the actor.
func (s *Service) ChangeMe(ctx context.Context, name, color *string, recap *bool) (Person, error) {
	return s.changeFace(ctx, func(ctx context.Context, p *Person) error {
		f := Face{Name: p.Name, Color: p.Color}
		if name != nil {
			f.Name = *name
		}
		if color != nil {
			f.Color = *color
		}
		r, err := f.clean(ctx, s, p.OwnerID, p.ID)
		if err != nil {
			return err
		}
		p.Name, p.Color = r.Name, r.Color
		if name != nil && !p.Named {
			p.Named = true
			// The first to say it is the owner, as during setup, unless somebody already was.
			// After an update from a version without people, there is no other way to tell.
			if err := s.claim(ctx, *p); err != nil {
				return err
			}
		}
		if recap != nil {
			p.Quiet = !*recap
		}
		return nil
	})
}

// SetPicture gives the actor a picture, or none. The caller makes it small.
func (s *Service) SetPicture(ctx context.Context, data []byte) (Person, error) {
	return s.changeFace(ctx, func(ctx context.Context, p *Person) error {
		p.Picture = ""
		if data != nil {
			p.Picture = strings.ToLower(rand.Text()[:12])
		}
		return s.store.SetPicture(ctx, p.ID, data)
	})
}

// Picture returns what one of an owner's people looks like.
func (s *Service) Picture(ctx context.Context, owner, person core.ID) ([]byte, error) {
	return s.store.Picture(ctx, owner, person)
}

func (s *Service) changeFace(ctx context.Context, fn func(ctx context.Context, p *Person) error) (Person, error) {
	return s.updateMe(ctx, func(ctx context.Context, p *Person) error {
		was := p.PersonRef
		if err := fn(ctx, p); err != nil || p.PersonRef == was {
			return err
		}
		return s.tell(ctx, p.Actor(), "person.changed", core.Set("person", p.ID, p.PersonRef))
	})
}

// asOwner returns the actor, when the install or the team is theirs.
func (s *Service) asOwner(ctx context.Context) (core.Actor, error) {
	a, err := core.ActorFrom(ctx)
	if err == nil && (a.Automated() || a.PersonID != a.OwnerID) {
		err = s.notOwner()
	}
	return a, err
}

func (s *Service) notOwner() error {
	if s.Teams {
		return core.Forbidden("Only the owner of your team can do that.")
	}
	return core.Forbidden("Only the owner of this Boardie can do that.")
}

// Invites

// The letters and digits that are hard to mix up.
const inviteLetters = "23456789abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ"

// newInvite makes a code such as h7Qw-2mXv-9Rk4-tB81.
func newInvite() string {
	var b strings.Builder
	raw := make([]byte, 1)
	for n := 0; n < 16; {
		rand.Read(raw)
		i := int(raw[0])
		if i >= 256/len(inviteLetters)*len(inviteLetters) {
			continue // so that each one is as likely
		}
		if n > 0 && n%4 == 0 {
			b.WriteByte('-')
		}
		b.WriteByte(inviteLetters[i%len(inviteLetters)])
		n++
	}
	return b.String()
}

func (s *Service) inviteLink(code string) string { return s.baseURL + "/join/" + code }

// Invite adds somebody who can come in with the link, once, for a week. Boards can be shared
// with them before that. With an email address, Boardie sends the link there, and only returns it
// when that didn't work.
func (s *Service) Invite(ctx context.Context, name, email string) (p Person, link string, err error) {
	a, err := s.asInviter(ctx, s.asOwner)
	if err != nil {
		return p, "", err
	}
	if email, err = s.inviteAddress(email); err != nil {
		return p, "", err
	}
	code, until := newInvite(), core.Now().Add(InviteTime)
	p, err = s.add(ctx, a.OwnerID, Face{Name: name}, hash(code), &until, email, &a)
	if err != nil || email == "" {
		return p, s.inviteLink(code), err
	}
	return s.email(ctx, a, p, code)
}

// AddTeam makes a new team, whose owner can come in with the link, once, for a week. It is for
// whoever runs an install with several teams.
func (s *Service) AddTeam(ctx context.Context, name string) (p Person, link string, err error) {
	p, code, err := s.addTeam(ctx, name, "")
	return p, s.inviteLink(code), err
}

// addTeam needs a name or an email address. Without a name, the owner says it when they come in.
func (s *Service) addTeam(ctx context.Context, name, email string) (p Person, code string, err error) {
	if !s.Teams {
		return p, "", core.Invalid("This Boardie is for one team. BOARDIE_TEAMS=true is for several.")
	}
	id, until := core.NewID(), core.Now().Add(InviteTime)
	r := core.PersonRef{ID: id, Color: PersonColors[0]}
	if email == "" {
		if r, err = (Face{Name: name}).clean(ctx, s, id, id); err != nil {
			return p, "", err
		}
	}
	code = newInvite()
	p = Person{PersonRef: r, OwnerID: id, Named: r.Name != "", InviteUntil: &until, InviteEmail: email, CreatedAt: core.Now()}
	return p, code, s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.Door.Take(ctx); err != nil {
			return err
		}
		return s.store.InsertPerson(ctx, p, hash(code))
	})
}

// LockedOut says whether somebody could sign in once, but only with an OpenID Connect
// provider that isn't set up any more. Nobody else can pick them.
func (s *Service) LockedOut(p Person) bool {
	return p.CanSignIn() && p.PasswordHash == "" && p.OIDCIssuer != s.Issuer
}

// InviteAgain makes a new link for somebody who can't sign in: they haven't come in yet, or
// only on the local network, or are locked out. The one before stops working. Whoever invited
// them can do it until they come in, and the owner always. The email address is as in Invite.
func (s *Service) InviteAgain(ctx context.Context, id core.ID, email string) (p Person, link string, err error) {
	a, err := s.asInviter(ctx, s.asKnownOwner)
	if err != nil {
		return p, "", err
	}
	if email, err = s.inviteAddress(email); err != nil {
		return p, "", err
	}
	code, until := newInvite(), core.Now().Add(InviteTime)
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, a.OwnerID); err != nil {
			return err
		}
		if p, err = s.store.PersonOf(ctx, a.OwnerID, id); err != nil {
			return err
		}
		if err := s.mayManage(a, p); err != nil {
			return err
		}
		if p.Owner() || p.CanSignIn() && !s.LockedOut(p) {
			return core.Conflict("%s can already sign in.", p.Name)
		}
		if !p.CanSignIn() && (p.InviteUntil == nil || p.InviteUntil.Before(core.Now())) {
			if err := s.Door.Take(ctx); err != nil {
				return err
			}
		}
		p.InviteUntil, p.InviteEmail = &until, email
		return s.store.SetInvite(ctx, id, hash(code), &until, email)
	})
	if err != nil || email == "" {
		return p, s.inviteLink(code), err
	}
	return s.email(ctx, a, p, code)
}

// Invited returns who a link is for, and who sent it.
func (s *Service) Invited(ctx context.Context, code string) (p, by Person, err error) {
	p, err = s.store.PersonByInvite(ctx, hash(code))
	if core.KindOf(err) == core.KindNotFound || err == nil && (p.InviteUntil.Before(core.Now()) || p.CanSignIn() && !s.LockedOut(p)) {
		return p, by, core.NotFound("This link has expired or was already used. Ask for a new one.")
	}
	if err != nil {
		return p, by, err
	}
	by, err = s.store.Person(ctx, p.OwnerID)
	if core.KindOf(err) == core.KindNotFound && p.InvitedBy != nil {
		// The owner deleted their account, and the team went on.
		by, err = s.store.Person(ctx, *p.InvitedBy)
	}
	return p, by, err
}

// Joining is what somebody who was invited fills in: an email and password, or the sign-in
// they just used. EmailCode is what was sent to the address, when that is
// needed. Terms is the version of the terms they agree to, on a server that has some. Trusted is for a visit from where people pick who they are, which needs neither.
type Joining struct {
	Face
	Email, Password     string
	EmailCode           string
	Terms               string
	OIDCIssuer, Subject string
	Trusted             bool
}

// NeedsPassword says whether somebody has to choose one to come in with their invite. Whoever
// was here before only gets a link to be able to sign in, so they always do.
func NeedsPassword(p Person, trusted bool) bool { return !trusted || !p.Invited() }

// Join lets somebody in with an invite, which then stops working. It returns ErrEmailed when the
// address has to be confirmed first.
func (s *Service) Join(ctx context.Context, code string, j Joining) (Person, error) {
	who, _, err := s.Invited(ctx, code)
	if err != nil {
		return Person{}, err
	}
	var email, secret string
	if j.Subject == "" && (j.Email != "" || j.Password != "" || NeedsPassword(who, j.Trusted)) {
		if email, err = CleanEmail(j.Email); err != nil {
			return Person{}, err
		}
		if secret, err = hashPassword(ctx, j.Password); err != nil {
			return Person{}, err
		}
	}
	p, err := s.update(ctx, who.ID, func(ctx context.Context, p *Person) error {
		// Again, now that nobody else can use it.
		if _, _, err := s.Invited(ctx, code); err != nil {
			return err
		}
		if j.Name == "" {
			j.Name = p.Name
		}
		if j.Color == "" {
			j.Color = p.Color
		}
		r, err := j.clean(ctx, s, p.OwnerID, p.ID)
		if err != nil {
			return err
		}
		if err := s.agree(ctx, p.ID, j.Terms); err != nil {
			return err
		}
		if email != "" && !p.proven(email) {
			if err := s.confirmed(ctx, *p, email, j.EmailCode); err != nil {
				return err
			}
		}
		p.PersonRef, p.Named = r, true
		p.Email, p.PasswordHash, p.OIDCIssuer, p.OIDCSubject = email, secret, j.OIDCIssuer, j.Subject
		if err := s.store.SetInvite(ctx, p.ID, nil, nil, ""); err != nil {
			return err
		}
		if email != "" {
			if err := s.Door.Came(ctx, email); err != nil {
				return err
			}
		}
		// Elsewhere it may be somebody who only picked this name.
		if err := s.store.EndSessions(ctx, p.ID); err != nil {
			return err
		}
		return s.tell(ctx, p.Actor(), "person.changed", core.Set("person", p.ID, p.PersonRef))
	})
	if errors.Is(err, errNoCode) {
		err = s.sendCode(ctx, who, email, "/join/"+code)
	}
	return p, err
}

// Remove ends somebody's access at once, and that of their agents. What they wrote stays, and
// the boards that only they managed go to the owner. Whoever invited them can take that back
// until they come in.
func (s *Service) Remove(ctx context.Context, id core.ID) error {
	a, err := s.asInviter(ctx, s.asOwner)
	if err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, a.OwnerID); err != nil {
			return err
		}
		p, err := s.store.PersonOf(ctx, a.OwnerID, id)
		if err != nil {
			return err
		}
		if err := s.mayManage(a, p); err != nil {
			return err
		}
		if p.Owner() {
			if s.Teams {
				return core.Conflict("This team is yours, so you can’t be removed.")
			}
			return core.Conflict("This Boardie is yours, so you can’t be removed.")
		}
		return s.remove(ctx, a, p)
	})
}

// remove is every way that somebody goes, also when only their invite does. The caller checks
// that it is allowed, and has locked the team.
func (s *Service) remove(ctx context.Context, by core.Actor, p Person) error {
	if err := s.boards.Leave(ctx, p.ID); err != nil {
		return err
	}
	if err := s.store.RemovePerson(ctx, p.ID, core.Now()); err != nil {
		return err
	}
	return s.tell(ctx, by, "person.removed", core.Gone("person", p.ID))
}
