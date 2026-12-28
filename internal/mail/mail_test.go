package mail

import (
	"bytes"
	"encoding/base64"
	"io"
	"mime"
	"mime/multipart"
	"mime/quotedprintable"
	netmail "net/mail"
	"regexp"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// parts returns what is in an email, by content type, and pictures by their ID.
func parts(t *testing.T, header string, body io.Reader, into map[string]string) {
	kind, params, err := mime.ParseMediaType(header)
	if err != nil || !strings.HasPrefix(kind, "multipart/") {
		t.Fatal(header, err)
	}
	r := multipart.NewReader(body, params["boundary"])
	for {
		p, err := r.NextRawPart()
		if err == io.EOF {
			return
		}
		if err != nil {
			t.Fatal(err)
		}
		if kind := p.Header.Get("Content-Type"); strings.HasPrefix(kind, "multipart/") {
			parts(t, kind, p, into)
			continue
		}
		var content io.Reader = quotedprintable.NewReader(p)
		if p.Header.Get("Content-Transfer-Encoding") == "base64" {
			content = base64.NewDecoder(base64.StdEncoding, p)
		}
		b, err := io.ReadAll(content)
		if err != nil {
			t.Fatal(err)
		}
		name, _, _ := strings.Cut(p.Header.Get("Content-Type"), ";")
		if id := p.Header.Get("Content-ID"); id != "" {
			name = strings.Trim(id, "<>")
		}
		into[name] = string(b)
	}
}

const home, link = "https://boardie.example.com", "https://boardie.example.com/reset#a-secret_1"

// written returns the parts of an email.
func written(t *testing.T, e core.Email) map[string]string {
	m, err := New(config.SMTP{Host: "localhost", Port: 25, From: "Boardie <boardie@example.com>"}, home)
	if err != nil {
		t.Fatal(err)
	}
	msg, err := m.message("sam@example.com", e)
	if err != nil {
		t.Fatal(err)
	}
	var raw bytes.Buffer
	if _, err := msg.WriteTo(&raw); err != nil {
		t.Fatal(err)
	}
	read, err := netmail.ReadMessage(&raw)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	parts(t, read.Header.Get("Content-Type"), read.Body, got)
	return got
}

func TestEmail(t *testing.T) {
	got := written(t, core.Email{Subject: "A title", Text: "Some <b>text", Button: "Go on", Link: link, Note: "A note"})

	want := "Some <b>text\n\nGo on:\n" + link + "\n\nA note\n\nSent by Boardie at " + home + "\n"
	if plain := strings.ReplaceAll(got["text/plain"], "\r\n", "\n"); strings.TrimSpace(plain) != strings.TrimSpace(want) {
		t.Errorf("plain text: %q", plain)
	}
	html := got["text/html"]
	for _, s := range []string{"A title</h1>", "Some &lt;b&gt;text", "Go on</a>", `href="` + link + `"`, "A note"} {
		if !strings.Contains(html, s) {
			t.Errorf("%s is missing in %s", s, html)
		}
	}
	// Every picture comes with the email, and nothing loads from a server.
	pictures := regexp.MustCompile(`src="([^"]*)"`).FindAllStringSubmatch(html, -1)
	if len(pictures) != 2 {
		t.Errorf("%d pictures", len(pictures))
	}
	for _, p := range pictures {
		id, ok := strings.CutPrefix(p[1], "cid:")
		if !ok || !strings.HasPrefix(got[id], "\x89PNG") {
			t.Errorf("no picture for %s", p[1])
		}
	}
	if s := regexp.MustCompile(`url\(|@import|<link|<script`).FindString(html); s != "" {
		t.Errorf("%s in the email", s)
	}
}

func TestEmailWithACode(t *testing.T) {
	got := written(t, core.Email{Subject: "A title", Text: "Some text", Button: "Go on", Link: link, Code: "012345", Note: "A note"})
	want := "Some text\n\nGo on:\n" + link + "\n\n" + orType + "\n012345\n\nA note\n\nSent by Boardie at " + home + "\n"
	if plain := strings.ReplaceAll(got["text/plain"], "\r\n", "\n"); strings.TrimSpace(plain) != strings.TrimSpace(want) {
		t.Errorf("plain text: %q", plain)
	}
	html := got["text/html"]
	if !strings.Contains(html, ">012345</p>") || strings.Contains(html, "If the button") || strings.Count(html, `href="`+link) != 1 {
		t.Error(html)
	}
}

// An email that only says something has no button, and one that somebody may not want a way out.
func TestEmailWithAnotherLink(t *testing.T) {
	no := home + "/join/abc?no"
	got := written(t, core.Email{Subject: "A title", Text: "Some text", Note: "A note", Other: "No thanks", OtherLink: no})
	want := "Some text\n\nA note\n\nNo thanks:\n" + no + "\n\nSent by Boardie at " + home + "\n"
	if plain := strings.ReplaceAll(got["text/plain"], "\r\n", "\n"); strings.TrimSpace(plain) != strings.TrimSpace(want) {
		t.Errorf("plain text: %q", plain)
	}
	html := got["text/html"]
	if !strings.Contains(html, `href="`+no+`"`) || !strings.Contains(html, ">No thanks</a>") || strings.Contains(html, "If the button") || strings.Count(html, "href=") != 2 {
		t.Error(html)
	}
}
