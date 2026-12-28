package api

import (
	"context"
	"errors"
	"io"
	"mime"
	"mime/multipart"
	"net/http"
	"os"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humachi"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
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
		keepMoving(w, r)
		r.Body = http.MaxBytesReader(w, r.Body, upload.MaxBodyBytes)
		parts, _ := r.MultipartReader()
		next(huma.WithValue(ctx, formKey{}, uploadForm{parts, r.Body, w}))
	}}
	uploads := &room.Lanes{Most: 8, Wait: 30 * time.Second, Full: core.Busy("You’re sending 8 files already. Try again when one of them is done.")}
	add(api, upload, func(ctx context.Context, in *ByCard) (a attachments.Attachment, err error) {
		form := ctx.Value(formKey{}).(uploadForm)
		// The answer would wait for the rest of the file if the connection was used again.
		form.w.Header().Set("Connection", "close")
		// Before anything is read, so that only those who may add a file can take up room.
		if _, err := s.Boards.CheckCard(ctx, in.ID); err != nil {
			return a, err
		}
		leave, err := uploads.Enter(ctx, string(visitor(ctx).Actor.PersonID), 1)
		if err != nil {
			return a, err
		}
		defer leave()
		file, name, id, err := form.read(s.Config.MaxUploadMB)
		if file != nil {
			defer os.Remove(file.Name())
			defer file.Close()
		}
		if err != nil {
			return a, err
		}
		form.w.Header().Del("Connection")
		return s.Attachments.Add(ctx, in.ID, id, name, file)
	})
	// Only for the reference. The library would read all of the form if it knew before.
	api.OpenAPI().Paths[Prefix+upload.Path].Post.RequestBody = &huma.RequestBody{Content: map[string]*huma.MediaType{"multipart/form-data": {
		Schema: &huma.Schema{Type: "object", Required: []string{"file"}, Properties: map[string]*huma.Schema{
			"id":   {Type: "string", Description: "Choose the ID yourself"},
			"file": {Type: "string", Format: "binary", ContentEncoding: "binary", Extensions: map[string]any{"contentMediaType": "application/octet-stream"}},
		}},
		Encoding: map[string]*huma.Encoding{"id": {ContentType: "text/plain"}, "file": {ContentType: "application/octet-stream"}},
	}}}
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

// uploadForm is a form with a file. The file goes to the disk while it arrives. Go's own way
// to read a form can keep 10 MB of the other fields in memory, for each upload.
type uploadForm struct {
	parts *multipart.Reader
	body  io.Reader
	w     http.ResponseWriter
}

type formKey struct{}

var errNoFile = core.Invalid("Send a form with the file in the field “file”.")

// read returns the file, which the caller removes, also after an error.
func (u uploadForm) read(mostMB int64) (file *os.File, name string, id *core.ID, err error) {
	if u.parts == nil {
		return nil, "", nil, errNoFile
	}
	for {
		p, err := u.parts.NextPart()
		if err == io.EOF && file != nil {
			// Something can come after the form. The time limit only ends with the body.
			if _, err := io.Copy(io.Discard, u.body); err != nil {
				return file, "", nil, badForm(err, mostMB)
			}
			return file, name, id, nil
		}
		if err != nil {
			return file, "", nil, badForm(err, mostMB)
		}
		switch {
		case p.FormName() == "id":
			b, err := io.ReadAll(io.LimitReader(p, 100))
			if err != nil {
				return file, "", nil, badForm(err, mostMB)
			}
			if chosen := core.ID(b); chosen != "" {
				id = &chosen
			}
		case p.FormName() == "file" && p.FileName() != "" && file == nil:
			if file, err = os.CreateTemp("", "upload-"); err != nil {
				return nil, "", nil, err
			}
			// It stays there until it is closed, also when the server stops before that. Only
			// Windows doesn't allow it yet, so whoever closes it removes it too.
			os.Remove(file.Name())
			name = p.FileName()
			// What can't be written is our problem, and what can't be read is theirs.
			if _, err := io.Copy(file, reading{p}); err != nil {
				var theirs *readError
				if errors.As(err, &theirs) {
					err = badForm(theirs.error, mostMB)
				}
				return file, "", nil, err
			}
		}
	}
}

func badForm(err error, mostMB int64) error {
	var large *http.MaxBytesError
	if errors.As(err, &large) {
		return tooLarge(mostMB)
	}
	if errors.Is(err, os.ErrDeadlineExceeded) {
		return core.Invalid("The file stopped arriving, or came too slowly, so it wasn’t saved. Try again.")
	}
	return errNoFile
}

type (
	reading   struct{ io.Reader }
	readError struct{ error }
)

func (r reading) Read(b []byte) (int, error) {
	n, err := r.Reader.Read(b)
	if err != nil && err != io.EOF {
		err = &readError{err}
	}
	return n, err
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
