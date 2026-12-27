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
	"math/rand/v2"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/database"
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
	kept, trash := filepath.Join(dir, "attachments"), filepath.Join(dir, "trash")
	count := func(files, gone int) {
		t.Helper()
		if len(stored(kept)) != files || len(stored(trash)) != gone {
			t.Fatalf("want %d files and %d in the trash: %v", files, gone, stored(dir))
		}
	}
	// The page, the broken picture, the dot and its preview are left. The picture, its
	// preview and the note are gone.
	count(4, 3)

	// Files of deleted cards go, and lost ones after a day. Others stay.
	own := filepath.Dir(stored(kept)[0])
	lost, fresh, unknown, other := filepath.Join(own, "lost"), filepath.Join(own, "fresh"), filepath.Join(kept, "unknown"), filepath.Join(dir, "mine.txt")
	for _, f := range []string{lost, fresh, unknown, other} {
		os.WriteFile(f, []byte("x"), 0o600)
		if f != fresh {
			age(t, f, 48*time.Hour)
		}
	}
	if err := in.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	count(6, 4)
	owner.ok("POST", "/api/v1/cards/"+card+"/archive", nil, nil)
	if status, _ := owner.upload(card, "", "x", []byte("x")); status != http.StatusConflict {
		t.Fatalf("on an archived card: %d", status)
	}
	owner.ok("DELETE", "/api/v1/cards/"+card, nil, nil)
	if err := in.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	count(2, 8) // fresh and unknown are left

	// The trash is emptied after 30 days.
	for i, f := range stored(trash) {
		age(t, f, time.Duration(29+2*(i%2))*24*time.Hour)
	}
	if err := in.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	count(2, 4)
	if _, err := os.Stat(other); err != nil {
		t.Fatal(err)
	}
}

// MCP needs a whole file in memory, so there it can't be as large as elsewhere.
// Only people on a board get its files, whatever ID they ask for.
func TestFilesOfOthers(t *testing.T) {
	in, owner := trusting(t)
	b := owner.board("Private")
	var made thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &made)
	status, a := owner.upload(made.ID, "", "dog.png", picture(900, 600))
	if status != 200 {
		t.Fatal(status)
	}
	linda := in.linda()
	file := "/api/v1/attachments/" + a.ID
	see := func(want int) {
		t.Helper()
		for _, path := range []string{file + "/file", file + "/preview"} {
			if status, _, _ := linda.send("GET", path, nil); status != want {
				t.Fatalf("%s: got %d, want %d", path, status, want)
			}
		}
	}
	see(404)
	linda.fails(404, "DELETE", file, nil)
	person := "/api/v1/boards/" + b.Board.ID + "/people/" + linda.session().Person.ID
	owner.ok("PUT", person, obj{"role": "read"}, nil)
	see(200)
	linda.fails(403, "DELETE", file, nil)
	owner.ok("DELETE", person, nil, nil)
	see(404)
}

func TestLargeFilesOverMCP(t *testing.T) {
	const most = 3 << 20
	in := start(t, func(c *config.Config) { c.MaxUploadMB = 25 })
	owner := in.setUp()
	var b struct {
		ID    string
		Lists []thing
	}
	owner.ok("POST", "/api/v1/boards", obj{"name": "Files"}, &b)
	owner.ok("GET", "/api/v1/boards/"+b.ID, nil, &b)
	var card thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &card)
	var v struct{ Key string }
	owner.ok("POST", "/api/v1/agents", obj{"name": "Reader", "readOnly": true}, &v)
	reader := in.withKey(v.Key)
	data := bytes.Repeat([]byte{0, 1, 2, 3}, most/4+1)
	_, fits := owner.upload(card.ID, "", "fits.bin", data[:most])
	_, large := owner.upload(card.ID, "", "large.bin", data)
	noise := image.NewNRGBA(image.Rect(0, 0, 1100, 1100))
	rand.NewChaCha8([32]byte{}).Read(noise.Pix)
	var photo bytes.Buffer
	png.Encode(&photo, noise)
	_, pic := owner.upload(card.ID, "", "large.png", photo.Bytes())
	if photo.Len() <= most || !pic.HasPreview {
		t.Fatalf("%d bytes, %+v", photo.Len(), pic)
	}

	for _, version := range []string{"2026-07-28", "2025-11-25"} {
		m := reader.mcp(version)
		r, text := m.try("get_attachment", obj{"attachmentId": fits.ID})
		if c, ok := r.Content[0].(*mcp.EmbeddedResource); !ok || !bytes.Equal(c.Resource.Blob, data[:most]) {
			t.Fatalf("the largest that fits: %s", text)
		}
		m.fails("boardie file get "+large.ID, "get_attachment", obj{"attachmentId": large.ID})
		m.fails("small set to true", "get_attachment", obj{"attachmentId": pic.ID})
		if r, text := m.try("get_attachment", obj{"attachmentId": pic.ID, "small": true}); r.IsError {
			t.Fatal(text)
		}
		// The address in the answer works with the same key.
		_, text = m.try("get_attachment", obj{"attachmentId": large.ID})
		address := regexp.MustCompile(regexp.QuoteMeta(in.url) + `(\S+)`).FindStringSubmatch(text)
		if address == nil {
			t.Fatalf("no address in %q", text)
		}
		if status, _, got := reader.send("GET", address[1], nil); status != 200 || !bytes.Equal(got, data) {
			t.Fatalf("%s: %d", address[1], status)
		}
	}

	agent, _ := in.agent(owner, "Claude Code")
	m := agent.mcp("2026-07-28")
	m.call("attach_file", obj{"cardId": card.ID, "name": "fits.bin", "base64": base64.StdEncoding.EncodeToString(data[:most])}, nil)
	m.fails("boardie file add", "attach_file", obj{"cardId": card.ID, "name": "large.txt", "text": strings.Repeat("a", most+1)})

	// Several calls in one message would get around it.
	call := obj{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": obj{"name": "list_boards", "arguments": obj{}}}
	agent.head = map[string]string{"Accept": "application/json, text/event-stream"}
	agent.ok("POST", "/mcp", call, nil)
	agent.fails(400, "POST", "/mcp", []any{call, call})
}

// The other fields of the form never count as much as the file.
func TestOddUploads(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	in := start(t)
	owner := in.setUp()
	var b struct {
		ID    string
		Lists []thing
	}
	owner.ok("POST", "/api/v1/boards", obj{"name": "Files"}, &b)
	owner.ok("GET", "/api/v1/boards/"+b.ID, nil, &b)
	var card thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &card)
	at := "/api/v1/cards/" + card.ID + "/attachments"
	if status, a := owner.upload(card.ID, "", "empty.txt", nil); status != 200 || a.Size != 0 || a.Name != "empty.txt" {
		t.Fatalf("%d %+v", status, a)
	}
	if status, _ := owner.upload(card.ID, strings.Repeat("a", 500_000), "x.txt", []byte("x")); status != 422 {
		t.Fatalf("a long ID got %d", status)
	}
	if status, _ := owner.upload("0198c0de-1111-7000-8000-000000000009", "", "x.txt", []byte("x")); status != 404 {
		t.Fatalf("without a card got %d", status)
	}
	owner.fails(422, "POST", at, obj{"file": "x"})
	for name, body := range map[string]string{
		"no file":  "--x\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n\r\n--x--\r\n",
		"cut off":  "--x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a\"\r\n\r\nabc",
		"no parts": "nothing",
	} {
		req := owner.request("POST", at, nil)
		req.Body, req.ContentLength = io.NopCloser(strings.NewReader(body)), int64(len(body))
		req.Header.Set("Content-Type", "multipart/form-data; boundary=x")
		res, err := owner.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		said, _ := io.ReadAll(res.Body)
		res.Body.Close()
		if res.StatusCode != 422 || !strings.Contains(string(said), "the field “file”") {
			t.Fatalf("%s: %d %s", name, res.StatusCode, said)
		}
	}
	if left, _ := filepath.Glob(filepath.Join(os.TempDir(), "upload-*")); len(left) > 0 {
		t.Fatalf("still there: %v", left)
	}
}

func age(t *testing.T, file string, by time.Duration) {
	t.Helper()
	if err := os.Chtimes(file, time.Now(), time.Now().Add(-by)); err != nil {
		t.Fatal(err)
	}
}

// Two databases with the same files: an empty one that was started by mistake, or the
// old one after a move.
func TestFilesOfAnotherDatabase(t *testing.T) {
	var dir, address string
	first := start(t, func(c *config.Config) { dir, address = c.Files, c.Database })
	owner := first.setUp()
	card := func(c *client) string {
		var b struct {
			ID    string
			Lists []thing
		}
		c.ok("POST", "/api/v1/boards", obj{"name": "Files"}, &b)
		c.ok("GET", "/api/v1/boards/"+b.ID, nil, &b)
		var made thing
		c.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &made)
		return made.ID
	}
	id := card(owner)
	_, old := owner.upload(id, "", "old.png", picture(500, 500))
	_, removed := owner.upload(id, "", "removed.txt", []byte("removed"))
	// As it was kept before 0.13, without the ID of the install.
	db, err := database.Open(t.Context(), address)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err := db.Load(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	var key string
	if err := tx.QueryRowContext(t.Context(), "SELECT file_key FROM attachments WHERE id = $1", removed.ID).Scan(&key); err != nil {
		t.Fatal(err)
	}
	flat := "attachments/" + filepath.Base(key)
	if _, err := tx.ExecContext(t.Context(), "UPDATE attachments SET file_key = $1 WHERE id = $2", flat, removed.ID); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(dir, key), filepath.Join(dir, flat)); err != nil {
		t.Fatal(err)
	}

	same := func(c *config.Config) { c.Files = dir }
	sweep := func(in *install) {
		t.Helper()
		for _, f := range stored(dir) {
			age(t, f, 48*time.Hour)
		}
		if err := in.app.Files.Sweep(t.Context()); err != nil {
			t.Fatal(err)
		}
	}
	there := func(c *client, a attachment) {
		t.Helper()
		for _, what := range []string{"file", "preview"} {
			if what == "file" || a.HasPreview {
				if status, _, _ := c.send("GET", "/api/v1/attachments/"+a.ID+"/"+what, nil); status != 200 {
					t.Fatalf("the %s of %s is gone: %d", what, a.Name, status)
				}
			}
		}
	}

	empty := start(t, same)
	sweep(empty)
	there(owner, old)
	there(owner, removed)
	// Also when that one is used, neither touches what the other added.
	stranger := empty.setUp()
	_, theirs := stranger.upload(card(stranger), "", "theirs.txt", []byte("theirs"))
	sweep(first)
	sweep(empty)
	there(owner, old)
	there(stranger, theirs)

	// Moved to another database, with one more file since.
	var target string
	made := start(t, same, func(c *config.Config) { target = c.Database })
	to, err := database.Open(t.Context(), target)
	if err != nil {
		t.Fatal(err)
	}
	defer to.Close()
	if _, err := database.Copy(t.Context(), db, to); err != nil {
		t.Fatal(err)
	}
	moved := made.from(outside)
	moved.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	_, added := moved.upload(id, "", "added.png", picture(500, 500))
	sweep(first)
	sweep(made)
	there(moved, old)
	there(moved, added)
	// What is removed in the old one comes back for the new one, which still has it.
	owner.ok("DELETE", "/api/v1/attachments/"+old.ID, nil, nil)
	owner.ok("DELETE", "/api/v1/attachments/"+removed.ID, nil, nil)
	if err := made.app.Files.Sweep(t.Context()); err != nil {
		t.Fatal(err)
	}
	for _, a := range []attachment{old, removed, added} {
		there(moved, a)
	}
}

// What is left of something deleted must not turn up in something new with the same ID.
func TestDeletedIDsAreNotUsedAgain(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	board, card := "0198c0de-2222-7000-8000-000000000001", "0198c0de-2222-7000-8000-000000000002"
	remove := func(path string) {
		owner.ok("POST", path+"/archive", nil, nil)
		owner.ok("DELETE", path, nil, nil)
	}
	status := func(path string, body any) int { n, _, _ := owner.send("POST", path, body); return n }

	var other struct{ ID string }
	owner.ok("POST", "/api/v1/boards", map[string]any{"name": "Other"}, &other)
	var b struct{ Lists []struct{ ID string } }
	owner.ok("GET", "/api/v1/boards/"+other.ID, nil, &b)
	cards := "/api/v1/lists/" + b.Lists[0].ID + "/cards"
	owner.ok("POST", cards, map[string]any{"id": card, "title": "Secret"}, nil)
	owner.upload(card, "", "secret.txt", []byte("secret"))
	again := func(path string, body any, want string) {
		if n, _, got := owner.send("POST", path, body); n != 409 || !strings.Contains(string(got), want) {
			t.Errorf("%s again: %d %s", path, n, got)
		}
	}
	again(cards, map[string]any{"id": card, "title": "Again"}, "That card already exists.")
	remove("/api/v1/cards/" + card)
	if n := status(cards, map[string]any{"id": card, "title": "New"}); n != 409 {
		var v struct{ Attachments []struct{ Name string } }
		owner.ok("GET", "/api/v1/cards/"+card, nil, &v)
		t.Errorf("a card: %d, with %v", n, v)
	}

	owner.ok("POST", "/api/v1/boards", map[string]any{"id": board, "name": "Secret plans"}, nil)
	again("/api/v1/boards", map[string]any{"id": board, "name": "Again"}, "That board already exists.")
	remove("/api/v1/boards/" + board)
	if n := status("/api/v1/boards", map[string]any{"id": board, "name": "New"}); n != 409 {
		var v struct{ Events []struct{ Did []string } }
		owner.ok("GET", "/api/v1/boards/"+board+"/activity", nil, &v)
		t.Errorf("a board: %d, with %v", n, v)
	}

	// An ID that was never used is fine.
	owner.ok("POST", "/api/v1/boards", map[string]any{"id": "0198c0de-2222-7000-8000-000000000003", "name": "New"}, nil)
	owner.ok("POST", cards, map[string]any{"id": "0198c0de-2222-7000-8000-000000000004", "title": "New"}, nil)
}

// Whoever may not add a file hears it at once, instead of when all of it is there.
func TestUploadsAreCheckedFirst(t *testing.T) {
	in, owner := trusting(t)
	linda := in.linda()
	b := owner.board("Files")
	var card thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", map[string]any{"title": "Card"}, &card)
	owner.ok("PUT", "/api/v1/boards/"+b.Board.ID+"/people/"+linda.session().Person.ID, obj{"role": "read"}, nil)
	for want, c := range map[int]*client{403: linda, 404: owner} {
		id := card.ID
		if want == 404 {
			id = "0198c0de-3333-7000-8000-000000000001"
		}
		r, w := io.Pipe()
		t.Cleanup(func() { w.Close() })
		req := c.request("POST", "/api/v1/cards/"+id+"/attachments", nil)
		req.Body, req.ContentLength = r, 1000
		req.Header.Set("Content-Type", "multipart/form-data; boundary=x")
		go io.WriteString(w, "--x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\nhalf")
		got := make(chan int, 1)
		go func() {
			if res, err := c.http.Do(req); err == nil {
				res.Body.Close()
				got <- res.StatusCode
			}
		}()
		select {
		case n := <-got:
			if n != want {
				t.Errorf("got %d, want %d", n, want)
			}
		case <-time.After(3 * time.Second):
			t.Errorf("it waits for the rest of a file that it won't take (%d)", want)
		}
	}
}

func TestPagesHaveTheSameLimit(t *testing.T) {
	in := start(t, func(c *config.Config) { c.RequestsLimit = 30 })
	owner := in.setUp()
	owner.board("Plans")
	bot, _ := in.agent(owner, "Codex")
	for name, c := range map[string]*client{"an agent": bot, "a person": owner} {
		if n, _, page := c.send("GET", "/b/PLANS", nil); n != 200 || !bytes.Contains(page, []byte("Plans")) {
			t.Errorf("%s gets %d", name, n)
		}
		last := 0
		for range 40 {
			last, _, _ = c.send("GET", "/", nil)
		}
		if last != 429 {
			t.Errorf("no limit for %s: %d", name, last)
		}
	}
}
