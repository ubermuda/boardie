package mcpserver

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

func toFile(a attachments.Attachment) file {
	return file{ID: a.ID, Name: a.Name, Type: a.Type, Size: a.Size}
}

func (s *Server) fileTools(srv *toolbox) {
	type which struct {
		AttachmentID core.ID `json:"attachmentId"`
		Small        bool    `json:"small,omitempty" jsonschema:"get the small version of an image"`
	}
	no := false
	srv.reading["get_attachment"] = true
	mcp.AddTool(srv.Server, &mcp.Tool{
		Name: "get_attachment", Title: "Get an attachment", Description: fmt.Sprintf("Shows what is in an attachment: an image, text, or the file itself. At most %d MB; for a larger one it says how to download it.", mostMB),
		Annotations: &mcp.ToolAnnotations{Title: "Get an attachment", ReadOnlyHint: true, OpenWorldHint: &no, DestructiveHint: &no},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in which) (*mcp.CallToolResult, any, error) {
		c, err := s.content(ctx, in.AttachmentID, in.Small)
		if err != nil {
			return nil, nil, explain("get_attachment", err)
		}
		return &mcp.CallToolResult{Content: []mcp.Content{c}}, nil, nil
	})
	add(srv, changes, "attach_file", "Attach a file", fmt.Sprintf("Attaches a file to a card, of at most %d MB. Give what is in it as text, or as base64 for anything else.", mostMB),
		func(ctx context.Context, in struct {
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Name   string  `json:"name" jsonschema:"file name with its extension"`
			Text   string  `json:"text,omitempty"`
			Base64 string  `json:"base64,omitempty"`
		}) (file, error) {
			if strings.TrimSpace(in.Name) == "" {
				return file{}, core.Invalid("Give the file a name.")
			}
			data := []byte(in.Text)
			if in.Base64 != "" {
				if in.Text != "" {
					return file{}, core.Invalid("Give text or base64, not both.")
				}
				var err error
				if data, err = base64.StdEncoding.DecodeString(strings.Join(strings.Fields(in.Base64), "")); err != nil {
					return file{}, core.Invalid("That isn’t valid base64.")
				}
			}
			if len(data) > mostFile {
				return file{}, core.TooLarge("%s", tooMuch)
			}
			a, err := s.files.Add(ctx, in.CardID, nil, in.Name, bytes.NewReader(data))
			return toFile(a), err
		})
	add(srv, destroys, "delete_attachment", "Remove an attachment", "Removes an attachment from its card, for good.",
		func(ctx context.Context, in struct {
			AttachmentID core.ID `json:"attachmentId"`
		}) (done, error) {
			err := s.files.Delete(ctx, in.AttachmentID)
			return done{err == nil}, err
		})
}

func (s *Server) content(ctx context.Context, id core.ID, small bool) (mcp.Content, error) {
	a, r, err := s.files.Open(ctx, id, small)
	if err != nil {
		return nil, err
	}
	defer r.Close()
	if r.Size() > mostFile {
		return nil, s.download(a)
	}
	if err := room.Take(ctx, r.Size()); err != nil {
		return nil, err
	}
	data := make([]byte, r.Size())
	if _, err := io.ReadFull(r, data); err != nil {
		return nil, err
	}
	switch {
	case small:
		return &mcp.ImageContent{Data: data, MIMEType: "image/jpeg"}, nil
	case attachments.IsPicture(a.Type):
		return &mcp.ImageContent{Data: data, MIMEType: a.Type}, nil
	case utf8.Valid(data) && !bytes.ContainsRune(data, 0):
		return &mcp.TextContent{Text: string(data)}, nil
	}
	return &mcp.EmbeddedResource{Resource: &mcp.ResourceContents{URI: s.url + "/api/v1/attachments/" + string(id) + "/file", MIMEType: a.Type, Blob: data}}, nil
}

// download tells how to get a file that is too large for MCP.
func (s *Server) download(a attachments.Attachment) error {
	look := ""
	if a.HasPreview {
		look = " To only look at it, call get_attachment again with small set to true."
	}
	return core.TooLarge("This file is %.1f MB, and over MCP it can be %d MB at most.%s To get all of it, use the command line: boardie file get %s. Or download %s/api/v1/attachments/%s/file with your key, in the header \"Authorization: Bearer <key>\". A sign-in that is only for MCP doesn’t work there.",
		float64(a.Size)/(1<<20), mostMB, look, a.ID, s.url, a.ID)
}
