package access

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"log/slog"
	"net/mail"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
)

// OwnerName is how the owner appears until they have said what their name is.
const OwnerName = "Owner"

const (
	resetTime  = time.Hour
	resetPause = 5 * time.Minute // between two emails
)

type Service struct {
	store   Store
	tx      core.Transactor
	journal core.Journal
	boards  Boards
	mailer  Mailer
	baseURL string
	// Issuer is the OpenID Connect provider that is set up, if any.
	Issuer string
	// Teams is for an install that several teams share, each with its own owner. See ADR-019.
	Teams bool
	Door  Door
	// Terms are what people agree to when they come in, if there are any.
	Terms Terms
	// Text is for everything that a team writes. nil is no limit.
	Text *limits.Limit
	// Files are what a team has besides the database.
	Files Files

	guesses, wrongCodes, mails tally

	mu       sync.Mutex
	mailedAt map[core.ID]time.Time // the last reset link of each person
}

// Boards is what this module needs from the boards.
type Boards interface {
	// Leave takes a person off all boards. The ones that nobody else manages go to the owner.
	Leave(ctx context.Context, person core.ID) error
	// TakeBack leaves the cards that an agent or script has with nobody.
	TakeBack(ctx context.Context, agent core.ID) error
	// Fates says what Depart does to each board of a person. Depart is for the actor.
	Fates(ctx context.Context, person core.ID) ([]boards.Fate, error)
	Depart(ctx context.Context, admins map[core.ID]core.ID) error
	// Rename replaces the actor's name where they did something, or are named.
	Rename(ctx context.Context, name string) error
}

// Files is what this module needs from the attachments.
type Files interface {
	DeleteTeam(ctx context.Context, owner core.ID) error
}

func NewService(store Store, tx core.Transactor, journal core.Journal, boards Boards, mailer Mailer, baseURL string) *Service {
	return &Service{Door: open{}, store: store, tx: tx, journal: journal, boards: boards, mailer: mailer, baseURL: baseURL, mailedAt: map[core.ID]time.Time{},
		guesses: tally{every: guessTime}, wrongCodes: tally{every: perDay}, mails: tally{every: perDay}}
}

// CanEmail says whether password resets can be sent by email.
func (s *Service) CanEmail() bool { return s.mailer != nil }

// Account returns a core not-found error until the install is set up. With several teams,
// it is the same for all of them: nobody owns the install, and everybody signs in.
func (s *Service) Account(ctx context.Context) (Account, error) {
	if s.Teams {
		return Account{LocalSignIn: Ask}, nil
	}
	return s.store.Account(ctx)
}

// Fits returns an error when the database was filled with the other choice for Teams. People
// would be mixed up otherwise, or nobody could get in.
func (s *Service) Fits(ctx context.Context) error {
	if !s.Teams {
		has, err := s.store.HasTeams(ctx)
		if err == nil && has {
			err = errors.New("this database is for several teams, so BOARDIE_TEAMS has to be true")
		}
		return err
	}
	_, err := s.store.Account(ctx)
	if err == nil {
		return errors.New("this database already belongs to one owner, so BOARDIE_TEAMS can't be used with it: start with an empty one")
	}
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	return err
}

// CleanEmail returns an address without the spaces around it, or an error when it isn’t one.
func CleanEmail(e string) (string, error) {
	e = strings.TrimSpace(e)
	a, err := mail.ParseAddress(e)
	if err != nil || a.Address != e || len(e) > 254 {
		return "", core.Invalid("Enter a valid email address.")
	}
	return e, nil
}

// CreateAccount sets up an install where everyone signs in. After that, sign-up is closed.
func (s *Service) CreateAccount(ctx context.Context, email, password string) (Person, error) {
	if err := s.isNew(ctx); err != nil {
		return Person{}, err
	}
	email, err := CleanEmail(email)
	if err != nil {
		return Person{}, err
	}
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return Person{}, err
	}
	return s.setUp(ctx, Account{LocalSignIn: NotChosen}, Person{Email: email, PasswordHash: hash})
}

// SkipAccount turns sign-in off on the local network, without a way to sign
// in from a public one. The caller makes sure that this comes from the local network.
func (s *Service) SkipAccount(ctx context.Context, hiddenIsLocal bool) (Person, error) {
	if err := s.isNew(ctx); err != nil {
		return Person{}, err
	}
	return s.setUp(ctx, Account{LocalSignIn: Skip, HiddenIsLocal: hiddenIsLocal}, Person{})
}

var errSetUp = core.Conflict("This install is already set up. Open it again.")

func (s *Service) isNew(ctx context.Context) error {
	_, err := s.Account(ctx)
	if err == nil {
		return errSetUp
	}
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	return err
}

func (s *Service) setUp(ctx context.Context, a Account, p Person) (Person, error) {
	a.OwnerID, a.CreatedAt = core.NewID(), core.Now()
	p.PersonRef, p.OwnerID, p.CreatedAt = core.PersonRef{ID: a.OwnerID, Name: OwnerName, Color: PersonColors[0]}, a.OwnerID, a.CreatedAt
	err := s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.store.InsertAccount(ctx, a); err != nil {
			return err
		}
		return s.store.InsertPerson(ctx, p, nil)
	})
	if core.KindOf(err) == core.KindConflict {
		return p, errSetUp
	}
	return p, err
}

// AddPassword gives the actor an email and password. The caller signs their browser back in.
// The owner can change the sign-in settings with it, as in SetSignIn: it is both or neither.
func (s *Service) AddPassword(ctx context.Context, email, code, password string, v *LocalSignIn, hiddenIsLocal *bool) (p Person, err error) {
	if s.Teams && (v != nil || hiddenIsLocal != nil) {
		return p, errAlways // before an email is sent
	}
	if email, err = CleanEmail(email); err != nil {
		return p, err
	}
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return p, err
	}
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if p, err = s.addPassword(ctx, email, code, hash); err != nil || v == nil && hiddenIsLocal == nil {
			return err
		}
		if _, err := s.asOwner(ctx); err != nil {
			return err
		}
		return s.SetSignIn(ctx, v, hiddenIsLocal)
	})
	if errors.Is(err, errNoCode) {
		err = s.sendCode(ctx, p, email, "/settings")
	}
	return p, err
}

func (s *Service) addPassword(ctx context.Context, email, code, hash string) (Person, error) {
	return s.updateMe(ctx, func(ctx context.Context, p *Person) error {
		if p.PasswordHash != "" {
			return core.Conflict("There is already an email and password. Sign in with them.")
		}
		if err := s.mustKnow(ctx, *p); err != nil {
			return err
		}
		if err := s.confirmed(ctx, *p, email, code); err != nil {
			return err
		}
		p.Email, p.PasswordHash = email, hash
		if err := s.Door.Came(ctx, email); err != nil {
			return err
		}
		if err := s.store.DeleteResetLinks(ctx, p.ID); err != nil {
			return err
		}
		// Elsewhere it may be somebody who only picked this name.
		return s.store.EndSessions(ctx, p.ID)
	})
}

// CheckPassword returns the person that the email and password are from.
func (s *Service) CheckPassword(ctx context.Context, email, password string) (Person, error) {
	email = strings.TrimSpace(email)
	p, err := s.store.PersonByEmail(ctx, email)
	if err != nil && core.KindOf(err) != core.KindNotFound {
		return Person{}, err
	}
	// A browser where this person signed in before can always try, so that nobody can lock
	// them out. The answer is the same for an address that nobody has.
	if by, _ := ctx.Value(familiarKey{}).(core.ID); by == "" || by != p.ID {
		if s.guesses.count(email, 0) >= mostGuesses {
			return Person{}, core.TooMany("Too many wrong passwords for this address. Try again in an hour, choose a new password, or use a browser where you signed in before.")
		}
	}
	p, err = s.checkPassword(ctx, p, password, "That email and password don’t match.")
	if core.KindOf(err) == core.KindUnauthorized {
		s.guesses.count(email, 1)
	}
	return p, err
}

func (s *Service) checkPassword(ctx context.Context, p Person, password, wrong string) (Person, error) {
	kept := p.PasswordHash
	if kept == "" {
		kept = nobodys() // takes as long, so that it doesn't show whether somebody is known
	}
	ok, err := checkPassword(ctx, password, kept)
	if err != nil {
		return Person{}, err
	}
	if !ok || p.PasswordHash == "" {
		return Person{}, core.Unauthorized("%s", wrong)
	}
	return p, nil
}

// lock starts a change to who is there with this owner, so that two of them can't mix.
func (s *Service) lock(ctx context.Context, owner core.ID) (Account, error) {
	if err := s.journal.Lock(ctx, owner); err != nil {
		return Account{}, err
	}
	return s.Account(ctx)
}

// update changes a person.
func (s *Service) update(ctx context.Context, id core.ID, fn func(ctx context.Context, p *Person) error) (p Person, err error) {
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if p, err = s.store.Person(ctx, id); err != nil {
			return err
		}
		a, err := s.lock(ctx, p.OwnerID)
		if err != nil {
			return err
		}
		if p, err = s.store.Person(ctx, id); err != nil {
			return err
		}
		could := p.CanSignIn()
		if err := fn(ctx, &p); err != nil {
			return err
		}
		// Until now anybody could pick them, and connect something that keeps its access.
		if !could && p.CanSignIn() {
			if err := s.pause(ctx, p, func(all []Agent) ([]Agent, error) {
				return slices.DeleteFunc(all, func(g Agent) bool { return !g.Picked }), nil
			}); err != nil {
				return err
			}
			// A link they didn't use would replace how they sign in now.
			if err := s.store.SetInvite(ctx, p.ID, nil, nil, ""); err != nil {
				return err
			}
		}
		if err := canGetIn(a, p); err != nil {
			return err
		}
		if err := s.store.UpdatePerson(ctx, p); err != nil {
			if core.KindOf(err) == core.KindConflict {
				return core.Conflict("Somebody else here already uses that to sign in.")
			}
			return err
		}
		p, err = s.store.Person(ctx, id)
		return err
	})
	return p, err
}

func (s *Service) updateMe(ctx context.Context, fn func(ctx context.Context, p *Person) error) (Person, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return Person{}, err
	}
	if a.Automated() {
		return Person{}, core.Forbidden("Only a person can do this.")
	}
	return s.update(ctx, a.PersonID, func(ctx context.Context, p *Person) error {
		if ended(ctx, *p) {
			return core.Unauthorized("Sign in first.")
		}
		return fn(ctx, p)
	})
}

func canGetIn(a Account, p Person) error {
	if !p.CanSignIn() && !p.Invited() && a.LocalSignIn != Skip {
		return core.Invalid("You couldn’t get in any more. Add an email and password first.")
	}
	return nil
}

var errAlways = core.Forbidden("Everybody signs in here, on every network.")

// SetSignIn changes what happens on the local network, and which visits count
// as local. What is nil stays as it is.
func (s *Service) SetSignIn(ctx context.Context, v *LocalSignIn, hiddenIsLocal *bool) error {
	if v != nil && *v != Ask && *v != Skip {
		return core.Invalid("Choose whether sign-in is on or off on the local network: ask or skip.")
	}
	if s.Teams {
		return errAlways
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		a, err := s.Account(ctx)
		if err != nil {
			return err
		}
		if a, err = s.lock(ctx, a.OwnerID); err != nil {
			return err
		}
		owner, err := s.store.Person(ctx, a.OwnerID)
		if err != nil {
			return err
		}
		if v != nil {
			a.LocalSignIn = *v
		}
		if hiddenIsLocal != nil {
			if a.HiddenIsLocal && !*hiddenIsLocal && !owner.CanSignIn() {
				return core.Invalid("You might not get in any more. Add an email and password first.")
			}
			a.HiddenIsLocal = *hiddenIsLocal
		}
		if err := canGetIn(a, owner); err != nil {
			return err
		}
		return s.store.UpdateAccount(ctx, a)
	})
}

// ChangePassword also signs out every browser of that person. The caller signs its own back
// in. The agents and scripts in pause are paused with it, or nothing changes at all.
func (s *Service) ChangePassword(ctx context.Context, current, next string, pause []core.ID) (Person, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return Person{}, err
	}
	p, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return Person{}, err
	}
	if p.PasswordHash == "" {
		return Person{}, core.Invalid("There is no password yet.")
	}
	if ok, err := checkPassword(ctx, current, p.PasswordHash); err != nil {
		return Person{}, err
	} else if !ok {
		return Person{}, core.Invalid("The current password isn’t right.")
	}
	checked := p.PasswordHash
	return s.setPassword(ctx, p.ID, next, func(ctx context.Context, p *Person) error {
		// It may have been reset since, by somebody who no longer trusts whoever has the old one.
		if p.PasswordHash != checked {
			return core.Invalid("The current password isn’t right.")
		}
		return s.pause(ctx, *p, func(all []Agent) ([]Agent, error) {
			var out []Agent
			for _, id := range pause {
				i := slices.IndexFunc(all, func(g Agent) bool { return g.ID == id.Clean() })
				if i < 0 {
					return nil, notConnected()
				}
				out = append(out, all[i])
			}
			return out, nil
		})
	})
}

func (s *Service) setPassword(ctx context.Context, person core.ID, password string, also func(context.Context, *Person) error) (Person, error) {
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return Person{}, err
	}
	return s.update(ctx, person, func(ctx context.Context, p *Person) error {
		if err := also(ctx, p); err != nil {
			return err
		}
		p.PasswordHash = hash
		if err := s.store.DeleteResetLinks(ctx, p.ID); err != nil {
			return err
		}
		return s.store.EndSessions(ctx, p.ID)
	})
}

// NewResetLink returns a link that sets a new password for whoever has an email address, for
// an hour. Without an address it is for the owner. Others that were made before keep working,
// until one of them is used.
func (s *Service) NewResetLink(ctx context.Context, email string) (string, error) {
	if email == "" {
		if s.Teams {
			return "", core.Invalid("Give an email address: each team has its own owner.")
		}
		a, err := s.store.Account(ctx)
		if err != nil {
			return "", err
		}
		p, err := s.store.Person(ctx, a.OwnerID)
		if err != nil {
			return "", err
		}
		return s.resetLink(ctx, p)
	}
	p, err := s.store.PersonByEmail(ctx, strings.TrimSpace(email))
	if core.KindOf(err) == core.KindNotFound {
		return "", core.NotFound("Nobody here has that email address.")
	}
	if err != nil {
		return "", err
	}
	return s.resetLink(ctx, p)
}

func (s *Service) resetLink(ctx context.Context, p Person) (string, error) {
	token, now, page := rand.Text(), core.Now(), "/reset"
	if p.Email == "" {
		page += "?new" // it asks for an email too
	}
	// After the #, so it stays out of server and proxy logs.
	return s.baseURL + page + "#" + token, s.store.AddResetLink(ctx, p.ID, hash(token), now.Add(resetTime), now)
}

// mayMail says whether enough time has passed since the last reset email to somebody, and
// counts this one. When it can't be sent, undo lets the person try again.
func (s *Service) mayMail(person core.ID) (undo func(), ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	last := s.mailedAt[person]
	if time.Since(last) < resetPause {
		return nil, false
	}
	s.mailedAt[person] = time.Now()
	return func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		s.mailedAt[person] = last
	}, true
}

// SendReset emails a reset link when the address is somebody's, unless one was sent a
// moment ago. It never tells the caller whether it did.
func (s *Service) SendReset(ctx context.Context, email string) error {
	if s.mailer == nil {
		return core.Invalid("This install can’t send email. Run “boardie reset-password” on the server instead.")
	}
	p, err := s.store.PersonByEmail(ctx, strings.TrimSpace(email))
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err != nil {
		return err
	}
	undo, ok := s.mayMail(p.ID)
	if !ok {
		return nil
	}
	link, err := s.resetLink(ctx, p)
	if err != nil {
		undo()
		return err
	}
	// In the background: waiting would show that the address matched.
	go func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), time.Minute)
		defer cancel()
		if err := s.mailer.Send(ctx, p.Email, core.Email{
			Subject: "Choose a new password",
			Text:    "Somebody asked for a new password for your account.",
			Button:  "Choose a password",
			Link:    link,
			Note:    "The link works once, for one hour. If you didn’t ask for it, you can ignore this email.",
		}); err != nil {
			undo()
			slog.Error("sending the password reset email failed", "error", err)
		}
	}()
	return nil
}

// ResetPassword sets a new password with the secret from a reset link. Somebody
// without an email needs one too. It can pause all their agents and scripts, but
// not some: whoever has the link isn't signed in, so nobody told them the names.
func (s *Service) ResetPassword(ctx context.Context, token, email, password string, pauseAgents bool) error {
	used := core.Invalid("This link has expired or was already used. Ask for a new one.")
	id, err := s.store.ResetLink(ctx, hash(token), core.Now())
	if core.KindOf(err) == core.KindNotFound {
		return used
	}
	if err != nil {
		return err
	}
	p, err := s.setPassword(ctx, id, password, func(ctx context.Context, p *Person) error {
		// Again, now that nobody else can use it.
		if _, err := s.store.ResetLink(ctx, hash(token), core.Now()); core.KindOf(err) == core.KindNotFound {
			return used
		} else if err != nil {
			return err
		}
		if p.Email == "" {
			if p.Email, err = CleanEmail(email); err != nil {
				return err
			}
		}
		if !pauseAgents {
			return nil
		}
		return s.pause(ctx, *p, func(all []Agent) ([]Agent, error) { return all, nil })
	})
	if err == nil {
		s.guesses.forget(p.Email) // those were for the old one
	}
	return err
}

// LinkOIDC adds an OpenID Connect sign-in to the actor. The caller signs their browser back in.
func (s *Service) LinkOIDC(ctx context.Context, issuer, subject string) (Person, error) {
	return s.updateMe(ctx, func(ctx context.Context, p *Person) error {
		first := !p.CanSignIn()
		if err := s.mustKnow(ctx, *p); err != nil {
			return err
		}
		p.OIDCIssuer, p.OIDCSubject = issuer, subject
		if !first {
			return nil
		}
		return s.store.EndSessions(ctx, p.ID)
	})
}

// UnlinkOIDC also signs out every browser of that person. The caller signs its own back in.
func (s *Service) UnlinkOIDC(ctx context.Context) (Person, error) {
	return s.updateMe(ctx, func(ctx context.Context, p *Person) error {
		if err := s.mustKnow(ctx, *p); err != nil {
			return err
		}
		p.OIDCIssuer, p.OIDCSubject = "", ""
		return s.store.EndSessions(ctx, p.ID)
	})
}

// CheckOIDC returns the person that this OpenID Connect sign-in was linked to. A matching
// email address is never enough.
func (s *Service) CheckOIDC(ctx context.Context, issuer, subject string) (Person, error) {
	p, err := s.store.PersonByOIDC(ctx, issuer, subject)
	if core.KindOf(err) == core.KindNotFound {
		return Person{}, core.Unauthorized("That sign-in isn’t linked to anyone here.")
	}
	return p, err
}

// Secret returns a random value of 32 bytes that stays the same for this install.
func (s *Service) Secret(ctx context.Context, name string) ([]byte, error) {
	fresh := make([]byte, 32)
	rand.Read(fresh)
	return s.store.Secret(ctx, name, fresh)
}

func hash(secret string) []byte {
	h := sha256.Sum256([]byte(secret))
	return h[:]
}

// Agents and scripts

const keyPrefix = "kb_"

// IsKey tells keys apart from what approved agents send. That starts with random
// letters, so it can start like a key too, but only it has a dot.
func IsKey(s string) bool { return strings.HasPrefix(s, keyPrefix) && !strings.Contains(s, ".") }

func (s *Service) Agents(ctx context.Context) ([]Agent, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	return s.store.Agents(ctx, a.PersonID)
}

// savable refuses what PostgreSQL can't keep in a text.
func savable(name string) error {
	if strings.ContainsRune(name, 0) {
		return core.Invalid("This contains characters that can’t be saved.")
	}
	return nil
}

func cleanName(name string) (string, error) {
	name = strings.Join(strings.Fields(name), " ")
	if name == "" {
		return "", core.Invalid("Give the agent or script a name.")
	}
	if len([]rune(name)) > 80 {
		return "", core.Invalid("The name can’t be longer than 80 characters.")
	}
	return name, savable(name)
}

// AddAgent connects an agent or script and returns its key, which is not kept.
func (s *Service) AddAgent(ctx context.Context, name string, readOnly bool) (Agent, string, error) {
	name, err := cleanName(name)
	if err != nil {
		return Agent{}, "", err
	}
	raw := make([]byte, 30)
	rand.Read(raw)
	key := keyPrefix + base64.RawURLEncoding.EncodeToString(raw)
	g := Agent{ID: core.NewID(), Name: name, Icon: iconOfName(name), Kind: ByKey, KeyEnding: key[len(key)-4:], CreatedAt: core.Now(), ReadOnly: readOnly}
	err = s.writeAgent(ctx, "agent.connected", func(ctx context.Context, a core.Actor) (core.Change, error) {
		others, err := s.store.Agents(ctx, a.PersonID)
		if err != nil {
			return core.Change{}, err
		}
		if taken(others, name) {
			return core.Change{}, nameTaken()
		}
		g.Color = nextColor(others)
		if g.Picked, err = s.onlyPicked(ctx, a); err != nil {
			return core.Change{}, err
		}
		return core.Set("agent", g.ID, g), s.store.InsertAgent(ctx, a.PersonID, g, hash(key))
	})
	return g, key, err
}

func taken(agents []Agent, name string) bool {
	for _, a := range agents {
		if strings.EqualFold(a.Name, name) {
			return true
		}
	}
	return false
}

// nextColor is the first of the colors that the fewest agents have.
func nextColor(agents []Agent) string {
	used := map[string]int{}
	for _, a := range agents {
		used[a.Color]++
	}
	return slices.MinFunc(Colors, func(a, b string) int { return used[a] - used[b] })
}

func nameTaken() error {
	return core.Conflict("That name is taken. Choose another one.")
}

// ApproveAgent connects an agent that was approved in the browser. The app is
// what the agent calls itself, and the name what the person made of it.
func (s *Service) ApproveAgent(ctx context.Context, name, app string, readOnly bool, also func(ctx context.Context, g Agent) error) error {
	name, err := cleanName(name)
	if err != nil {
		return err
	}
	return s.writeAgent(ctx, "agent.connected", func(ctx context.Context, a core.Actor) (core.Change, error) {
		others, err := s.store.Agents(ctx, a.PersonID)
		if err != nil {
			return core.Change{}, err
		}
		if taken(others, name) {
			return core.Change{}, nameTaken()
		}
		g := Agent{ID: core.NewID(), Name: name, Color: nextColor(others), Icon: iconOf(app), Kind: ByApproval, CreatedAt: core.Now(), ReadOnly: readOnly}
		if g.Picked, err = s.onlyPicked(ctx, a); err != nil {
			return core.Change{}, err
		}
		if err := s.store.InsertAgent(ctx, a.PersonID, g, nil); err != nil {
			return core.Change{}, err
		}
		return core.Set("agent", g.ID, g), also(ctx, g)
	})
}

// ChangeAgent changes the name shown next to future changes, the icon, whether it can
// only read, which holds from its next request, and whether it is paused, which also
// ends what it follows. What is nil stays as it is.
func (s *Service) ChangeAgent(ctx context.Context, id core.ID, name, icon *string, readOnly, paused *bool) (g Agent, err error) {
	if name != nil {
		clean, err := cleanName(*name)
		if err != nil {
			return g, err
		}
		name = &clean
	}
	if icon != nil && !slices.Contains(Icons, *icon) {
		return g, core.Invalid("There is no such icon.")
	}
	err = s.writeAgent(ctx, "agent.changed", func(ctx context.Context, a core.Actor) (core.Change, error) {
		others, err := s.store.Agents(ctx, a.PersonID)
		if err != nil {
			return core.Change{}, err
		}
		i := slices.IndexFunc(others, func(o Agent) bool { return o.ID == id.Clean() })
		if i < 0 {
			return core.Change{}, notConnected()
		}
		g = others[i]
		if name != nil {
			if taken(slices.Delete(others, i, i+1), *name) {
				return core.Change{}, nameTaken()
			}
			g.Name = *name
			if err := s.store.RenameAgent(ctx, id, g.Name); err != nil {
				return core.Change{}, err
			}
		}
		if icon != nil {
			g.Icon = *icon
			if err := s.store.SetAgentIcon(ctx, id, g.Icon); err != nil {
				return core.Change{}, err
			}
		}
		if readOnly != nil {
			g.ReadOnly = *readOnly
			if err := s.store.SetAgentReadOnly(ctx, id, g.ReadOnly); err != nil {
				return core.Change{}, err
			}
		}
		if paused != nil {
			g.Paused = *paused
			if err := s.store.SetAgentPaused(ctx, id, g.Paused); err != nil {
				return core.Change{}, err
			}
		}
		return core.Set("agent", g.ID, g), nil
	})
	return g, err
}

func notConnected() error { return core.NotFound("That agent or script isn’t connected.") }

// pause pauses the agents that pick returns, as part of a change to a person. It is
// always that person who does it.
func (s *Service) pause(ctx context.Context, p Person, pick func(all []Agent) ([]Agent, error)) error {
	all, err := s.store.Agents(ctx, p.ID)
	if err != nil {
		return err
	}
	picked, err := pick(all)
	if err != nil {
		return err
	}
	var changes []core.Change
	for _, g := range picked {
		if g.Paused {
			continue
		}
		g.Paused = true
		if err := s.store.SetAgentPaused(ctx, g.ID, true); err != nil {
			return err
		}
		changes = append(changes, core.Set("agent", g.ID, g))
	}
	if len(changes) == 0 {
		return nil
	}
	return core.Publish(ctx, s.journal, p.Actor(), core.Event{Type: "agent.changed", To: []core.ID{p.ID}, Changes: changes})
}

// Disconnect removes an agent's access at once. What it did stays.
func (s *Service) Disconnect(ctx context.Context, id core.ID) error {
	return s.writeAgent(ctx, "agent.disconnected", func(ctx context.Context, a core.Actor) (core.Change, error) {
		if err := s.boards.TakeBack(ctx, id.Clean()); err != nil {
			return core.Change{}, err
		}
		return core.Gone("agent", id.Clean()), s.store.DeleteAgent(ctx, a.PersonID, id)
	})
}

func (s *Service) writeAgent(ctx context.Context, event string, fn func(context.Context, core.Actor) (core.Change, error)) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if a.Automated() {
		return core.Forbidden("Only a signed-in person can manage agents and scripts.")
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		if p, err := s.store.Person(ctx, a.PersonID); err != nil {
			return err
		} else if ended(ctx, p) {
			return core.Unauthorized("Sign in first.")
		}
		c, err := fn(ctx, a)
		if err != nil {
			return err
		}
		e := core.Event{Type: event, To: []core.ID{a.PersonID}, Changes: []core.Change{c}}
		if event == "agent.connected" {
			if err := s.Text.Add(ctx, a.OwnerID, limits.Size(e)); err != nil {
				return err
			}
		}
		return core.Publish(ctx, s.journal, a, e)
	})
}

// CheckKey returns who a key belongs to.
func (s *Service) CheckKey(ctx context.Context, key string) (core.Actor, error) {
	whose, g, err := s.store.AgentByKey(ctx, hash(key))
	return s.active(ctx, whose, g, err)
}

// CheckAgent returns the actor for an agent whose token was found to be good.
func (s *Service) CheckAgent(ctx context.Context, id core.ID) (core.Actor, error) {
	whose, g, err := s.store.Agent(ctx, id)
	return s.active(ctx, whose, g, err)
}

// active turns a found agent into an actor and notes that it is active.
func (s *Service) active(ctx context.Context, whose Person, g Agent, err error) (core.Actor, error) {
	if core.KindOf(err) == core.KindNotFound {
		return core.Actor{}, core.Unauthorized("This key doesn’t work. It may have been disconnected.")
	}
	if err != nil {
		return core.Actor{}, err
	}
	// Not a sign-in problem: one that is told to sign in again would lose what it has.
	if g.Paused {
		return core.Actor{}, core.Forbidden("Your access is paused. Only %s can resume it, in Settings, under “Agents and scripts”.", whose.Name)
	}
	if pause, err := s.Paused(ctx, whose.OwnerID); err != nil {
		return core.Actor{}, err
	} else if pause != nil {
		return core.Actor{}, core.Forbidden("Your access is paused, because the whole team’s is. Its people see why when they open Boardie.")
	}
	if now := core.Now(); g.LastActiveAt == nil || now.Sub(*g.LastActiveAt) > time.Minute {
		if err := s.store.TouchAgent(ctx, g.ID, now); err != nil {
			return core.Actor{}, err
		}
	}
	return core.Actor{OwnerID: whose.OwnerID, PersonID: whose.ID, Person: whose.Name, AgentID: g.ID, Name: g.Name, Color: g.Color, Icon: g.Icon, ReadOnly: g.ReadOnly}, nil
}
