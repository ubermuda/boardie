package access

import (
	"context"
	"log/slog"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Boardie can email an invite. Whoever invites then never sees the link, so opening it shows
// that the address is theirs, and it needs no code. See ADR-024.

// keepInvites is how long the address of an invite stays after it ran out.
const keepInvites = 30 * 24 * time.Hour

// inviteAddress returns the address to send an invite to, or nothing without one.
func (s *Service) inviteAddress(email string) (string, error) {
	if email == "" {
		return "", nil
	}
	if s.mailer == nil {
		return "", core.Invalid("This install can’t send email. Make a link, and send it yourself.")
	}
	return CleanEmail(email)
}

// email sends the link of an invite. When that fails, it returns the link for whoever invites,
// and the address has to be confirmed after all, because then they know the link too.
func (s *Service) email(ctx context.Context, a core.Actor, p Person, code string) (Person, string, error) {
	by, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return p, "", err
	}
	// Anybody can call themselves anything, so strangers are told their confirmed address instead.
	who := by.Name
	if s.Teams {
		if who = by.Email; who == "" {
			who = "Somebody"
		}
	}
	e := core.Email{
		Subject: "You’re invited to Boardie",
		Text:    who + " wants to share boards with you on Boardie, a small and fast kanban board.",
		Button:  "See the invitation",
		Link:    s.inviteLink(code),
		Note:    "The link works once, for 7 days. If you don’t know who this is, you can ignore this email.",
	}
	if s.Teams {
		e.Other, e.OtherLink = "I don’t want to join", s.declineLink(code)
		switch _, err := s.store.PersonByEmail(ctx, p.InviteEmail); {
		case err == nil:
			// Only they are told. Whoever invites them isn't.
			e.Note = "You already sign in to Boardie with this address, and an address can be in one team only. To join this team too, use a different address there. The link works once, for 7 days."
		case core.KindOf(err) != core.KindNotFound:
			return p, "", err
		}
	}
	if s.send(ctx, a.OwnerID, p.InviteEmail, e) == nil {
		return p, "", nil
	}
	p.InviteEmail = ""
	return p, s.inviteLink(code), s.store.SetInvite(ctx, p.ID, hash(code), p.InviteUntil, "")
}

func (s *Service) declineLink(code string) string { return s.inviteLink(code) + "?no" }

// Mailbox is for counting emails: most mail servers deliver noor+boards@ to noor@, so any number
// of addresses can be one person.
func Mailbox(email string) string {
	at := strings.LastIndexByte(email, '@')
	if at < 0 {
		return sameAddress(email)
	}
	name, _, _ := strings.Cut(email[:at], "+")
	return sameAddress(name + email[at:])
}

// send sends an email that a team asked for, unless that was too many.
func (s *Service) send(ctx context.Context, team core.ID, email string, e core.Email) error {
	address := string(team) + " " + Mailbox(email)
	if s.mails.count(address, 1) > mostMails {
		return core.TooMany("Too many emails were sent to this address. Try again tomorrow.")
	}
	if s.mails.count(string(team), 1) > mostTeamsMails {
		return core.TooMany("Your team asked for too many emails. Try again tomorrow.")
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if err := s.mailer.Send(ctx, email, e); err != nil {
		s.mails.count(address, -1)
		s.mails.count(string(team), -1)
		slog.Error("sending an email failed", "error", err)
		return core.Unavailable("The email couldn’t be sent. Check the address, or try again later.")
	}
	return nil
}

// proven says whether somebody can only have the link from an email to this address.
func (p Person) proven(email string) bool {
	return p.InviteEmail != "" && sameAddress(p.InviteEmail) == sameAddress(email)
}

// Decline is for whoever has the link of an invite, and doesn't want it.
func (s *Service) Decline(ctx context.Context, code string) error {
	p, _, err := s.Invited(ctx, code)
	if err != nil {
		return err
	}
	if !p.Invited() {
		return core.Conflict("You already use this Boardie. Its owner can remove you.")
	}
	return s.withdraw(ctx, p)
}

// withdraw ends an invite that nobody used, and leaves nothing of it.
func (s *Service) withdraw(ctx context.Context, p Person) error {
	a := p.Actor()
	ctx = core.WithActor(ctx, a) // whoever has the link isn't signed in
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, p.OwnerID); err != nil {
			return err
		}
		if !p.Owner() {
			p, err := s.store.Person(ctx, p.ID)
			if err != nil {
				return err
			}
			if !p.Invited() {
				return core.Conflict("They already came in.")
			}
			return s.remove(ctx, a, p)
		}
		if err := s.store.DeleteInvited(ctx, p.ID); err != nil {
			return err
		}
		return s.tell(ctx, a, "person.removed", core.Gone("person", p.ID))
	})
}

// Below is for whoever runs a server with several teams, and not for the people on it.

// InviteTeam makes a new team for whoever has an address, with an invite that email makes the
// email for. When that can't be sent, there is no team either.
func (s *Service) InviteTeam(ctx context.Context, address string, email func(p Person, link, no string) core.Email) (Person, error) {
	address, err := s.inviteAddress(address)
	if err != nil {
		return Person{}, err
	}
	p, code, err := s.addTeam(ctx, "", address)
	if err != nil {
		return p, err
	}
	if err := s.sendTeam(ctx, p, code, email); err != nil {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if err := s.withdraw(ctx, p); err != nil {
			slog.Error("taking back an invite that wasn't sent failed", "error", err)
		}
		return p, err
	}
	return p, nil
}

func (s *Service) sendTeam(ctx context.Context, p Person, code string, email func(p Person, link, no string) core.Email) error {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if err := s.mailer.Send(ctx, p.InviteEmail, email(p, s.inviteLink(code), s.declineLink(code))); err != nil {
		slog.Error("sending an invite failed", "error", err)
		return core.Unavailable("The email couldn’t be sent. Check the address, or try again later.")
	}
	return nil
}

// InviteTeamAgain sends a new link to the same address. The one before stops working.
func (s *Service) InviteTeamAgain(ctx context.Context, id core.ID, email func(p Person, link, no string) core.Email) (p Person, err error) {
	code, until := newInvite(), core.Now().Add(InviteTime)
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, id); err != nil {
			return err
		}
		if p, err = s.invitedTeam(ctx, id); err != nil {
			return err
		}
		if p.InviteEmail == "" || s.mailer == nil {
			return core.Invalid("This invite wasn’t sent by email.")
		}
		if p.InviteUntil.Before(core.Now()) {
			if err := s.Door.Take(ctx); err != nil {
				return err
			}
		}
		p.InviteUntil = &until
		return s.store.SetInvite(ctx, id, hash(code), &until, p.InviteEmail)
	})
	if err != nil {
		return p, err
	}
	return p, s.sendTeam(ctx, p, code, email)
}

// WithdrawTeam takes back the invite of a new team, while nobody came in.
func (s *Service) WithdrawTeam(ctx context.Context, id core.ID) error {
	p, err := s.invitedTeam(ctx, id)
	if err != nil {
		return err
	}
	return s.withdraw(ctx, p)
}

func (s *Service) invitedTeam(ctx context.Context, id core.ID) (Person, error) {
	p, err := s.store.Person(ctx, id)
	if err == nil && (!p.Owner() || !p.Invited() || p.CanSignIn()) {
		err = core.NotFound("That invite doesn’t exist.")
	}
	return p, err
}

// Uses says whether somebody signs in with this address, on any team.
func (s *Service) Uses(ctx context.Context, email string) (bool, error) {
	_, err := s.store.PersonByEmail(ctx, email)
	if core.KindOf(err) == core.KindNotFound {
		return false, nil
	}
	return err == nil, err
}

// Tidy forgets the addresses of invites that ran out a while ago, and teams that nobody came to.
func (s *Service) Tidy(ctx context.Context) error {
	return s.store.ForgetInvites(ctx, core.Now().Add(-keepInvites))
}
