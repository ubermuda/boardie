package app_test

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ubermuda/boardie/internal/config"
)

type attachment struct {
	ID, Name, Type string
	CardID         string
	Size           int64
	HasPreview     bool
}

func (c *client) upload(card, id, name string, data []byte) (int, attachment) {
	c.in.t.Helper()
	var body bytes.Buffer
	f := multipart.NewWriter(&body)
	if id != "" {
		f.WriteField("id", id)
	}
	w, _ := f.CreateFormFile("file", name)
	w.Write(data)
	f.Close()
	req := c.request("POST", "/api/v1/cards/"+card+"/attachments", nil)
	req.Body, req.ContentLength = io.NopCloser(&body), int64(body.Len())
	req.Header.Set("Content-Type", f.FormDataContentType())
	res, err := c.http.Do(req)
	if err != nil {
		c.in.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	var a attachment
	if res.StatusCode >= 300 {
		c.in.t.Logf("%s: %s", name, b)
	}
	json.Unmarshal(b, &a)
	return res.StatusCode, a
}

func picture(w, h int) []byte {
	m := image.NewNRGBA(image.Rect(0, 0, w, h))
	for x := range w {
		for y := range h {
			m.Set(x, y, color.NRGBA{uint8(x), uint8(y), 90, 255})
		}
	}
	var b bytes.Buffer
	png.Encode(&b, m)
	return b.Bytes()
}

// stored lists the files that are kept.
func stored(dir string) (all []string) {
	filepath.WalkDir(dir, func(p string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			all = append(all, p)
		}
		return nil
	})
	return all
}

func TestAttachments(t *testing.T) {
	var dir string
	in := start(t, func(c *config.Config) { dir = c.Files })
	owner := in.setUp()
	var b struct {
		ID    string
		Lists []thing
	}
	owner.ok("POST", "/api/v1/boards", obj{"name": "Files"}, &b)
	owner.ok("GET", "/api/v1/boards/"+b.ID, nil, &b)
	var made thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &made)
	card := made.ID

	stream := owner.follow("")
	id := "0198c0de-1111-7000-8000-000000000001"
	status, pic := owner.upload(card, id, `C:\photos\a "nice" dog.png`, picture(900, 600))
	if status != 200 || pic.ID != id || pic.Name != `a "nice" dog.png` || pic.Type != "image/png" || !pic.HasPreview {
		t.Fatalf("%d %+v", status, pic)
	}
	if e := next(t, stream); !strings.Contains(e.data, "attachment.created") || !strings.Contains(e.data, id) {
		t.Fatalf("%+v", e)
	}
	// The same ID again changes nothing.
	if status, _ := owner.upload(card, id, "other.png", []byte("x")); status != 409 {
		t.Fatalf("got %d", status)
	}
	_, page := owner.upload(card, "", "page.html", []byte("<html><script>alert(1)</script>"))
	if page.ID == "" || page.HasPreview {
		t.Fatalf("%+v", page)
	}
	if status, a := owner.upload(card, "", "broken.png", picture(300, 300)[:200]); status != 200 || a.HasPreview {
		t.Fatalf("a broken picture: %d %+v", status, a)
	}

	_, h, data := owner.send("GET", "/api/v1/attachments/"+id+"/file", nil)
	if !bytes.Equal(data, picture(900, 600)) || h.Get("Content-Type") != "image/png" || !strings.HasPrefix(h.Get("Content-Disposition"), "inline") {
		t.Fatalf("%v", h)
	}
	_, h, data = owner.send("GET", "/api/v1/attachments/"+id+"/preview", nil)
	small, err := jpeg.DecodeConfig(bytes.NewReader(data))
	if err != nil || small.Width != 480 || small.Height != 320 {
		t.Fatalf("%v %+v", err, small)
	}
	// Nothing in a file can run on the app's address.
	_, h, _ = owner.send("GET", "/api/v1/attachments/"+page.ID+"/file", nil)
	if h.Get("Content-Type") != "application/octet-stream" || !strings.HasPrefix(h.Get("Content-Disposition"), "attachment") ||
		h.Get("X-Content-Type-Options") != "nosniff" || !strings.Contains(h.Get("Content-Security-Policy"), "sandbox") {
		t.Fatalf("%v", h)
	}
	in.from(outside).fails(401, "GET", "/api/v1/attachments/"+id+"/file", nil)
	if status, _ := in.from(outside).upload(card, "", "x", nil); status != 401 {
		t.Fatalf("a stranger got %d", status)
	}
	if status, _ := owner.upload(card, "", "big", make([]byte, 1<<20+1)); status != 413 {
		t.Fatalf("too large got %d", status)
	}
	if status, _ := owner.upload(card, "", "huge", make([]byte, 3<<20)); status != 413 {
		t.Fatalf("far too large got %d", status)
	}

	// Agents.
	agent, _ := in.agent(owner, "Claude Code")
	m := agent.mcp("2026-07-28")
	var note attachment
	m.call("attach_file", obj{"cardId": card, "name": "notes.md", "text": "# Héllo"}, &note)
	if _, text := m.try("get_attachment", obj{"attachmentId": note.ID}); text != "# Héllo" {
		t.Fatalf("%q", text)
	}
	m.call("attach_file", obj{"cardId": card, "name": "dot.png", "base64": base64.StdEncoding.EncodeToString(picture(20, 20))}, nil)
	r, _ := m.try("get_attachment", obj{"attachmentId": id, "small": true})
	if c, ok := r.Content[0].(*mcp.ImageContent); !ok || c.MIMEType != "image/jpeg" || len(c.Data) < 1000 {
		t.Fatalf("%+v", r.Content)
	}
	var seen struct {
		Card        struct{ Attachments int }
		Attachments []attachment
		History     []struct{ Text string }
	}
	var listed struct{ Attachments []attachment }
	m.call("get_card", obj{"cardId": card}, &listed)
	owner.ok("GET", "/api/v1/cards/"+card, nil, &seen)
	if len(listed.Attachments) != 5 || len(seen.Attachments) != 5 || seen.Card.Attachments != 5 || seen.History[0].Text != "attached dot.png" {
		t.Fatalf("%+v", seen)
	}
	m.call("delete_attachment", obj{"attachmentId": note.ID}, nil)
	owner.ok("DELETE", "/api/v1/attachments/"+id, nil, nil)
	owner.fails(404, "GET", "/api/v1/attachments/"+id+"/file", nil)
	if n := len(stored(dir)); n != 4 { // page, broken picture, dot and its preview
		t.Fatalf("%d files: %v", n, stored(dir))
	}

	// Files of deleted cards go, and lost ones after a day. Others stay.
	lost, fresh, other := filepath.Join(dir, "attachments", "lost"), filepath.Join(dir, "attachments", "fresh"), filepath.Join(dir, "mine.txt")
	for _, f := range []string{lost, fresh, other} {
		os.WriteFile(f, []byte("x"), 0o600)
		if f != fresh {
			os.Chtimes(f, time.Now(), time.Now().Add(-48*time.Hour))
		}
	}
	if err := in.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	if n := len(stored(dir)); n != 6 {
		t.Fatalf("%d files: %v", n, stored(dir))
	}
	owner.ok("POST", "/api/v1/cards/"+card+"/archive", nil, nil)
	if status, _ := owner.upload(card, "", "x", []byte("x")); status != http.StatusConflict {
		t.Fatalf("on an archived card: %d", status)
	}
	owner.ok("DELETE", "/api/v1/cards/"+card, nil, nil)
	if err := in.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	if n := len(stored(dir)); n != 2 {
		t.Fatalf("%d files: %v", n, stored(dir))
	}
}
