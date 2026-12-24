// Package mcpserver lets AI agents work with the boards over MCP. It calls the
// same modules as the API, so the same rules hold.
package mcpserver

import (
	"context"
	"errors"
	"log/slog"
	"net/http"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// The current version of the protocol, and the one most agents still use.
var versions = []string{"2026-07-28", "2025-11-25"}

const instructions = `Boardie is a kanban board app. A board has lists, a list has cards, and a card can have a Markdown description, checklists, comments and attachments.

Start with list_boards, then get_board for its lists and cards. Use the IDs from those answers. Everything you change shows on the person's screen right away, under your name.

Prefer archiving to deleting: the archive can be undone, deleting can't. Only things in the archive can be deleted.`

type Server struct {
	boards *boards.Service
	files  *attachments.Service
	url    string
}

// New returns the MCP endpoint. Requests must already say who they come from.
func New(b *boards.Service, f *attachments.Service, url, version string) http.Handler {
	s := &Server{boards: b, files: f, url: url}
	srv := mcp.NewServer(&mcp.Implementation{Name: "boardie", Title: "Boardie", Version: version}, &mcp.ServerOptions{
		Instructions: instructions, SupportedProtocolVersions: versions, Capabilities: &mcp.ServerCapabilities{}, PageSize: 200,
	})
	s.tools(srv)
	return mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return srv }, &mcp.StreamableHTTPOptions{
		// Each request stands on its own, so restarts go unnoticed. Whoever
		// calls needs a key, so requests through a local proxy are fine.
		Stateless: true, JSONResponse: true, DisableLocalhostProtection: true, PropagateRequestCancellation: true,
	})
}

type kind int

const (
	reads kind = iota
	changes
	repeats  // changes that have no further effect when repeated
	destroys // changes that can lose something
)

func add[In, Out any](srv *mcp.Server, k kind, name, title, description string, fn func(context.Context, In) (Out, error)) {
	yes, no := true, false
	a := &mcp.ToolAnnotations{Title: title, OpenWorldHint: &no, ReadOnlyHint: k == reads, IdempotentHint: k == repeats, DestructiveHint: &no}
	if k == destroys {
		a.DestructiveHint = &yes
	}
	mcp.AddTool(srv, &mcp.Tool{Name: name, Title: title, Description: description, Annotations: a},
		func(ctx context.Context, _ *mcp.CallToolRequest, in In) (*mcp.CallToolResult, Out, error) {
			out, err := fn(ctx, in)
			return nil, out, explain(name, err)
		})
}

// explain hides what only the person who runs the server should see.
func explain(tool string, err error) error {
	if err == nil {
		return nil
	}
	// Only our own message, without what the database driver put around it.
	var known *core.Error
	if errors.As(err, &known) {
		return known
	}
	if !errors.Is(err, context.Canceled) {
		slog.Error("an MCP tool failed", "tool", tool, "error", err)
	}
	return errors.New("something went wrong on the server, try again")
}
