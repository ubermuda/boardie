package api

import (
	"context"
	"net/http"

	"github.com/danielgtaylor/huma/v2"
	"github.com/go-chi/chi/v5"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/oauth"
)

// MountMCP adds what agents connect to. A browser's session or a place on the
// local network is never enough there: agents always have a name.
func (s *Server) MountMCP(r chi.Router, h http.Handler) {
	r.With(s.identifyAgent, s.limit, s.agentsOnly, s.follows, s.room.Share).Handle("/mcp", h)
	r.Group(func(r chi.Router) {
		r.Use(s.limit, s.slowAsking)
		s.OAuth.Mount(r)
	})
}

// follows limits the requests over MCP that one person's agents have under way. Some stay open
// to wait for news, so there can be as many as live updates.
func (s *Server) follows(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		leave, err := s.streams.Enter(r.Context(), "MCP for "+string(visitor(r.Context()).Actor.PersonID), 1)
		if err != nil {
			s.refuse(w, err)
			return
		}
		defer leave()
		next.ServeHTTP(w, r)
	})
}

// slowAsking slows down whoever introduces agents or asks to connect them. Anyone can, and only so
// many of those are kept until a person answers.
func (s *Server) slowAsking(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		key, _ := s.attemptKey(r)
		if at := r.URL.Path; at != "/oauth/authorize" && at != "/oauth/register" || !s.asking.RespondOnLimit(w, r, key) {
			next.ServeHTTP(w, r)
		}
	})
}

func (s *Server) identifyAgent(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var v Visitor
		if token, ok := Bearer(r.Header.Get("Authorization")); ok && access.IsKey(token) {
			v.Actor, v.Failed = s.Access.CheckKey(r.Context(), token)
		} else if ok {
			v.Actor, v.Failed = s.OAuth.Check(r.Context(), token)
		}
		if v.Failed != nil && core.KindOf(v.Failed) == 0 {
			s.sessions.ErrorFunc(w, r, v.Failed)
			return
		}
		ctx := context.WithValue(r.Context(), visitorKey{}, v)
		if v.Actor.Automated() {
			ctx = core.WithActor(ctx, v.Actor)
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func (s *Server) agentsOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		v := visitor(r.Context())
		if v.Actor.Automated() {
			next.ServeHTTP(w, r)
			return
		}
		// Asking for access again wouldn't help one that is paused.
		if core.KindOf(v.Failed) == core.KindForbidden {
			writeError(w, http.StatusForbidden, v.Failed.Error())
			return
		}
		// This tells agents where to ask for access.
		challenge, problem := `Bearer resource_metadata="`+s.Config.URL+oauth.ResourcePath+`"`, "Connect with a key, or by asking the person whose boards you need."
		if v.Failed != nil {
			challenge, problem = challenge+`, error="invalid_token"`, v.Failed.Error()
		}
		w.Header().Set("WWW-Authenticate", challenge)
		writeError(w, http.StatusUnauthorized, problem)
	})
}

// ByRequest names an agent's request to connect.
type ByRequest struct {
	ID string `path:"id" maxLength:"100"`
}

func (s *Server) approvalRoutes(api huma.API) {
	add(api, operation("GET", "/approvals/{id}", "get-approval", inAgents, "See which agent asks to connect", "Used by the page where you approve it."),
		func(ctx context.Context, in *ByRequest) (v oauth.Asking, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			return s.OAuth.Asking(ctx, in.ID)
		})
	type next struct {
		URL string `json:"url" doc:"Send the browser here"`
	}
	add(api, operation("POST", "/approvals/{id}", "answer-approval", inAgents, "Connect the agent, or refuse it", ""),
		func(ctx context.Context, in *struct {
			ByRequest
			Body struct {
				Approve  bool   `json:"approve"`
				Name     string `json:"name,omitempty" doc:"Shown next to every change it makes"`
				ReadOnly *bool  `json:"readOnly,omitempty" doc:"Whether it can only see the boards, or change them too. Without it, the agent gets what it asked for"`
			}
		}) (v next, err error) {
			if err := person(ctx); err != nil {
				return v, err
			}
			v.URL, err = s.OAuth.Answer(ctx, in.ID, in.Body.Approve, in.Body.Name, in.Body.ReadOnly)
			return v, err
		})
}
