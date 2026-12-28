package api

import (
	"context"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/go-chi/httprate"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
)

// installRoutes are about the install itself: setting it up, the local network, and new versions.
// With several teams it is nobody's who signs in, so none of this is there, nor in the reference.
func (s *Server) installRoutes(api huma.API) {
	tries := httprate.NewRateLimiter(10, time.Minute, httprate.WithLimitHandler(func(w http.ResponseWriter, _ *http.Request) {
		writeError(w, http.StatusTooManyRequests, "Too many attempts. Wait a minute and try again.")
	}))
	slow := func(op huma.Operation) huma.Operation { return s.slow(op, tries) }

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
	do(api, slow(remembered(operation("POST", "/me/ask", "ask-owner", inSession, "Ask the owner to trust this browser", "For a browser that only picked a name, before it can add that person's email and password. The answer shows in the session."))),
		func(ctx context.Context, _ *none) error {
			ctx, err := asKnown(ctx)
			if err != nil {
				return err
			}
			return s.Access.AskOwner(s.withBrowser(ctx))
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
	s.updateRoutes(api)
}
