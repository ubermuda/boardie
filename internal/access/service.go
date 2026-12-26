package access

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"log/slog"
	"net/mail"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// OwnerName is how the person appears to agents and scripts. The web app says
// "You".
const OwnerName = "Owner"

const (
	resetTime  = time.Hour
	resetPause = 5 * time.Minute // between two emails
)

type Service struct {
	store   Store
	tx      core.Transactor
	journal core.Journal
	mailer  Mailer
	baseURL string

	mu       sync.Mutex
	mailedAt time.Time // the last reset link
}

func NewService(store Store, tx core.Transactor, journal core.Journal, mailer Mailer, baseURL string) *Service {
	return &Service{store: store, tx: tx, journal: journal, mailer: mailer, baseURL: baseURL}
}

// Person is the actor for the person who owns the install.
func Person(owner core.ID) core.Actor { return core.Actor{OwnerID: owner, Name: OwnerName} }

// CanEmail says whether password resets can be sent by email.
func (s *Service) CanEmail() bool { return s.mailer != nil }

// Account returns a core not-found error until the first account is created.
func (s *Service) Account(ctx context.Context) (Account, error) { return s.store.Account(ctx) }

func cleanEmail(e string) (string, error) {
	e = strings.TrimSpace(e)
	a, err := mail.ParseAddress(e)
	if err != nil || a.Address != e || len(e) > 254 {
		return "", core.Invalid("Enter a valid email address.")
	}
	return e, nil
}

// CreateAccount makes the first account. After that, sign-up is closed.
func (s *Service) CreateAccount(ctx context.Context, email, password string) (Account, error) {
	if err := s.isNew(ctx); err != nil {
		return Account{}, err
	}
	email, err := cleanEmail(email)
	if err != nil {
		return Account{}, err
	}
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return Account{}, err
	}
	a := Account{OwnerID: core.NewID(), Email: email, PasswordHash: hash, LocalSignIn: NotChosen, CreatedAt: core.Now()}
	return a, s.insert(ctx, a)
}

// SkipAccount turns sign-in off on the local network, without a way to sign
// in from a public one. The caller makes sure that this comes from the local network.
func (s *Service) SkipAccount(ctx context.Context, hiddenIsLocal bool) error {
	if err := s.isNew(ctx); err != nil {
		return err
	}
	return s.insert(ctx, Account{OwnerID: core.NewID(), LocalSignIn: Skip, HiddenIsLocal: hiddenIsLocal, CreatedAt: core.Now()})
}

var errSetUp = core.Conflict("This install is already set up. Open it again.")

func (s *Service) isNew(ctx context.Context) error {
	_, err := s.store.Account(ctx)
	if err == nil {
		return errSetUp
	}
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	return err
}

func (s *Service) insert(ctx context.Context, a Account) error {
	err := s.store.InsertAccount(ctx, a)
	if core.KindOf(err) == core.KindConflict {
		return errSetUp
	}
	return err
}

// AddPassword gives an install without one an email and password.
func (s *Service) AddPassword(ctx context.Context, email, password string) (Account, error) {
	email, err := cleanEmail(email)
	if err != nil {
		return Account{}, err
	}
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return Account{}, err
	}
	var out Account
	err = s.update(ctx, func(_ context.Context, a *Account) error {
		if a.PasswordHash != "" {
			return core.Conflict("There is already an email and password. Sign in with them.")
		}
		a.Email, a.PasswordHash = email, hash
		out = *a
		return nil
	})
	return out, err
}

// CheckPassword returns the account when the email and password match it.
func (s *Service) CheckPassword(ctx context.Context, email, password string) (Account, error) {
	a, err := s.store.Account(ctx)
	if err != nil {
		return Account{}, err
	}
	if a.PasswordHash == "" {
		return Account{}, core.Unauthorized("This install has no password yet.")
	}
	ok, err := checkPassword(ctx, password, a.PasswordHash)
	if err != nil {
		return Account{}, err
	}
	if !strings.EqualFold(strings.TrimSpace(email), a.Email) || !ok {
		return Account{}, core.Unauthorized("That email and password don’t match.")
	}
	return a, nil
}

// update changes the account under a lock, so two changes can't mix.
func (s *Service) update(ctx context.Context, fn func(ctx context.Context, a *Account) error) error {
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		a, err := s.store.Account(ctx)
		if err != nil {
			return err
		}
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		if a, err = s.store.Account(ctx); err != nil {
			return err
		}
		if err := fn(ctx, &a); err != nil {
			return err
		}
		if !a.CanSignIn() && a.LocalSignIn != Skip {
			return core.Invalid("Nobody could get in any more. Add an email and password first.")
		}
		return s.store.UpdateAccount(ctx, a)
	})
}

// SetSignIn changes what happens on the local network, and which visits count
// as local. What is nil stays as it is.
func (s *Service) SetSignIn(ctx context.Context, v *LocalSignIn, hiddenIsLocal *bool) error {
	if v != nil && *v != Ask && *v != Skip {
		return core.Invalid("Choose whether sign-in is on or off on the local network: ask or skip.")
	}
	return s.update(ctx, func(_ context.Context, a *Account) error {
		if v != nil {
			a.LocalSignIn = *v
		}
		if hiddenIsLocal != nil {
			if a.HiddenIsLocal && !*hiddenIsLocal && !a.CanSignIn() {
				return core.Invalid("You might not get in any more. Add an email and password first.")
			}
			a.HiddenIsLocal = *hiddenIsLocal
		}
		return nil
	})
}

// ChangePassword also signs out every browser. The caller signs its own back in. The
// agents and scripts in pause are paused with it, or nothing changes at all.
func (s *Service) ChangePassword(ctx context.Context, current, next string, pause []core.ID) error {
	a, err := s.store.Account(ctx)
	if err != nil {
		return err
	}
	if a.PasswordHash == "" {
		return core.Invalid("There is no password yet.")
	}
	if ok, err := checkPassword(ctx, current, a.PasswordHash); err != nil {
		return err
	} else if !ok {
		return core.Invalid("The current password isn’t right.")
	}
	return s.setPassword(ctx, next, func(ctx context.Context, a *Account) error {
		return s.pause(ctx, a.OwnerID, func(all []Agent) ([]Agent, error) {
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

func (s *Service) setPassword(ctx context.Context, password string, also func(context.Context, *Account) error) error {
	hash, err := hashPassword(ctx, password)
	if err != nil {
		return err
	}
	return s.update(ctx, func(ctx context.Context, a *Account) error {
		if err := also(ctx, a); err != nil {
			return err
		}
		a.PasswordHash = hash
		if err := s.store.DeleteResetLinks(ctx); err != nil {
			return err
		}
		return s.store.EndSessions(ctx)
	})
}

// NewResetLink returns a link that sets a new password, for an hour. Others that were made
// before keep working, until one of them is used.
func (s *Service) NewResetLink(ctx context.Context) (string, error) {
	if _, err := s.store.Account(ctx); err != nil {
		return "", err
	}
	token, now := rand.Text(), core.Now()
	// After the #, so it stays out of server and proxy logs.
	return s.baseURL + "/reset#" + token, s.store.AddResetLink(ctx, hash(token), now.Add(resetTime), now)
}

// mayMail says whether enough time has passed since the last reset email, and counts this
// one. When it can't be sent, undo lets the person try again.
func (s *Service) mayMail() (undo func(), ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	last := s.mailedAt
	if time.Since(last) < resetPause {
		return nil, false
	}
	s.mailedAt = time.Now()
	return func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		s.mailedAt = last
	}, true
}

// SendReset emails a reset link when the address is the account's, unless one was sent a
// moment ago. It never tells the caller whether it did.
func (s *Service) SendReset(ctx context.Context, email string) error {
	if s.mailer == nil {
		return core.Invalid("This install can’t send email. Run “boardie reset-password” on the server instead.")
	}
	a, err := s.store.Account(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err != nil {
		return err
	}
	if a.Email == "" || !strings.EqualFold(strings.TrimSpace(email), a.Email) {
		return nil
	}
	undo, ok := s.mayMail()
	if !ok {
		return nil
	}
	link, err := s.NewResetLink(ctx)
	if err != nil {
		undo()
		return err
	}
	// In the background: waiting would show that the address matched.
	go func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), time.Minute)
		defer cancel()
		if err := s.mailer.Send(ctx, a.Email, core.Email{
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

// ResetPassword sets a new password with the secret from a reset link. An
// install without an email needs one too. It can pause all agents and scripts, but
// not some: whoever has the link isn't signed in, so nobody told them the names.
func (s *Service) ResetPassword(ctx context.Context, token, email, password string, pauseAgents bool) error {
	return s.setPassword(ctx, password, func(ctx context.Context, a *Account) error {
		ok, err := s.store.HasResetLink(ctx, hash(token), core.Now())
		if err != nil {
			return err
		}
		if !ok {
			return core.Invalid("This link has expired or was already used. Ask for a new one.")
		}
		if a.Email == "" {
			if a.Email, err = cleanEmail(email); err != nil {
				return err
			}
		}
		if !pauseAgents {
			return nil
		}
		return s.pause(ctx, a.OwnerID, func(all []Agent) ([]Agent, error) { return all, nil })
	})
}

// LinkOIDC adds an OpenID Connect sign-in to the account.
func (s *Service) LinkOIDC(ctx context.Context, issuer, subject string) (out Account, err error) {
	err = s.update(ctx, func(_ context.Context, a *Account) error {
		a.OIDCIssuer, a.OIDCSubject = issuer, subject
		out = *a
		return nil
	})
	return out, err
}

// UnlinkOIDC also signs out every browser. The caller signs its own back in when
// there is still a way to sign in.
func (s *Service) UnlinkOIDC(ctx context.Context) (out Account, err error) {
	err = s.update(ctx, func(ctx context.Context, a *Account) error {
		a.OIDCIssuer, a.OIDCSubject = "", ""
		out = *a
		return s.store.EndSessions(ctx)
	})
	return out, err
}

// CheckOIDC returns the account when this OpenID Connect sign-in was linked to
// it. A matching email address is never enough.
func (s *Service) CheckOIDC(ctx context.Context, issuer, subject string) (Account, error) {
	a, err := s.store.Account(ctx)
	if err != nil {
		return Account{}, err
	}
	if subject == "" || a.OIDCIssuer != issuer || a.OIDCSubject != subject {
		return Account{}, core.Unauthorized("That sign-in isn’t linked to this app.")
	}
	return a, nil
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
	return s.store.Agents(ctx, a.OwnerID)
}

func cleanName(name string) (string, error) {
	name = strings.Join(strings.Fields(name), " ")
	if name == "" {
		return "", core.Invalid("Give the agent or script a name.")
	}
	if len([]rune(name)) > 80 {
		return "", core.Invalid("The name can’t be longer than 80 characters.")
	}
	return name, nil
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
		others, err := s.store.Agents(ctx, a.OwnerID)
		if err != nil {
			return core.Change{}, err
		}
		if taken(others, name) {
			return core.Change{}, nameTaken()
		}
		g.Color = nextColor(others)
		return core.Set("agent", g.ID, g), s.store.InsertAgent(ctx, a.OwnerID, g, hash(key))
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
		others, err := s.store.Agents(ctx, a.OwnerID)
		if err != nil {
			return core.Change{}, err
		}
		if taken(others, name) {
			return core.Change{}, nameTaken()
		}
		g := Agent{ID: core.NewID(), Name: name, Color: nextColor(others), Icon: iconOf(app), Kind: ByApproval, CreatedAt: core.Now(), ReadOnly: readOnly}
		if err := s.store.InsertAgent(ctx, a.OwnerID, g, nil); err != nil {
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
		others, err := s.store.Agents(ctx, a.OwnerID)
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

// pause pauses the agents that pick returns, as part of a change to the account. It is
// always the person who does that.
func (s *Service) pause(ctx context.Context, owner core.ID, pick func(all []Agent) ([]Agent, error)) error {
	all, err := s.store.Agents(ctx, owner)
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
	return core.Publish(ctx, s.journal, Person(owner), core.Event{Type: "agent.changed", Changes: changes})
}

// Disconnect removes an agent's access at once. What it did stays.
func (s *Service) Disconnect(ctx context.Context, id core.ID) error {
	return s.writeAgent(ctx, "agent.disconnected", func(ctx context.Context, a core.Actor) (core.Change, error) {
		return core.Gone("agent", id.Clean()), s.store.DeleteAgent(ctx, a.OwnerID, id)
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
		c, err := fn(ctx, a)
		if err != nil {
			return err
		}
		return core.Publish(ctx, s.journal, a, core.Event{Type: event, Changes: []core.Change{c}})
	})
}

// CheckKey returns who a key belongs to.
func (s *Service) CheckKey(ctx context.Context, key string) (core.Actor, error) {
	owner, g, err := s.store.AgentByKey(ctx, hash(key))
	return s.active(ctx, owner, g, err)
}

// CheckAgent returns the actor for an agent whose token was found to be good.
func (s *Service) CheckAgent(ctx context.Context, id core.ID) (core.Actor, error) {
	owner, g, err := s.store.Agent(ctx, id)
	return s.active(ctx, owner, g, err)
}

// active turns a found agent into an actor and notes that it is active.
func (s *Service) active(ctx context.Context, owner core.ID, g Agent, err error) (core.Actor, error) {
	if core.KindOf(err) == core.KindNotFound {
		return core.Actor{}, core.Unauthorized("This key doesn’t work. It may have been disconnected.")
	}
	if err != nil {
		return core.Actor{}, err
	}
	// Not a sign-in problem: one that is told to sign in again would lose what it has.
	if g.Paused {
		return core.Actor{}, core.Forbidden("The owner has paused your access. Only they can resume it, in Settings, under “Agents and scripts”.")
	}
	if now := core.Now(); g.LastActiveAt == nil || now.Sub(*g.LastActiveAt) > time.Minute {
		if err := s.store.TouchAgent(ctx, g.ID, now); err != nil {
			return core.Actor{}, err
		}
	}
	return core.Actor{OwnerID: owner, AgentID: g.ID, Name: g.Name, Color: g.Color, Icon: g.Icon, ReadOnly: g.ReadOnly}, nil
}
