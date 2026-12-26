package api

import (
	"context"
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
	State       string `json:"state" enum:"setup,signed-out,open" doc:"setup: there is no account yet. open: the boards can be used."`
	SignedIn    bool   `json:"signedIn" doc:"False when let in because sign-in is off on the local network"`
	ReadOnly    bool   `json:"readOnly,omitempty" doc:"This agent or script can see everything on the boards, and change nothing"`
	Version     string `json:"version" doc:"Such as 1.2.3, or 1.2.3+4 with 4 changes after that release. dev when that isn’t known."`
	Released    bool   `json:"released" doc:"False when somebody built this version themselves"`
	Commit      string `json:"commit,omitempty" doc:"The full hash of the commit it was built from, when that is known. Only when the boards can be used."`
	OIDCName    string `json:"oidcName,omitempty" doc:"Name of the OpenID Connect provider, when one is set up"`
	OIDCLinked  bool   `json:"oidcLinked,omitempty" doc:"That provider is linked, so it can be used to sign in"`
	CanEmail    bool   `json:"canEmail" doc:"Password resets can be sent by email"`
	MaxUploadMB int64  `json:"maxUploadMb"`
	// AskLocal is true until the person has chosen what happens locally.
	AskLocal bool `json:"askLocal,omitempty" doc:"The local network setting has not been chosen yet"`
	// CanSkip is true when setup can go without an account.
	CanSkip bool `json:"canSkip,omitempty" doc:"Setup can go without an account from here, because this visit counts as local"`
	// NotLocal never gives access. It only explains why CanSkip is false.
	NotLocal   string `json:"notLocal,omitempty" enum:"outside,proxy,hidden,address" doc:"During setup: why this visit doesn't count as local"`
	NoPassword bool   `json:"noPassword,omitempty" doc:"The install has no email and password"`
	// Update is a new version nobody has been told about yet.
	Update *updates.Notice `json:"update,omitempty" doc:"A new version to tell the person about"`
}

func (s *Server) Session(ctx context.Context) (Session, error) {
	v := visitor(ctx)
	out := Session{State: "signed-out", SignedIn: v.SignedIn, ReadOnly: v.Actor.ReadOnly, Version: s.Version, Released: build.IsRelease(s.Version), CanEmail: s.Access.CanEmail(), MaxUploadMB: s.Config.MaxUploadMB}
	if s.Config.OIDC.Issuer != "" {
		out.OIDCName = s.Config.OIDC.Name
	}
	a, err := s.Access.Account(ctx)
	out.NoPassword, out.OIDCLinked = err == nil && a.PasswordHash == "", s.oidcLinked(a)
	switch {
	case core.KindOf(err) == core.KindNotFound:
		out.State, out.CanSkip, out.NotLocal = "setup", v.Local, v.NotLocal
	case err != nil:
		return out, err
	case v.Actor.OwnerID != "":
		out.State, out.Commit = "open", build.Commit
		out.AskLocal = v.SignedIn && a.LocalSignIn == access.NotChosen
		out.Update, err = s.Updates.Notice(ctx)
		return out, err
	}
	return out, nil
}

// SignInSettings is the Sign-in part of the settings.
type SignInSettings struct {
	Email         string             `json:"email"`
	LocalSignIn   access.LocalSignIn `json:"localSignIn" enum:"unset,ask,skip"`
	Local         bool               `json:"local" doc:"This connection counts as local"`
	NotLocal      string             `json:"notLocal,omitempty" enum:"outside,proxy,hidden,address" doc:"Why it doesn’t"`
	HiddenIsLocal bool               `json:"hiddenIsLocal" doc:"Visits count as local when Docker hides where they come from"`
	OIDCLinked    bool               `json:"oidcLinked"`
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

// SetupCode is exported so that the API description has it.
type SetupCode struct {
	Code string `json:"code,omitempty" maxLength:"100" doc:"The setup code from the server's log, for a visit that doesn't count as local"`
}

// maySetUp keeps a stranger from setting up an install before its owner does.
func (s *Server) maySetUp(ctx context.Context, code string) error {
	if visitor(ctx).Local {
		return nil
	}
	return s.Access.CheckSetupCode(ctx, code)
}

// slow slows an operation down for each visitor, as in clientKey.
func (s *Server) slow(op huma.Operation, l *httprate.RateLimiter) huma.Operation {
	op.Middlewares = append(op.Middlewares, func(ctx huma.Context, next func(huma.Context)) {
		r, w := humachi.Unwrap(ctx)
		if !l.RespondOnLimit(w, r, s.clientKey(r)) {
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
	// Guessing passwords is slowed down.
	guesses := httprate.NewRateLimiter(10, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	slow := func(op huma.Operation) huma.Operation { return s.slow(op, guesses) }

	add(api, open(operation("GET", "/session", "get-session", inSession, "See whether you are signed in", "")),
		func(ctx context.Context, _ *none) (Session, error) { return s.Session(ctx) })
	do(api, slow(open(operation("POST", "/setup", "create-account", inSession, "Create the first account", "Works once, on a new install. A visit that doesn't count as local needs the setup code from the server's log."))),
		func(ctx context.Context, in *struct {
			Body struct {
				Email    string `json:"email" maxLength:"254"`
				Password string `json:"password" maxLength:"1000"`
				SetupCode
			}
		}) error {
			if err := s.maySetUp(ctx, in.Body.Code); err != nil {
				return err
			}
			a, err := s.Access.CreateAccount(ctx, in.Body.Email, in.Body.Password)
			if err != nil {
				return err
			}
			return s.startSession(ctx, a.OwnerID)
		})
	do(api, slow(open(operation("POST", "/setup/skip", "skip-account", inSession, "Go without an account", "Works once, on a new install, from the local network. Turns sign-in off there: anyone on that network can then do anything, settings included. Nobody gets in from a public network. When Docker hides where this visit comes from, it only works with hiddenIsLocal and the setup code from the server's log."))),
		func(ctx context.Context, in *struct {
			Body *struct {
				HiddenIsLocal bool `json:"hiddenIsLocal,omitempty" doc:"Count every visit as local when Docker hides where it comes from. If the app can be reached from a public network, those visitors can get in too"`
				SetupCode
			}
		}) error {
			v, hidden := visitor(ctx), in.Body != nil && in.Body.HiddenIsLocal
			if !v.Local && !(hidden && v.NotLocal == access.HiddenAddress) {
				return core.Forbidden("This only works from the local network. Create an account instead.")
			}
			code := ""
			if in.Body != nil {
				code = in.Body.Code
			}
			if err := s.maySetUp(ctx, code); err != nil {
				return err
			}
			return s.Access.SkipAccount(ctx, hidden)
		})
	do(api, slow(operation("PUT", "/password", "add-password", inSession, "Add an email and password", "For an install that was set up without an account.")),
		func(ctx context.Context, in *credentials) error {
			if err := signedIn(ctx); err != nil {
				return err
			}
			a, err := s.Access.AddPassword(ctx, in.Body.Email, in.Body.Password)
			if err != nil {
				return err
			}
			return s.startSession(ctx, a.OwnerID)
		})
	do(api, slow(open(operation("POST", "/session", "sign-in", inSession, "Sign in", "Starts a browser session. Agents and scripts use a key instead."))),
		func(ctx context.Context, in *credentials) error {
			a, err := s.Access.CheckPassword(ctx, in.Body.Email, in.Body.Password)
			if err != nil {
				return err
			}
			return s.startSession(ctx, a.OwnerID)
		})
	do(api, open(operation("DELETE", "/session", "sign-out", inSession, "Sign out", "")),
		func(ctx context.Context, _ *none) error { return s.sessions.Destroy(ctx) })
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
				Token    string `json:"token" maxLength:"200"`
				Email    string `json:"email,omitempty" maxLength:"254" doc:"Needed when the install has none"`
				Password string `json:"password" maxLength:"1000"`
			}
		}) error {
			return s.Access.ResetPassword(ctx, in.Body.Token, in.Body.Email, in.Body.Password)
		})
	do(api, slow(operation("POST", "/password", "change-password", inSession, "Change the password", "Signs out every other browser.")),
		func(ctx context.Context, in *struct {
			Body struct {
				Current  string `json:"current" maxLength:"1000"`
				Password string `json:"password" maxLength:"1000"`
			}
		}) error {
			if err := signedIn(ctx); err != nil {
				return err
			}
			if err := s.Access.ChangePassword(ctx, in.Body.Current, in.Body.Password); err != nil {
				return err
			}
			return s.startSession(ctx, visitor(ctx).Actor.OwnerID)
		})
	add(api, operation("GET", "/settings/sign-in", "get-sign-in-settings", inSession, "Get the sign-in settings", ""),
		func(ctx context.Context, in *requestIn) (v SignInSettings, err error) {
			if err := signedIn(ctx); err != nil {
				return v, err
			}
			a, err := s.Access.Account(ctx)
			local, why := s.Network.Local(in.request)
			if why == access.HiddenAddress && a.HiddenIsLocal {
				local, why = true, ""
			}
			return SignInSettings{Email: a.Email, LocalSignIn: a.LocalSignIn, HiddenIsLocal: a.HiddenIsLocal, Local: local, NotLocal: why, OIDCLinked: s.oidcLinked(a)}, err
		})
	do(api, operation("PATCH", "/settings/sign-in", "update-sign-in-settings", inSession, "Turn sign-in on the local network on or off", "Visits from a public network always need sign-in, unless hiddenIsLocal is on and Docker hides them. Without an account it can't be turned on, because nobody could sign in. What is left out stays as it is."),
		func(ctx context.Context, in *struct {
			Body struct {
				LocalSignIn   *access.LocalSignIn `json:"localSignIn,omitempty" enum:"ask,skip"`
				HiddenIsLocal *bool               `json:"hiddenIsLocal,omitempty" doc:"Count every visit as local when Docker hides where it comes from. If the app can be reached from a public network, those visitors count as local too"`
			}
		}) error {
			if err := signedIn(ctx); err != nil {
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
			if err := signedIn(ctx); err != nil {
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
			if err := signedIn(ctx); err != nil {
				return v, err
			}
			v.Agent, v.Key, err = s.Access.AddAgent(ctx, in.Body.Name, in.Body.ReadOnly)
			return v, err
		})
	add(api, operation("PATCH", "/agents/{id}", "rename-agent", inAgents, "Change an agent or script", "Changes its name, its icon, or its access. What is left out stays as it is. Its past changes keep the old name."),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Name     *string `json:"name,omitempty"`
				Icon     *string `json:"icon,omitempty" enum:"letter,claude,codex,gemini,grok,cursor,opencode,pi,copilot,robot,terminal,code,clock,server,database,home,mail,wrench,bug,rocket,sparkles" doc:"The icon isn't picked automatically any more once one is chosen"`
				ReadOnly *bool   `json:"readOnly,omitempty" doc:"Whether it can only see the boards, or change them too. It holds from its next request"`
			}
		}) (access.Agent, error) {
			if err := signedIn(ctx); err != nil {
				return access.Agent{}, err
			}
			return s.Access.ChangeAgent(ctx, in.ID, in.Body.Name, in.Body.Icon, in.Body.ReadOnly)
		})
	do(api, operation("DELETE", "/agents/{id}", "disconnect-agent", inAgents, "Disconnect an agent or script", "It loses access right away. Its past changes and comments stay."),
		func(ctx context.Context, in *ByID) error {
			if err := signedIn(ctx); err != nil {
				return err
			}
			return s.Access.Disconnect(ctx, in.ID)
		})
}

func warn(msg string, err error) { slog.Warn(msg, "error", err) }
