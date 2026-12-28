package api

import (
	"context"
	"mime/multipart"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"
	"github.com/go-chi/httprate"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

const (
	inPeople  = "People"
	inSharing = "Sharing"
)

// Somebody is a person as the others see them, with more for the owner.
type Somebody struct {
	core.PersonRef
	Owner        bool       `json:"owner" doc:"This Boardie is theirs"`
	Invited      bool       `json:"invited,omitempty" doc:"They have a link, and haven't come in yet"`
	InvitedByYou bool       `json:"invitedByYou,omitempty" doc:"You invited them. Only where everybody has a number of invites"`
	InviteUntil  *time.Time `json:"inviteUntil,omitempty" doc:"How long their link works. Only for the owner, and whoever invited them"`
	Email        string     `json:"email,omitempty" doc:"What they sign in with, or where their invite was sent. Only for the owner, and whoever invited them until they come in"`
	CanSignIn    *bool      `json:"canSignIn,omitempty" doc:"False when they only get in on the local network. Only for the owner"`
	LockedOut    bool       `json:"lockedOut,omitempty" doc:"They have no password, and signed in with an OpenID Connect provider that isn't set up any more. A new link lets them choose a password. Only for the owner"`
	Trusted      bool       `json:"trusted,omitempty" doc:"They can't sign in yet, and one of their browsers may add an email and password. The others have to ask. Only for the owner"`
	LastActiveAt *time.Time `json:"lastActiveAt,omitempty" doc:"Only for the owner"`
	OnlyAdminOf  int        `json:"onlyAdminOf,omitempty" doc:"How many boards would go to the owner if they were removed. Only for the owner"`
}

func (s *Server) somebody(ctx context.Context, p access.Person) (v Somebody, err error) {
	v = Somebody{PersonRef: p.PersonRef, Owner: p.Owner(), Invited: p.Invited()}
	v.InvitedByYou = s.Config.BetaInvitesEach > 0 && p.By(visitor(ctx).Actor.PersonID)
	if owner(ctx) != nil {
		if v.InvitedByYou {
			v.InviteUntil, v.Email = p.InviteUntil, p.InviteEmail
		}
		return v, nil
	}
	can := p.CanSignIn()
	v.InviteUntil, v.Email, v.CanSignIn, v.LastActiveAt = p.InviteUntil, p.Email, &can, p.LastActiveAt
	if v.Invited {
		v.Email = p.InviteEmail
	}
	v.LockedOut = s.Access.LockedOut(p)
	if !v.Owner {
		v.OnlyAdminOf, err = s.Boards.ManagedAlone(ctx, p.ID)
	}
	return v, err
}

// Ask is a browser that wants to add an email and password as the person it picked.
type Ask struct {
	ID      core.ID        `json:"id"`
	Person  core.PersonRef `json:"person"`
	Browser string         `json:"browser" doc:"What it says it is, such as Firefox on Windows"`
	At      time.Time      `json:"at"`
}

func (s *Server) asks(ctx context.Context) ([]Ask, error) {
	all, err := s.Access.Asks(ctx)
	out := []Ask{}
	for _, b := range all {
		p, err := s.Access.Person(ctx, b.Person)
		if err != nil {
			return nil, err
		}
		out = append(out, Ask{ID: b.ID, Person: p.PersonRef, Browser: b.Name, At: b.At})
	}
	return out, err
}

// Invite is a link for one person.
type Invite struct {
	Person Somebody `json:"person"`
	URL    string   `json:"url,omitempty" doc:"Shown only this once. It works for 7 days, and stops working when they come in. Left out when it was emailed to them. If you gave an address and get a link, the email couldn’t be sent"`
}

func (s *Server) invite(ctx context.Context, p access.Person, link string, err error) (v Invite, _ error) {
	if err != nil {
		return v, err
	}
	v.URL = link
	v.Person, err = s.somebody(ctx, p)
	return v, err
}

type ByCode struct {
	Code string `path:"code" maxLength:"100"`
}

// mayPick refuses visits from where people have to sign in.
func (s *Server) mayPick(ctx context.Context) error {
	ok, err := s.trusts(ctx, visitor(ctx))
	if err == nil && !ok {
		err = core.Unauthorized("You have to sign in from here.")
	}
	return err
}

func (s *Server) peopleRoutes(api huma.API) {
	open := func(op huma.Operation) huma.Operation {
		op.Metadata = public
		op.Security = []map[string][]string{}
		return op
	}
	tries := httprate.NewRateLimiter(10, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	slow := func(op huma.Operation) huma.Operation { return s.slow(op, tries) }

	do(api, slow(open(operation("POST", "/people/{id}/pick", "pick-person", inSession, "Say who you are", "On the local network, when people don't have to sign in there. Starts a browser session. Whoever has a password has to enter it."))),
		func(ctx context.Context, in *struct {
			ByID
			Body *struct {
				Password string `json:"password,omitempty" maxLength:"1000"`
			}
		}) error {
			if err := s.mayPick(ctx); err != nil {
				return err
			}
			password := ""
			if in.Body != nil {
				password = in.Body.Password
			}
			p, err := s.Access.Pick(ctx, in.ID, password)
			if err != nil {
				return err
			}
			return s.begin(ctx, p, s.Access.Picked)
		})
	do(api, slow(open(operation("POST", "/people", "add-yourself", inSession, "Add yourself", "On the local network, when people don't have to sign in there. Starts a browser session."))),
		func(ctx context.Context, in *struct{ Body access.Face }) error {
			if err := s.mayPick(ctx); err != nil {
				return err
			}
			p, err := s.Access.AddMyself(ctx, in.Body)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})

	add(api, operation("GET", "/people", "list-people", inPeople, "List everyone who uses this Boardie", "The owner first. Boards can be shared with any of them, also before they come in with their invite."),
		func(ctx context.Context, _ *none) ([]Somebody, error) {
			all, err := s.Access.People(ctx, visitor(ctx).Actor.OwnerID)
			if err != nil {
				return nil, err
			}
			trusted, err := s.Access.TrustedPeople(ctx)
			out := make([]Somebody, len(all))
			for i, p := range all {
				if err == nil {
					out[i], err = s.somebody(ctx, p)
					out[i].Trusted = out[i].CanSignIn != nil && !p.CanSignIn() && trusted[p.ID]
				}
			}
			return out, err
		})
	add(api, operation("GET", "/people/asks", "list-asks", inPeople, "List who asks to be trusted", "Browsers that only picked a name, and want to add an email and password as that person. Only for the owner, in a browser that is trusted itself."),
		func(ctx context.Context, _ *none) ([]Ask, error) {
			if err := owner(ctx); err != nil {
				return nil, err
			}
			return s.asks(ctx)
		})
	do(api, operation("POST", "/people/asks/{id}", "answer-ask", inPeople, "Trust a browser, or not", "Whoever uses it can then add an email and password as the person they picked. Only for the owner, in a browser that is trusted itself."),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Allow bool `json:"allow"`
			}
		}) error {
			if err := owner(ctx); err != nil {
				return err
			}
			return s.Access.Answer(ctx, in.ID, in.Body.Allow)
		})
	add(api, operation("PATCH", "/me", "update-me", inPeople, "Change your name, color, or messages", "What is left out stays as it is. Your past changes and comments get the new name too."),
		func(ctx context.Context, in *struct {
			Body struct {
				Name  *string `json:"name,omitempty" maxLength:"200"`
				Color *string `json:"color,omitempty" enum:"blue,rose,green,violet,teal,orange,amber,lime"`
				Recap *bool   `json:"recap,omitempty" doc:"Show a message in the web app about what changed while you were away"`
			}
		}) (core.PersonRef, error) {
			if err := person(ctx); err != nil {
				return core.PersonRef{}, err
			}
			p, err := s.Access.ChangeMe(s.withBrowser(ctx), in.Body.Name, in.Body.Color, in.Body.Recap)
			return p.PersonRef, err
		})
	picture := operation("PUT", "/me/picture", "set-my-picture", inPeople, "Use a picture instead of the color", "Sent as a form, with the file in it. Boardie keeps a small square version.")
	picture.MaxBodyBytes = 20 << 20
	add(api, picture, func(ctx context.Context, in *struct {
		RawBody huma.MultipartFormFiles[struct {
			File huma.FormFile `form:"file" required:"true"`
		}]
	}) (core.PersonRef, error) {
		defer in.RawBody.Form.RemoveAll()
		var f multipart.File = in.RawBody.Data().File
		defer f.Close()
		if err := person(ctx); err != nil {
			return core.PersonRef{}, err
		}
		small, err := s.Attachments.Square(ctx, f)
		if err != nil {
			return core.PersonRef{}, err
		}
		p, err := s.Access.SetPicture(ctx, small)
		return p.PersonRef, err
	})
	add(api, operation("POST", "/me/picture/gravatar", "use-my-gravatar", inPeople, "Use your Gravatar", "The server gets the picture from Gravatar once, with a hash of the email address, and keeps a small square version. Do it again to get a newer one."),
		func(ctx context.Context, in *struct {
			Body struct {
				Email string `json:"email,omitempty" maxLength:"254" doc:"The address you use at Gravatar. It isn't kept. Without it, the one you sign in with is used."`
			}
		}) (core.PersonRef, error) {
			if err := person(ctx); err != nil {
				return core.PersonRef{}, err
			}
			email := in.Body.Email
			if email == "" {
				p, err := s.Access.Person(ctx, visitor(ctx).Actor.PersonID)
				if err != nil {
					return core.PersonRef{}, err
				}
				email = p.Email
			}
			email, err := access.CleanEmail(email)
			if err != nil {
				return core.PersonRef{}, err
			}
			f, err := s.Gravatar.Picture(ctx, email)
			if err != nil {
				return core.PersonRef{}, err
			}
			small, err := s.Attachments.Square(ctx, f)
			if err != nil {
				return core.PersonRef{}, err
			}
			p, err := s.Access.SetPicture(ctx, small)
			return p.PersonRef, err
		})
	add(api, operation("DELETE", "/me/picture", "remove-my-picture", inPeople, "Go back to the color", ""),
		func(ctx context.Context, _ *none) (core.PersonRef, error) {
			p, err := s.Access.SetPicture(ctx, nil)
			return p.PersonRef, err
		})
	show := open(operation("GET", "/people/{id}/picture/{version}", "get-picture", inPeople, "Get somebody's picture", "The version is what their picture field says. On the local network, it works before anyone is picked too."))
	show.Responses = map[string]*huma.Response{"200": {Description: "The picture", Content: map[string]*huma.MediaType{"image/jpeg": {}}}}
	huma.Register(api, show, func(ctx context.Context, in *struct {
		ByID
		Version string `path:"version" maxLength:"100"`
	}) (*huma.StreamResponse, error) {
		whose := visitor(ctx).Actor.OwnerID
		if whose == "" {
			if err := s.mayPick(ctx); err != nil {
				return nil, answer(err)
			}
			a, err := s.Access.Account(ctx)
			if err != nil {
				return nil, answer(err)
			}
			whose = a.OwnerID
		}
		b, err := s.Access.Picture(ctx, whose, in.ID)
		if err != nil {
			return nil, answer(err)
		}
		return &huma.StreamResponse{Body: func(ctx huma.Context) {
			_, w := humachi.Unwrap(ctx)
			w.Header().Set("Content-Type", "image/jpeg")
			w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
			w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
			w.Write(b)
		}}, nil
	})
	do(api, operation("DELETE", "/people/{id}", "remove-person", inPeople, "Remove somebody", "Only for the owner, or for whoever invited them while they haven't come in yet. They and their agents and scripts lose access right away. Their comments and changes stay, under the same name. Boards that only they were an admin of go to the owner."),
		func(ctx context.Context, in *ByID) error {
			if err := person(ctx); err != nil {
				return err
			}
			return s.Access.Remove(ctx, in.ID)
		})

	add(api, operation("POST", "/invites", "invite", inPeople, "Invite somebody", "Only for the owner, unless everybody has invites. Answers with a link for you to send, or emails it to them when you give their address."),
		func(ctx context.Context, in *struct {
			Body struct {
				Name  string `json:"name" maxLength:"200" doc:"They can still change it"`
				Email string `json:"email,omitempty" maxLength:"254" doc:"Where to send the link. Only when the server can send email"`
			}
		}) (Invite, error) {
			p, link, err := s.Access.Invite(ctx, in.Body.Name, in.Body.Email)
			return s.invite(ctx, p, link, err)
		})
	add(api, operation("POST", "/people/{id}/invite", "invite-again", inPeople, "Make a new link for somebody", "For somebody who can't sign in. Only for the owner, or for whoever invited them while they haven't come in yet. The link they had stops working."),
		func(ctx context.Context, in *struct {
			ByID
			Body *struct {
				Email string `json:"email,omitempty" maxLength:"254" doc:"Where to send the link. Without it, the answer has the link"`
			}
		}) (Invite, error) {
			email := ""
			if in.Body != nil {
				email = in.Body.Email
			}
			p, link, err := s.Access.InviteAgain(ctx, in.ID, email)
			return s.invite(ctx, p, link, err)
		})
	type invited struct {
		Name  string `json:"name"`
		Color string `json:"color"`
		Email string `json:"email,omitempty" doc:"Where the link was sent. It needs no code there"`
		By    string `json:"by,omitempty" doc:"Whose Boardie it is. Left out when it will be their own"`
		Full  bool   `json:"full,omitempty" doc:"Nobody else can come in now, because there are no spots left. The link still works, for when there is one"`
		// NeedsPassword is false where people pick who they are.
		NeedsPassword bool `json:"needsPassword" doc:"They have to choose an email and password. Not on a local network where nobody signs in"`
	}
	add(api, slow(open(operation("GET", "/invites/{code}", "get-invite", inSession, "See who an invite is for", "Doesn't use it up."))),
		func(ctx context.Context, in *ByCode) (invited, error) {
			p, by, err := s.Access.Invited(ctx, in.Code)
			if err != nil {
				return invited{}, err
			}
			if p.Owner() {
				by.Name = ""
			}
			trusted, err := s.trusts(ctx, visitor(ctx))
			if err != nil {
				return invited{}, err
			}
			full, err := s.Access.Full(ctx, p)
			return invited{Name: p.Name, Color: p.Color, Email: p.InviteEmail, By: by.Name, Full: full, NeedsPassword: access.NeedsPassword(p, trusted)}, err
		})
	add(api, slow(open(operation("POST", "/invites/{code}/join", "join", inSession, "Come in with an invite", "The link stops working. Starts a browser session, unless the email address has to be confirmed first."))),
		func(ctx context.Context, in *struct {
			ByCode
			Body struct {
				Name     string `json:"name,omitempty" maxLength:"200"`
				Color    string `json:"color,omitempty" enum:"blue,rose,green,violet,teal,orange,amber,lime"`
				Email    string `json:"email,omitempty" maxLength:"254" doc:"Not needed when needsPassword is false, and neither is the password"`
				Password string `json:"password,omitempty" maxLength:"1000"`
				EmailCode
				Terms string `json:"terms,omitempty" maxLength:"100" doc:"The version of the terms they agree to, as the session says. Needed when it has one"`
			}
		}) (confirming, error) {
			trusted, err := s.trusts(ctx, visitor(ctx))
			if err != nil {
				return confirming{}, err
			}
			p, err := s.Access.Join(ctx, in.Code, access.Joining{Face: access.Face{Name: in.Body.Name, Color: in.Body.Color}, Email: in.Body.Email, Password: in.Body.Password, EmailCode: in.Body.Code, Terms: in.Body.Terms, Trusted: trusted})
			return s.startConfirmed(ctx, p, err)
		})

	do(api, slow(open(operation("DELETE", "/invites/{code}", "decline-invite", inSession, "Say no to an invite", "The link stops working, and nothing about it is kept."))),
		func(ctx context.Context, in *ByCode) error { return s.Access.Decline(ctx, in.Code) })
	do(api, operation("POST", "/me/terms", "accept-terms", inSession, "Agree to the terms", "Only on a server that has terms, when they changed after you came in."),
		func(ctx context.Context, in *struct {
			Body struct {
				Version string `json:"version" maxLength:"100" doc:"The one you agree to, as the session says"`
			}
		}) error {
			if err := person(ctx); err != nil {
				return err
			}
			return s.Access.AcceptTerms(ctx, in.Body.Version)
		})

	type OnBoard struct {
		ByBoard
		Person core.ID `path:"person" format:"uuid"`
	}
	add(api, operation("PUT", "/boards/{id}/people/{person}", "share-board", inSharing, "Share a board with somebody, or change what they can do there", "Only for admins of the board. Agents and scripts can't share."),
		func(ctx context.Context, in *struct {
			OnBoard
			Body struct {
				Role core.Role `json:"role" enum:"read,write,admin" doc:"read: see everything. write: also add, change, and delete cards and lists. admin: also share, rename, archive, and delete the board"`
			}
		}) (boards.Member, error) {
			return s.Boards.SetPerson(ctx, in.ID, in.Person, in.Body.Role)
		})
	do(api, operation("DELETE", "/boards/{id}/people/{person}", "unshare-board", inSharing, "Remove somebody from a board", "Only for admins of the board, or to leave it yourself. A board always keeps an admin."),
		func(ctx context.Context, in *OnBoard) error {
			return s.Boards.RemovePerson(ctx, in.ID, in.Person)
		})
}
