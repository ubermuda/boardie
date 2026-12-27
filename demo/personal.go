package main

import (
	"bytes"
	"compress/flate"
	"encoding/binary"
	"hash/crc32"
	"log/slog"
	"net/http"
	"strconv"
	"time"
)

// A page and the session say who somebody is, and are the same for everybody but for that. So
// Boardie makes them once, with these where it goes, and it is filled in for each visitor.
const (
	slotMe   = "\x00m"
	slotName = "\x00n"
)

// part is a text for everybody, and what comes after it.
type part struct {
	plain, small []byte
	slot         string // empty at the end
}

// mark puts the slot for who somebody is in an answer of Boardie.
func (b *boardie) mark(text []byte) []byte {
	if len(b.everybody) == 0 || bytes.Count(text, b.everybody) != 1 {
		slog.Warn("an answer doesn't say who it is for in the way that was expected")
		return text
	}
	return bytes.Replace(text, b.everybody, []byte(slotMe), 1)
}

func split(text []byte) (parts []part) {
	for {
		p := part{plain: text}
		at := bytes.IndexByte(text, 0)
		if at >= 0 {
			p.plain, p.slot, text = text[:at], string(text[at:at+2]), text[at+2:]
		}
		var small bytes.Buffer
		z, _ := flate.NewWriter(&small, flate.DefaultCompression)
		z.Write(p.plain)
		z.Flush() // without an end, and up to a whole byte, so that others can follow
		p.small = small.Bytes()
		if parts = append(parts, p); at < 0 {
			return parts
		}
	}
}

// fillIn returns the pieces of an answer for one visitor. All but the smallest are the same
// memory for everybody, however slowly they are taken.
func fillIn(parts []part, g *guest, zip bool) (out [][]byte) {
	if zip {
		out = append(out, []byte{0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff})
	}
	sum, size := uint32(0), 0
	add := func(plain []byte, small ...[]byte) {
		if !zip {
			out = append(out, plain)
			return
		}
		out = append(out, small...)
		sum = crc32.Update(sum, crc32.IEEETable, plain)
		size += len(plain)
	}
	for _, p := range parts {
		add(p.plain, p.small)
		switch p.slot {
		case slotMe:
			add(g.me, stored(0, len(g.me)), g.me)
		case slotName:
			add([]byte(g.name), stored(0, len(g.name)), []byte(g.name))
		}
	}
	if zip {
		end := binary.LittleEndian.AppendUint32(stored(1, 0), sum)
		out = append(out, binary.LittleEndian.AppendUint32(end, uint32(size)))
	}
	return out
}

// stored is the start of a piece of gzip that isn't compressed.
func stored(last byte, n int) []byte {
	b := binary.LittleEndian.AppendUint16([]byte{last}, uint16(n))
	return binary.LittleEndian.AppendUint16(b, ^uint16(n))
}

// personal answers with a page or the session, for one visitor.
func (f *filter) personal(w http.ResponseWriter, r *http.Request, g *guest, zip bool) {
	a := f.kept.get(r, http.HandlerFunc(f.pass))
	defer f.kept.done(a)
	a.splitting.Do(func() { a.parts = split(a.body.Bytes()) })
	for k, v := range a.header {
		w.Header()[k] = v
	}
	h := w.Header()
	h.Del("ETag")
	h.Set("Cache-Control", "no-store")
	h.Set("Vary", "Accept-Encoding, Cookie")
	if zip {
		h.Set("Content-Encoding", "gzip")
	}
	pieces, size := fillIn(a.parts, g, zip), 0
	for _, b := range pieces {
		size += len(b)
	}
	h.Set("Content-Length", strconv.Itoa(size))
	w.WriteHeader(a.status)
	for _, b := range pieces {
		if _, err := w.Write(b); err != nil {
			return
		}
	}
}

// remember gives a browser the token of its guest. It is gone when the browser is closed.
func (f *filter) remember(w http.ResponseWriter, r *http.Request, g *guest) {
	f.guests.mu.Lock()
	token := g.token
	f.guests.mu.Unlock()
	if c, err := r.Cookie(cookie); err == nil && c.Value == token {
		return
	}
	http.SetCookie(w, &http.Cookie{Name: cookie, Value: token, Path: "/", HttpOnly: true, SameSite: http.SameSiteLaxMode, Secure: r.Header.Get("X-Forwarded-Proto") == "https"})
}

// guest is who a request comes from.
func (f *filter) guest(r *http.Request, address string, page bool) *guest {
	return f.guests.who(r, address, page, time.Now())
}
