package beta

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"log/slog"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
)

// Anybody can leave an email address to get a spot later. It isn't kept before somebody has
// opened the link that is sent there, so nobody can put others on the list. Being on it takes no
// seat. See ADR-025.

const (
	confirmTime = 7 * 24 * time.Hour
	keepWaiting = 365 * 24 * time.Hour // as the privacy policy says

	mostToAddress = 3 // emails a day
	mostToAll     = 2000
)

// Waiting is somebody on the list.
type Waiting struct {
	ID    core.ID
	Email string
	At    time.Time
}

// Invitation is one to a new team, which nobody accepted yet.
type Invitation struct {
	ID    core.ID
	Email string // empty when it was made with "boardie add-team", which prints a link
	Name  string // only with "boardie add-team"
	Sent  time.Time
	Until time.Time // may have passed
}

// List is what the waiting list needs, apart from the store.
type List struct {
	Access *access.Service
	Mailer access.Mailer
	URL    string // of this server

	mu    sync.Mutex
	since time.Time
	sent  map[string]int
}

// may counts an email to an address, unless that is too many today.
func (l *List) may(email string) error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if time.Since(l.since) > 24*time.Hour {
		l.since, l.sent = time.Now(), map[string]int{}
	}
	email = strings.ToLower(email)
	if l.sent[email] >= mostToAddress {
		return core.TooMany("Too many emails were sent to this address. Try again tomorrow.")
	}
	if l.sent[""] >= mostToAll {
		return core.TooMany("Too many people are signing up today. Try again tomorrow.")
	}
	l.sent[email]++
	l.sent[""]++
	return nil
}

func (s *Service) send(ctx context.Context, to string, e core.Email) error {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if err := s.Mailer.Send(ctx, to, e); err != nil {
		slog.Error("sending an email for the waiting list failed", "error", err)
		return core.Unavailable("The email couldn’t be sent. Check the address, or try again later.")
	}
	return nil
}

// sign makes what only an email to this address has. It is made from what it is for, so there is
// nothing to keep.
func (s *Service) sign(ctx context.Context, what, email string) (string, error) {
	secret, err := s.Access.Secret(ctx, "waiting-list")
	if err != nil {
		return "", err
	}
	h := hmac.New(sha256.New, secret)
	fmt.Fprintf(h, "%s\n%s", what, email)
	return base64.RawURLEncoding.EncodeToString(h.Sum(nil)[:18]), nil
}

func (s *Service) signed(ctx context.Context, what, email, code string) error {
	right, err := s.sign(ctx, what, email)
	if err == nil && !hmac.Equal([]byte(right), []byte(code)) {
		err = core.Invalid("This link is incomplete. Open the whole link from the email.")
	}
	return err
}

// link leads to a page with what the email proves after the #, which stays in the browser.
func (s *Service) link(page, email, code string) string {
	return s.URL + page + "#" + url.Values{"email": {email}, "code": {code}}.Encode()
}

func (s *Service) leaveLink(ctx context.Context, email string) (string, error) {
	code, err := s.sign(ctx, "leave", email)
	return s.link("/waiting/leave", email, code), err
}

// Ask sends a link to put an address on the list. It says the same for every address: only
// the email tells whether somebody is on the list or uses Boardie already.
func (s *Service) Ask(ctx context.Context, email string) error {
	// There is a list as long as the number of seats is limited.
	if _, err := s.Seats(ctx); core.KindOf(err) == core.KindNotFound {
		return core.NotFound("This Boardie has no waiting list.")
	} else if err != nil {
		return err
	}
	email, err := access.CleanEmail(email)
	if err != nil {
		return err
	}
	if err := s.may(email); err != nil {
		return err
	}
	e, err := s.answer(ctx, email)
	if err != nil {
		return err
	}
	return s.send(ctx, email, e)
}

func (s *Service) answer(ctx context.Context, email string) (e core.Email, err error) {
	uses, err := s.Access.Uses(ctx, email)
	if err != nil {
		return e, err
	}
	if uses {
		return core.Email{
			Subject: "You already use this address",
			Text:    "Somebody asked for a spot on Boardie with this email address, but you already sign in with it.",
			Button:  "Sign in",
			Link:    s.URL + "/sign-in",
			Note:    "If this wasn’t you, you can ignore this email.",
		}, nil
	}
	leave, err := s.leaveLink(ctx, email)
	if err != nil {
		return e, err
	}
	const other = "Take me off the list"
	if _, err := s.store.WaitingByEmail(ctx, email); err == nil {
		return core.Email{
			Subject: "You’re already on the waiting list",
			Text:    "You don’t need to do anything. We’ll email you when there is a spot for you on Boardie.",
			Note:    "If you don’t want one any more, use the link below.",
			Other:   other, OtherLink: leave,
		}, nil
	} else if core.KindOf(err) != core.KindNotFound {
		return e, err
	}
	until := strconv.FormatInt(time.Now().Add(confirmTime).Unix(), 10)
	code, err := s.sign(ctx, "join "+until, email)
	return core.Email{
		Subject: "Confirm your email address",
		Text:    "You asked for a spot on Boardie. Confirm that this address is yours, and we’ll email you when there is one.",
		Button:  "Put me on the list",
		Link:    s.link("/waiting", email, until+"."+code),
		Note:    "The button works for 7 days. If you didn’t ask for this, you can ignore this email. We don’t keep your address then.",
		Other:   other, OtherLink: leave,
	}, err
}

// Confirm puts an address on the list with the code from the email.
func (s *Service) Confirm(ctx context.Context, email, code string) error {
	if !s.teams {
		return core.NotFound("This Boardie has no waiting list.")
	}
	until, code, _ := strings.Cut(code, ".")
	if err := s.signed(ctx, "join "+until, email, code); err != nil {
		return err
	}
	if at, err := strconv.ParseInt(until, 10, 64); err != nil || time.Now().Unix() > at {
		return core.Invalid("This link has expired. Ask for a spot again to get a new one.")
	}
	if uses, err := s.Access.Uses(ctx, email); err != nil || uses {
		return err // they came in since
	}
	return s.store.AddWaiting(ctx, Waiting{ID: core.NewID(), Email: email, At: core.Now()})
}

// Leave takes an address off the list, with the code that every email about the list has. It is
// fine when it isn't there any more.
func (s *Service) Leave(ctx context.Context, email, code string) error {
	if !s.teams {
		return core.NotFound("This Boardie has no waiting list.")
	}
	if err := s.signed(ctx, "leave", email, code); err != nil {
		return err
	}
	return s.Came(ctx, email)
}

// Came takes somebody off the list who doesn't need it any more, also when somebody else invited them.
func (s *Service) Came(ctx context.Context, email string) error {
	if !s.teams {
		return nil
	}
	w, err := s.store.WaitingByEmail(ctx, email)
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err != nil {
		return err
	}
	return s.store.RemoveWaiting(ctx, w.ID)
}

// Tidy forgets addresses that were on the list for a year.
func (s *Service) Tidy(ctx context.Context) error {
	return s.store.RemoveOldWaiting(ctx, core.Now().Add(-keepWaiting))
}

// Below is for whoever runs the beta. None of it is in the API.

// Waiting returns the list, whoever is on it the longest first.
func (s *Service) Waiting(ctx context.Context) ([]Waiting, error) { return s.store.Waiting(ctx) }

func (s *Service) RemoveWaiting(ctx context.Context, id core.ID) error {
	return s.store.RemoveWaiting(ctx, id)
}

// ready is the email for somebody who gets a spot.
func ready(_ access.Person, link, no string) core.Email {
	return core.Email{
		Subject: "Your spot on Boardie is ready",
		Text:    "You can come in now. Set up your boards, and share them with somebody if you like.",
		Button:  "Set up your boards",
		Link:    link,
		Note:    "We hold your spot for 7 days. After that, it goes to somebody else.",
		Other:   "I don’t want my spot any more", OtherLink: no,
	}
}

// InviteWaiting gives somebody on the list a spot: a team of their own. They leave the list, but
// not when the email can't be sent.
func (s *Service) InviteWaiting(ctx context.Context, id core.ID) (Invitation, error) {
	all, err := s.store.Waiting(ctx)
	if err != nil {
		return Invitation{}, err
	}
	for _, w := range all {
		if w.ID == id.Clean() {
			return s.InviteAddress(ctx, w.Email)
		}
	}
	return Invitation{}, core.NotFound("They aren’t on the waiting list any more.")
}

// InviteAddress does the same for any address, on the list or not.
func (s *Service) InviteAddress(ctx context.Context, email string) (Invitation, error) {
	email, err := access.CleanEmail(email)
	if err != nil {
		return Invitation{}, err
	}
	if uses, err := s.Access.Uses(ctx, email); err != nil {
		return Invitation{}, err
	} else if uses {
		return Invitation{}, core.Conflict("Somebody already uses Boardie with that address.")
	}
	all, err := s.Invitations(ctx)
	if err != nil {
		return Invitation{}, err
	}
	for _, i := range all {
		if strings.EqualFold(i.Email, email) {
			return Invitation{}, core.Conflict("That address already has an invitation. Send it again instead.")
		}
	}
	p, err := s.Access.InviteTeam(ctx, email, ready)
	if err != nil {
		return Invitation{}, err
	}
	if w, err := s.store.WaitingByEmail(ctx, email); err == nil {
		err = s.store.RemoveWaiting(ctx, w.ID)
		if err != nil {
			return Invitation{}, err
		}
	}
	return invitation(p), nil
}

func invitation(p access.Person) Invitation {
	return Invitation{ID: p.ID, Email: p.InviteEmail, Name: p.Name, Sent: p.InviteUntil.Add(-access.InviteTime), Until: *p.InviteUntil}
}

// Invitations are those to new teams that nobody accepted yet, also when they ran out.
func (s *Service) Invitations(ctx context.Context) ([]Invitation, error) {
	all, err := s.store.InvitedTeams(ctx)
	out := make([]Invitation, len(all))
	for i, p := range all {
		out[i] = invitation(p)
	}
	return out, err
}

// SendAgain sends a new link to the same address, for 7 more days.
func (s *Service) SendAgain(ctx context.Context, id core.ID) (Invitation, error) {
	p, err := s.Access.InviteTeamAgain(ctx, id, ready)
	if err != nil {
		return Invitation{}, err
	}
	return invitation(p), nil
}

// Withdraw takes an invitation back. The link stops working.
func (s *Service) Withdraw(ctx context.Context, id core.ID) error {
	return s.Access.WithdrawTeam(ctx, id)
}
