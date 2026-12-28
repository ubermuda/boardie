package access

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// With several teams, an email address counts only once whoever adds it has typed the code that
// was sent there. Otherwise anybody could take the address of somebody else, who then couldn't
// use it any more. See ADR-022.

// ErrEmailed says that nothing is wrong, but that nothing was saved either: a code was sent to
// the address, and the same has to be asked again with it.
var ErrEmailed = errors.New("a code was sent to the email address")

const (
	codeTime = 30 * time.Minute // a code works at least this long, and at most twice as long
	perDay   = 24 * time.Hour

	// Counted for each team, so that nobody can stop another team from using an address.
	mostCodes      = 10 // wrong ones a day for one address
	mostMails      = 5  // a day to one address
	mostTeamsMails = 50 // a day
)

var errNoCode = errors.New("no code yet")

// confirmed returns an error unless the address doesn't need a code, or this is the right one.
func (s *Service) confirmed(ctx context.Context, p Person, email, code string) error {
	if !s.Teams {
		return nil
	}
	code = strings.Join(strings.Fields(code), "")
	if code == "" {
		return errNoCode
	}
	k := string(p.OwnerID) + " " + email
	if s.wrongCodes.count(k, 1) > mostCodes {
		return core.TooMany("Too many wrong codes for this address. Try again tomorrow.")
	}
	for ago := range int64(2) {
		right, err := s.code(ctx, p.ID, email, ago)
		if err != nil {
			return err
		}
		if hmac.Equal([]byte(code), []byte(right)) {
			s.wrongCodes.count(k, -1)
			return nil
		}
	}
	return core.Invalid("That code isn’t right, or it is too old. Check the last email, or send it again.")
}

// code is made from who it is for and the time, so there is nothing to keep, and every server on
// the same database knows it. ago is how many times codeTime has passed since it was new.
func (s *Service) code(ctx context.Context, person core.ID, email string, ago int64) (string, error) {
	secret, err := s.Secret(ctx, "email-codes")
	if err != nil {
		return "", err
	}
	h := hmac.New(sha256.New, secret)
	fmt.Fprintf(h, "%s\n%s\n%d", person, strings.ToLower(email), time.Now().Unix()/int64(codeTime/time.Second)-ago)
	return fmt.Sprintf("%06d", binary.BigEndian.Uint64(h.Sum(nil))%1_000_000), nil
}

// sendCode returns ErrEmailed when it worked. It does so too for an address that somebody already
// has: only the email there says that.
func (s *Service) sendCode(ctx context.Context, p Person, email string) error {
	if s.mailer == nil {
		return core.Invalid("This install can’t send email, which is needed to add an address.")
	}
	team, address := string(p.OwnerID), string(p.OwnerID)+" "+email
	if s.mails.count(address, 1) > mostMails {
		return core.TooMany("Too many emails were sent to this address. Try again tomorrow.")
	}
	if s.mails.count(team, 1) > mostTeamsMails {
		return core.TooMany("Your team asked for too many emails. Try again tomorrow.")
	}
	code, err := s.code(ctx, p.ID, email, 0)
	if err != nil {
		return err
	}
	// Nothing that somebody typed is in here, or anybody could write to others through this.
	e := core.Email{
		Subject: "Confirm your email address",
		Text:    "Type this code on the page where you asked for it:",
		Code:    code,
		Note:    "It works for 30 minutes. Don’t give it to anybody. If you didn’t ask for it, you can ignore this email.",
	}
	_, err = s.store.PersonByEmail(ctx, email)
	switch {
	case err == nil:
		e = core.Email{
			Subject: "You already use this address",
			Text:    "Somebody asked to add this email address, but you already sign in with it.",
			Button:  "Sign in",
			Link:    s.baseURL + "/sign-in",
			Note:    "An address can be in one team only. To join another one, use a different address. If this wasn’t you, you can ignore this email.",
		}
	case core.KindOf(err) != core.KindNotFound:
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if err := s.mailer.Send(ctx, email, e); err != nil {
		s.mails.count(address, -1)
		s.mails.count(team, -1)
		slog.Error("sending the code for an email address failed", "error", err)
		return core.Unavailable("The email couldn’t be sent. Check the address, or try again later.")
	}
	return ErrEmailed
}
