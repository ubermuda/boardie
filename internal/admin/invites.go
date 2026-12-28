package admin

import (
	"context"
	"errors"
	"net/http"
	"strconv"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
)

// The waiting list, and invitations to new teams.

// mostAtOnce is how many of those who wait can be invited with one press, because each email is
// sent before the page answers.
const mostAtOnce = 50

// mostFailed is how many emails can fail before the rest isn't tried.
const mostFailed = 3

type invites struct {
	Waiting             []beta.Waiting
	Wait, More, Next    int
	Sent                []beta.Invitation
	ByPeople            int    // how many more were sent by people who are in
	Address             string // that couldn't be invited, to correct it
	Several, MostAtOnce int
}

func (s *Server) invites(r *http.Request, seats beta.Seats) (v invites, err error) {
	if v.Waiting, err = s.app.Beta.Waiting(r.Context()); err != nil {
		return v, err
	}
	if v.Sent, err = s.app.Beta.Invitations(r.Context()); err != nil {
		return v, err
	}
	v.ByPeople = seats.Invited
	for _, i := range v.Sent {
		if !ended(i.Until) {
			v.ByPeople--
		}
	}
	v.ByPeople = max(0, v.ByPeople)
	v.Wait = len(v.Waiting)
	v.MostAtOnce = min(v.Wait, seats.Left(), mostAtOnce)
	v.Several = min(v.MostAtOnce, 5)
	var show int
	show, v.More, v.Next = part(r, v.Wait)
	v.Waiting = v.Waiting[:show]
	v.Address = r.PostFormValue("email")
	return v, nil
}

func (s *Server) inviteWaiting(r *http.Request) error {
	_, err := s.app.Beta.InviteWaiting(r.Context(), core.ID(r.PathValue("id")))
	return err
}

func (s *Server) removeWaiting(r *http.Request) error {
	return s.app.Beta.RemoveWaiting(r.Context(), core.ID(r.PathValue("id")).Clean())
}

// inviteFirst invites those who wait the longest. An address that doesn't work must not hold up
// everybody behind it, so it goes on after a problem.
func (s *Server) inviteFirst(r *http.Request) error {
	n, err := strconv.Atoi(r.PostFormValue("many"))
	if err != nil || n < 1 || n > mostAtOnce {
		return core.Invalid("Enter how many people to invite, from 1 to %d.", mostAtOnce)
	}
	all, err := s.app.Beta.Waiting(r.Context())
	if err != nil {
		return err
	}
	n = min(n, len(all))
	var sent, failed int
	var last error
	for _, w := range all[:n] {
		if _, err := s.app.Beta.InviteWaiting(r.Context(), w.ID); err == nil {
			sent++
			continue
		} else if last = err; core.KindOf(err) == 0 {
			return err
		}
		if failed++; failed == mostFailed {
			break
		}
	}
	if last != nil {
		return core.Conflict("%d of %d were invited. The last problem was: %s", sent, n, message(last))
	}
	return nil
}

func (s *Server) inviteAddress(r *http.Request) error {
	_, err := s.app.Beta.InviteAddress(r.Context(), r.PostFormValue("email"))
	return err
}

func (s *Server) sendAgain(r *http.Request) error {
	_, err := s.app.Beta.SendAgain(r.Context(), core.ID(r.PathValue("id")).Clean())
	if core.KindOf(err) == core.KindUnavailable {
		return core.Unavailable("The email couldn’t be sent, and the link from before stopped working. Send it again later.")
	}
	return err
}

func (s *Server) withdraw(r *http.Request) error {
	return s.app.Beta.Withdraw(r.Context(), core.ID(r.PathValue("id")).Clean())
}

func message(err error) string {
	var known *core.Error
	if errors.As(err, &known) {
		return known.Message
	}
	return err.Error()
}

// accepted has the newest version of the terms that each person agreed to.
func (s *Server) accepted(ctx context.Context) (map[core.ID]access.Accepted, error) {
	all, err := s.app.Access.AcceptedTerms(ctx)
	out := map[core.ID]access.Accepted{}
	for _, a := range all {
		out[a.Person] = a // the oldest come first
	}
	return out, err
}
