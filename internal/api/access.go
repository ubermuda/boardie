package api

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"
	"github.com/go-chi/httprate"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/updates"
)

// Session is what the web app needs to know before anything else.
type Session struct {
	Teams       bool   `json:"teams,omitempty" doc:"Several teams use this server, and nobody sees anything of another one. Its own settings can't be changed here"`
	InvitesEach int    `json:"invitesEach,omitempty" doc:"How many people everybody on a team can invite to it. Left out when only the owner can, without a limit"`
	BoardPeople int    `json:"boardPeople,omitempty" doc:"How many people can be on one board. Left out when there is no limit"`
	State       string `json:"state" enum:"setup,signed-out,who,open" doc:"setup: nobody uses this install yet. who: people here can pick who they are, without signing in. open: the boards can be used."`
	Person      *Me    `json:"person,omitempty" doc:"Who you are, or whose agent or script"`
	People      []Who  `json:"people,omitempty" doc:"With who: those to pick from"`
	Picks       bool   `json:"picks,omitempty" doc:"People can pick who they are here, without signing in"`
	ReadOnly    bool   `json:"readOnly,omitempty" doc:"This agent or script can see everything on the boards, and change nothing"`
	Version     string `json:"version" doc:"Such as 1.2.3, or 1.2.3+4 with 4 changes after that release. dev when that isn’t known."`
	Released    bool   `json:"released" doc:"False when somebody built this version themselves"`
	Commit      string `json:"commit,omitempty" doc:"The full hash of the commit it was built from, when that is known. Only when the boards can be used."`
	OIDCName    string `json:"oidcName,omitempty" doc:"Name of the OpenID Connect provider, when one is set up"`
	OIDCLinked  bool   `json:"oidcLinked,omitempty" doc:"Somebody linked that provider, so it can be used to sign in"`
	CanEmail    bool   `json:"canEmail" doc:"Password resets and invites can be sent by email"`
	MaxUploadMB int64  `json:"maxUploadMb"`
	// AskLocal is true until the owner has chosen what happens locally.
	AskLocal bool `json:"askLocal,omitempty" doc:"The local network setting has not been chosen yet"`
	// HadBoards tells an install from before there were people from one that was just set up.
	HadBoards bool `json:"hadBoards,omitempty" doc:"The owner hasn’t said their name yet, and has boards from before that was asked"`
	// CanSkip is true when setup can go without an account.
	CanSkip bool `json:"canSkip,omitempty" doc:"Setup can go without an account from here, because this visit counts as local"`
	// NotLocal never gives access. It only explains why CanSkip is false.
	NotLocal   string `json:"notLocal,omitempty" enum:"outside,proxy,hidden,address" doc:"During setup: why this visit doesn't count as local"`
	NoPassword bool   `json:"noPassword,omitempty" doc:"Nobody here has an email and password"`
	// Known is somebody without a way to sign in, where everybody has to.
	Known *Me      `json:"known,omitempty" doc:"Who this browser remembers, when they have to add an email and password to get in"`
	Asks  []string `json:"asks,omitempty" doc:"Names of those who ask the owner to be trusted. Only in a trusted browser of the owner"`
	Terms *Terms   `json:"terms,omitempty" doc:"What people agree to before they come in, on a server that has terms"`
	// Update is a new version nobody has been told about yet.
	Update *updates.Notice `json:"update,omitempty" doc:"A new version to tell the owner about"`
}

// Terms are what people agree to.
type Terms struct {
	Version string `json:"version"`
	URL     string `json:"url"`
	Privacy string `json:"privacy" doc:"The address of the privacy policy"`
	Changed bool   `json:"changed,omitempty" doc:"You haven’t agreed to this version yet"`
}

// EmailCode is what confirms an email address, where several teams use the server.
type EmailCode struct {
	Code string `json:"emailCode,omitempty" maxLength:"20" doc:"What was sent to the address, when the answer without it said emailed. It works for 30 minutes"`
}

// confirming is the answer to adding an email address.
type confirming struct {
	Emailed bool `json:"emailed" doc:"Nothing was saved yet: a code was sent to the address, to be sure that it is yours. Send the same again with that code. Only when several teams use the server"`
}

// startConfirmed starts a session, unless the email address has to be confirmed first.
func (s *Server) startConfirmed(ctx context.Context, p access.Person, err error) (confirming, error) {
	if errors.Is(err, access.ErrEmailed) {
		return confirming{Emailed: true}, nil
	}
	if err != nil {
		return confirming{}, err
	}
	return confirming{}, s.startSession(ctx, p)
}

// Me is what somebody knows about themselves.
type Me struct {
	core.PersonRef
	Owner       bool `json:"owner" doc:"This Boardie is yours, so you decide who else uses it"`
	Named       bool `json:"named" doc:"False until the owner has said what their name is"`
	HasPassword bool `json:"hasPassword"`
	// Trusted is about the browser that asks.
	Trusted bool   `json:"trusted" doc:"This browser may add an email and password, or connect OpenID Connect. One that only picked the name has to ask the owner first"`
	Asked   string `json:"asked,omitempty" enum:"asking,refused" doc:"What came of asking the owner"`
	Recap   bool   `json:"recap" doc:"The web app shows a message about what changed while they were away"`
}

// Who is somebody to pick on the local network.
type Who struct {
	core.PersonRef
	Named  bool `json:"named" doc:"False until the owner has said what their name is"`
	Locked bool `json:"locked" doc:"They have to sign in"`
	OIDC   bool `json:"oidc,omitempty" doc:"They only sign in with the OpenID Connect provider, and have no password"`
}

func (s *Server) me(ctx context.Context, p access.Person) (*Me, error) {
	m := &Me{PersonRef: p.PersonRef, Owner: p.Owner(), Named: p.Named, HasPassword: p.PasswordHash != "", Recap: !p.Quiet}
	is, err := s.Access.Standing(ctx, p)
	if m.Trusted = is == access.Trusted; !m.Trusted {
		m.Asked = string(is)
	}
	return m, err
}

func (s *Server) Session(ctx context.Context) (Session, error) {
	v := visitor(ctx)
	out := Session{Teams: s.Config.Teams, InvitesEach: s.Config.BetaInvitesEach, BoardPeople: s.Config.BoardPeople, State: "signed-out", ReadOnly: v.Actor.ReadOnly, Version: s.Version, Released: build.IsRelease(s.Version), CanEmail: s.Access.CanEmail(), MaxUploadMB: s.Config.MaxUploadMB}
	if s.Config.OIDC.Issuer != "" {
		out.OIDCName = s.Config.OIDC.Name
	}
	if t := s.Access.Terms; t.Version != "" {
		out.Terms = &Terms{Version: t.Version, URL: t.URL, Privacy: t.Privacy}
	}
	a, err := s.Access.Account(ctx)
	if core.KindOf(err) == core.KindNotFound {
		out.State, out.CanSkip, out.NotLocal = "setup", v.Local, v.NotLocal
		return out, nil
	}
	if err != nil {
		return out, err
	}
	if v.Actor.OwnerID != "" {
		out.State, out.Commit = "open", build.Commit
		p := v.Person
		if v.Actor.Automated() {
			if p, err = s.Access.Person(ctx, v.Actor.PersonID); err != nil {
				return out, err
			}
		}
		if out.Person, err = s.me(ctx, p); err != nil {
			return out, err
		}
		if out.Terms != nil {
			if out.Terms.Changed, err = s.Access.MustAgree(ctx, p.ID); err != nil {
				return out, err
			}
		}
		out.OIDCLinked = s.oidcLinked(p)
		if !p.Named {
			if out.HadBoards, err = s.Boards.HasAny(ctx, p.ID); err != nil {
				return out, err
			}
		}
		if out.Picks, err = s.trusts(ctx, v); err != nil {
			return out, err
		}
		if v.Person.Owner() && v.Person.ID != "" {
			out.AskLocal = a.LocalSignIn == access.NotChosen
			if out.Person.Trusted {
				asks, err := s.asks(ctx)
				if err != nil {
					return out, err
				}
				for _, a := range asks {
					out.Asks = append(out.Asks, a.Person.Name)
				}
			}
			if !s.Config.Teams {
				out.Update, err = s.Updates.Notice(ctx)
			}
		}
		return out, err
	}
	if s.Config.Teams {
		// It says nothing about who is here.
		out.OIDCLinked = out.OIDCName != ""
		return out, nil
	}
	people, err := s.Access.People(ctx, a.OwnerID)
	if err != nil {
		return out, err
	}
	pick, err := s.trusts(ctx, v)
	if err != nil {
		return out, err
	}
	if pick {
		out.State, out.Picks = "who", true
	}
	if v.Known.ID != "" {
		if out.Known, err = s.me(ctx, v.Known); err != nil {
			return out, err
		}
	}
	out.NoPassword = true
	for _, p := range people {
		out.OIDCLinked = out.OIDCLinked || s.oidcLinked(p)
		out.NoPassword = out.NoPassword && p.PasswordHash == ""
		if pick && !p.Invited() {
			out.People = append(out.People, Who{PersonRef: p.PersonRef, Named: p.Named, Locked: p.CanSignIn(), OIDC: p.CanSignIn() && p.PasswordHash == ""})
			if !p.Named {
				if out.HadBoards, err = s.Boards.HasAny(ctx, p.ID); err != nil {
					return out, err
				}
			}
		}
	}
	return out, nil
}

// SignInSettings is how the person gets in, and what holds on the local network.
type SignInSettings struct {
	Email         string             `json:"email" doc:"Yours, and empty without a password"`
	LocalSignIn   access.LocalSignIn `json:"localSignIn" enum:"unset,ask,skip"`
	Local         bool               `json:"local" doc:"This connection counts as local"`
	NotLocal      string             `json:"notLocal,omitempty" enum:"outside,proxy,hidden,address" doc:"Why it doesn’t"`
	HiddenIsLocal bool               `json:"hiddenIsLocal" doc:"Visits count as local when Docker hides where they come from"`
	OIDCLinked    bool               `json:"oidcLinked" doc:"The OpenID Connect provider is linked to you"`
}

const (
	inSession = "Signing in"
	inAgents  = "Agents and scripts"
)

type credentials struct {
	Body struct {
		Email    string `json:"email" maxLength:"254"`
		Password string `json:"password" maxLength:"1000"`
	}
}

// slow slows an operation down for each visitor, as in attemptKey.
func (s *Server) slow(op huma.Operation, l *httprate.RateLimiter) huma.Operation {
	op.Middlewares = append(op.Middlewares, func(ctx huma.Context, next func(huma.Context)) {
		r, w := humachi.Unwrap(ctx)
		key, familiar := s.attemptKey(r)
		if familiar != "" {
			ctx = huma.WithContext(ctx, access.WithFamiliar(ctx.Context(), familiar))
		}
		if !l.RespondOnLimit(w, r, key) {
			next(ctx)
		}
	})
	return op
}

func (s *Server) accessRoutes(api huma.API) {
	open := func(op huma.Operation) huma.Operation {
		op.Metadata = public
		op.Security = []map[string][]string{}
		return op
	}
	remembered := func(op huma.Operation) huma.Operation {
		op.Metadata = known
		return op
	}
	// Guessing passwords is slowed down.
	guesses := httprate.NewRateLimiter(10, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	slow := func(op huma.Operation) huma.Operation { return s.slow(op, guesses) }

	add(api, open(operation("GET", "/session", "get-session", inSession, "See whether you are signed in", "")),
		func(ctx context.Context, _ *none) (Session, error) { return s.Session(ctx) })
	do(api, slow(open(operation("POST", "/setup", "create-account", inSession, "Set up an install where everyone signs in", "Works once, on a new install. Whoever does it is the owner."))),
		func(ctx context.Context, in *credentials) error {
			p, err := s.Access.CreateAccount(ctx, in.Body.Email, in.Body.Password)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})
	do(api, open(operation("POST", "/setup/skip", "skip-account", inSession, "Go without an account", "Works once, on a new install, from the local network. Turns sign-in off there: people on that network pick who they are, or add themselves. Starts a browser session. Nobody gets in from a public network. When Docker hides where this visit comes from, it only works with hiddenIsLocal.")),
		func(ctx context.Context, in *struct {
			Body *struct {
				HiddenIsLocal bool `json:"hiddenIsLocal,omitempty" doc:"Count every visit as local when Docker hides where it comes from. If the app can be reached from a public network, those visitors can get in too"`
			}
		}) error {
			v, hidden := visitor(ctx), in.Body != nil && in.Body.HiddenIsLocal
			if !v.Local && !(hidden && v.NotLocal == access.HiddenAddress) {
				return core.Forbidden("This only works from the local network. Create an account instead.")
			}
			p, err := s.Access.SkipAccount(ctx, hidden)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})
	add(api, slow(remembered(operation("PUT", "/password", "add-password", inSession, "Add an email and password", "For somebody who had no password until now, also where they don't get in without one. Signs out every other browser. A browser that only picked the name has to be allowed by the owner first."))),
		func(ctx context.Context, in *struct {
			Body struct {
				Email    string `json:"email" maxLength:"254"`
				Password string `json:"password" maxLength:"1000"`
				EmailCode
				LocalSignIn   *access.LocalSignIn `json:"localSignIn,omitempty" enum:"ask,skip" doc:"Also change this, as with update-sign-in-settings. Only for the owner"`
				HiddenIsLocal *bool               `json:"hiddenIsLocal,omitempty" doc:"Also change this, as with update-sign-in-settings. Only for the owner"`
			}
		}) (confirming, error) {
			ctx, err := asKnown(ctx)
			if err != nil {
				return confirming{}, err
			}
			p, err := s.Access.AddPassword(ctx, in.Body.Email, in.Body.Code, in.Body.Password, in.Body.LocalSignIn, in.Body.HiddenIsLocal)
			return s.startConfirmed(ctx, p, err)
		})
	do(api, slow(remembered(operation("POST", "/me/ask", "ask-owner", inSession, "Ask the owner to trust this browser", "For a browser that only picked a name, before it can add that person's email and password. The answer shows in the session."))),
		func(ctx context.Context, _ *none) error {
			ctx, err := asKnown(ctx)
			if err != nil {
				return err
			}
			return s.Access.AskOwner(s.withBrowser(ctx))
		})
	do(api, slow(open(operation("POST", "/session", "sign-in", inSession, "Sign in", "Starts a browser session. Agents and scripts use a key instead."))),
		func(ctx context.Context, in *credentials) error {
			p, err := s.Access.CheckPassword(ctx, in.Body.Email, in.Body.Password)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})
	do(api, open(operation("DELETE", "/session", "sign-out", inSession, "Sign out", "")),
		func(ctx context.Context, _ *none) error { return s.signOut(ctx) })
	do(api, slow(open(operation("POST", "/password/forgot", "forgot-password", inSession, "Email a link to choose a new password", "At most one every 5 minutes. The answer is the same whether or not the address is right."))),
		func(ctx context.Context, in *struct {
			Body struct {
				Email string `json:"email" maxLength:"254"`
			}
		}) error {
			return s.Access.SendReset(ctx, in.Body.Email)
		})
	do(api, slow(open(operation("POST", "/password/reset", "reset-password", inSession, "Choose a new password with a reset link", ""))),
		func(ctx context.Context, in *struct {
			Body struct {
				Token       string `json:"token" maxLength:"200"`
				Email       string `json:"email,omitempty" maxLength:"254" doc:"Needed when you have none yet"`
				Password    string `json:"password" maxLength:"1000"`
				PauseAgents bool   `json:"pauseAgents,omitempty" doc:"Also pause all agents and scripts"`
			}
		}) error {
			return s.Access.ResetPassword(ctx, in.Body.Token, in.Body.Email, in.Body.Password, in.Body.PauseAgents)
		})
	do(api, slow(operation("POST", "/password", "change-password", inSession, "Change the password", "Signs out every other browser. Agents and scripts keep their access, except those you pause with it.")),
		func(ctx context.Context, in *struct {
			Body struct {
				Current     string    `json:"current" maxLength:"1000"`
				Password    string    `json:"password" maxLength:"1000"`
				PauseAgents []core.ID `json:"pauseAgents,omitempty" doc:"IDs of the agents and scripts to pause"`
			}
		}) error {
			if err := person(ctx); err != nil {
				return err
			}
			p, err := s.Access.ChangePassword(ctx, in.Body.Current, in.Body.Password, in.Body.PauseAgents)
			if err != nil {
				return err
			}
			return s.startSession(ctx, p)
		})
	add(api, operation("GET", "/settings/sign-in", "get-sign-in-settings", inSession, "Get the sign-in settings", ""),
		func(ctx context.Context, in *requestIn) (v SignInSettings, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			a, err := s.Access.Account(ctx)
			me := visitor(ctx).Person
			local, why := s.Network.Local(in.request)
			if why == access.HiddenAddress && a.HiddenIsLocal {
				local, why = true, ""
			}
			return SignInSettings{Email: me.Email, LocalSignIn: a.LocalSignIn, HiddenIsLocal: a.HiddenIsLocal, Local: local, NotLocal: why, OIDCLinked: s.oidcLinked(me)}, err
		})
	do(api, operation("PATCH", "/settings/sign-in", "update-sign-in-settings", inSession, "Turn sign-in on the local network on or off", "Visits from a public network always need sign-in, unless hiddenIsLocal is on and Docker hides them. Only for the owner, and only once they can sign in themselves. What is left out stays as it is."),
		func(ctx context.Context, in *struct {
			Body struct {
				LocalSignIn   *access.LocalSignIn `json:"localSignIn,omitempty" enum:"ask,skip"`
				HiddenIsLocal *bool               `json:"hiddenIsLocal,omitempty" doc:"Count every visit as local when Docker hides where it comes from. If the app can be reached from a public network, those visitors count as local too"`
			}
		}) error {
			if err := owner(ctx); err != nil {
				return err
			}
			return s.Access.SetSignIn(ctx, in.Body.LocalSignIn, in.Body.HiddenIsLocal)
		})
	s.oidcRoutes(api, open)
}

// requestIn gives a handler the request itself.
type requestIn struct{ request *http.Request }

func (i *requestIn) Resolve(ctx huma.Context) []error {
	i.request, _ = humachi.Unwrap(ctx)
	return nil
}

func (s *Server) agentRoutes(api huma.API) {
	add(api, operation("GET", "/agents", "list-agents", inAgents, "List connected agents and scripts", ""),
		func(ctx context.Context, _ *none) ([]access.Agent, error) {
			if err := person(ctx); err != nil {
				return nil, err
			}
			return s.Access.Agents(ctx)
		})
	type added struct {
		Agent access.Agent `json:"agent"`
		Key   string       `json:"key" doc:"Shown only this once"`
	}
	add(api, operation("POST", "/agents", "add-agent", inAgents, "Add an agent or script", "Answers with its key."),
		func(ctx context.Context, in *struct {
			Body struct {
				Name     string `json:"name"`
				ReadOnly bool   `json:"readOnly,omitempty" doc:"It can see everything on the boards, and change nothing"`
			}
		}) (v added, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			v.Agent, v.Key, err = s.Access.AddAgent(ctx, in.Body.Name, in.Body.ReadOnly)
			return v, err
		})
	add(api, operation("PATCH", "/agents/{id}", "rename-agent", inAgents, "Change an agent or script", "Changes its name, its icon, or its access, or pauses it. What is left out stays as it is. Its past changes keep the old name."),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Name     *string `json:"name,omitempty"`
				Icon     *string `json:"icon,omitempty" enum:"letter,claude,codex,gemini,grok,cursor,opencode,pi,copilot,robot,terminal,code,clock,server,database,home,mail,wrench,bug,rocket,sparkles" doc:"The icon isn't picked automatically any more once one is chosen"`
				ReadOnly *bool   `json:"readOnly,omitempty" doc:"Whether it can only see the boards, or change them too. It holds from its next request"`
				Paused   *bool   `json:"paused,omitempty" doc:"A paused one is refused everywhere at once, and keeps its key. Resuming it gives back the access it had"`
			}
		}) (access.Agent, error) {
			if err := person(ctx); err != nil {
				return access.Agent{}, err
			}
			return s.Access.ChangeAgent(ctx, in.ID, in.Body.Name, in.Body.Icon, in.Body.ReadOnly, in.Body.Paused)
		})
	do(api, operation("DELETE", "/agents/{id}", "disconnect-agent", inAgents, "Disconnect an agent or script", "It loses access right away. Its past changes and comments stay."),
		func(ctx context.Context, in *ByID) error {
			if err := person(ctx); err != nil {
				return err
			}
			return s.Access.Disconnect(ctx, in.ID)
		})
}

func warn(msg string, err error) { slog.Warn(msg, "error", err) }
