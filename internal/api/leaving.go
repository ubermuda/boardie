package api

import (
	"context"
	"log/slog"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"
	"github.com/go-chi/httprate"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/export"
)

const exportPath = Prefix + "/me/export"

// Leaving is what deleting your account does.
type Leaving struct {
	Deleted []string `json:"deleted" doc:"Names of the boards that nobody else is on. They are deleted"`
	Passed  []Passed `json:"passed" doc:"Boards that only you are an admin of. Somebody else on them becomes one"`
	Stay    int      `json:"stay" doc:"How many other boards you are on. They stay as they are, without you"`
	Invited []string `json:"invited" doc:"Those who haven't come in yet, and whose link stops working"`
}

type Passed struct {
	ID    core.ID `json:"id" doc:"Of the board"`
	Board string  `json:"board"`
	To    []Heir  `json:"to" doc:"Who can become an admin. It is the first one, unless you choose another"`
}

type Heir struct {
	ID   core.ID `json:"id"`
	Name string  `json:"name"`
}

func (s *Server) leavingRoutes(api huma.API) {
	tries := httprate.NewRateLimiter(10, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	get := whilePaused(operation("GET", "/me/export", "export-my-data", inPeople, "Download your data", "A zip with everything you can see: each board you are on, archived ones too, as JSON and as text, with all files, and what Boardie knows about you. Only for people, and one at a time. It also works while their team is paused."))
	get.Responses = map[string]*huma.Response{"200": {Description: "The zip", Content: map[string]*huma.MediaType{"application/zip": {}}}}
	huma.Register(api, get, func(ctx context.Context, _ *none) (*huma.StreamResponse, error) {
		if err := person(ctx); err != nil {
			return nil, answer(err)
		}
		a, err := s.account(ctx)
		if err != nil {
			return nil, answer(err)
		}
		leave, err := s.exports.Enter(ctx, string(a.ID), 1)
		if err != nil {
			return nil, answer(err)
		}
		return &huma.StreamResponse{Body: func(hc huma.Context) {
			defer leave()
			r, w := humachi.Unwrap(hc)
			h := w.Header()
			h.Set("Content-Type", "application/zip")
			h.Set("Content-Disposition", `attachment; filename="boardie-`+a.ExportedAt.Format("2006-01-02")+`.zip"`)
			err := export.Write(r.Context(), &moves{w, http.NewResponseController(w)}, s.Boards, s.Attachments, a, visitor(ctx).Still)
			if err == nil {
				return
			}
			if r.Context().Err() == nil { // they didn’t stop it themselves
				slog.Warn("a download of somebody’s data ended early", "error", err)
			}
			// So that the browser says that it failed, and doesn't keep half of it.
			panic(http.ErrAbortHandler)
		}}, nil
	})
	add(api, operation("GET", "/me/leaving", "preview-delete-me", inPeople, "See what deleting your account does", "Changes nothing. The owner can't delete their account, unless several teams use the server."),
		func(ctx context.Context, _ *none) (Leaving, error) {
			v, err := s.Access.Leaving(ctx)
			out := Leaving{Deleted: []string{}, Passed: []Passed{}, Stay: v.Stay, Invited: []string{}}
			for _, b := range v.Deleted {
				out.Deleted = append(out.Deleted, b.Name)
			}
			for _, f := range v.Passed {
				p := Passed{ID: f.Board.ID, Board: f.Board.Name}
				for _, m := range f.Next {
					p.To = append(p.To, Heir{m.ID, m.Name})
				}
				out.Passed = append(out.Passed, p)
			}
			for _, p := range v.Invited {
				out.Invited = append(out.Invited, p.Name)
			}
			return out, err
		})
	do(api, s.slow(operation("POST", "/me/delete", "delete-me", inPeople, "Delete your account", "For good, and at once: your email address, password, picture, agents and scripts, and the boards that nobody else is on. What you wrote on the boards of others stays. When nobody else is on your team, everything goes. Only for people."), tries),
		func(ctx context.Context, in *struct {
			Body struct {
				Password string              `json:"password,omitempty" maxLength:"1000" doc:"Needed when you have one"`
				Forget   bool                `json:"forgetName,omitempty" doc:"Also replace your name next to what stays"`
				Admins   map[core.ID]core.ID `json:"admins,omitempty" doc:"Who becomes the admin of a board that only you are an admin of: the ID of the board, and that of the person"`
			}
		}) error {
			if err := s.Access.DeleteMe(ctx, in.Body.Password, in.Body.Forget, in.Body.Admins); err != nil {
				return err
			}
			return s.signOut(ctx)
		})
}

// account is what Boardie knows about the visitor.
func (s *Server) account(ctx context.Context) (a export.Account, err error) {
	p := visitor(ctx).Person
	a = export.Account{
		ExportedAt: core.Now(), From: s.Config.URL, ID: p.ID, Name: p.Name, Color: p.Color, Email: p.Email, Password: p.PasswordHash != "", OIDC: p.OIDCIssuer,
		Owner: p.Owner(), CreatedAt: p.CreatedAt, LastActiveAt: p.LastActiveAt, Invited: []export.Invited{},
	}
	if a.Agents, err = s.Access.Agents(ctx); err != nil {
		return a, err
	}
	terms, err := s.Access.TermsOf(ctx, p.ID)
	if err != nil {
		return a, err
	}
	for _, t := range terms {
		a.Terms = append(a.Terms, export.Agreed{Version: t.Version, At: t.At})
	}
	all, err := s.Access.People(ctx, p.OwnerID)
	if err != nil {
		return a, err
	}
	for _, x := range all {
		if x.By(p.ID) {
			a.Invited = append(a.Invited, export.Invited{Name: x.Name, InvitedAt: x.CreatedAt})
		}
	}
	if p.Picture != "" {
		if a.Picture, err = s.Access.Picture(ctx, p.OwnerID, p.ID); core.KindOf(err) == core.KindNotFound {
			err = nil
		}
	}
	return a, err
}

// moves lets a long answer take as long as it needs, while somebody reads it.
type moves struct {
	http.ResponseWriter
	c *http.ResponseController
}

func (m *moves) Write(b []byte) (int, error) {
	m.c.SetWriteDeadline(time.Now().Add(answerTime))
	return m.ResponseWriter.Write(b)
}
