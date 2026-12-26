package api

import (
	"context"
	"io"
	"mime"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/core"
)

const inFiles = "Attachments"

func (s *Server) attachmentRoutes(api huma.API) {
	upload := operation("POST", "/cards/{id}/attachments", "attach-file", inFiles, "Attach a file", "Sent as a form, with the file in it.")
	upload.MaxBodyBytes = s.Config.MaxUploadMB<<20 + 1<<20
	upload.Middlewares = huma.Middlewares{func(ctx huma.Context, next func(huma.Context)) {
		r, w := humachi.Unwrap(ctx)
		if r.ContentLength > upload.MaxBodyBytes {
			w.Header().Set("Connection", "close")
			huma.WriteErr(api, ctx, http.StatusRequestEntityTooLarge, tooLarge(s.Config.MaxUploadMB).Error())
			return
		}
		takeTime(w)
		next(ctx)
	}}
	type form struct {
		ID   string        `form:"id" required:"false" doc:"Choose the ID yourself"`
		File huma.FormFile `form:"file" required:"true"`
	}
	add(api, upload, func(ctx context.Context, in *struct {
		ByCard
		RawBody huma.MultipartFormFiles[form]
	}) (attachments.Attachment, error) {
		defer in.RawBody.Form.RemoveAll()
		f := in.RawBody.Data()
		defer f.File.Close()
		var id *core.ID
		if f.ID != "" {
			chosen := core.ID(f.ID)
			id = &chosen
		}
		return s.Attachments.Add(ctx, in.ID, id, f.File.Filename, f.File)
	})
	do(api, operation("DELETE", "/attachments/{id}", "delete-attachment", inFiles, "Remove an attachment", "For good."),
		func(ctx context.Context, in *ByID) error { return s.Attachments.Delete(ctx, in.ID) })
	for _, preview := range []bool{false, true} {
		op := operation("GET", "/attachments/{id}/file", "get-attachment-file", inFiles, "Download an attachment", "")
		if preview {
			op = operation("GET", "/attachments/{id}/preview", "get-attachment-preview", inFiles, "Get the small version of an image", "")
		}
		op.Responses = map[string]*huma.Response{"200": {Description: "The file", Content: map[string]*huma.MediaType{"application/octet-stream": {}}}}
		huma.Register(api, op, func(ctx context.Context, in *ByID) (*huma.StreamResponse, error) {
			a, file, err := s.Attachments.Open(ctx, in.ID, preview)
			if err != nil {
				return nil, answer(err)
			}
			return &huma.StreamResponse{Body: func(ctx huma.Context) {
				defer file.Close()
				r, w := humachi.Unwrap(ctx)
				serveFile(w, r, a, file, preview)
			}}, nil
		})
	}
}

func tooLarge(mb int64) error { return core.TooLarge("That file is over the %d MB limit.", mb) }

// serveFile sends a file that anyone may have made. Browsers show pictures and
// save everything else, and never run what is in it.
func serveFile(w http.ResponseWriter, r *http.Request, a attachments.Attachment, file io.ReadSeeker, preview bool) {
	h := w.Header()
	kind, how := a.Type, "attachment"
	if attachments.IsPicture(a.Type) {
		how = "inline"
	} else {
		kind = "application/octet-stream"
	}
	if preview {
		kind = "image/jpeg"
	}
	h.Set("Content-Type", kind)
	h.Set("Content-Disposition", mime.FormatMediaType(how, map[string]string{"filename": a.Name}))
	h.Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; sandbox")
	h.Set("Cross-Origin-Resource-Policy", "same-origin")
	h.Set("Cache-Control", "private, max-age=31536000, immutable") // a file never changes
	h.Set("ETag", `"`+string(a.ID)+`"`)
	http.ServeContent(w, r, "", time.Time{}, file)
}
