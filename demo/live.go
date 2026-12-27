package main

import (
	"bufio"
	"bytes"
	"compress/flate"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// All visitors are the same agent to Boardie, so they all hear the same. Boardie sends it
// once, and live passes it on. A visitor then costs little more than a connection.
type live struct {
	b       *boardie
	used    *traffic
	changed func() // called when something may have changed

	mu        sync.Mutex
	followers map[*follower]struct{}
	version   string
	start     int64  // the last event of the board as it was made
	last      int64  // the last event so far
	recent    []news // all since the start, or the last ones
	said      time.Time
	waiting   string // that somebody is on the board now, which goes with their first change
}

// news is one message, ready to be sent.
type news struct {
	seq         int64
	plain, gzip []byte
}

type follower struct {
	conn net.Conn
	raw  syscall.RawConn
	gzip bool
	cost price
	done func()
}

const (
	kept  = 1000 // events
	quiet = 15 * time.Second
	// About what the network adds to each message.
	perSend = 80
	// More than this at once doesn't fit in a connection. Loading the board again is less.
	mostMissed = 64 << 10 // bytes
)

func newLive(b *boardie, used *traffic) *live {
	return &live{b: b, used: used, changed: func() {}, followers: map[*follower]struct{}{}, start: -1, last: -1}
}

// message puts a text in the form in which it goes to everybody. Each is compressed on its own,
// because visitors come at different moments.
func message(seq int64, text string) news {
	var small bytes.Buffer
	z, _ := flate.NewWriter(&small, flate.BestCompression)
	z.Write([]byte(text))
	z.Flush() // without an end, so that others can follow
	return news{seq: seq, plain: chunk([]byte(text)), gzip: chunk(small.Bytes())}
}

func chunk(b []byte) []byte { return fmt.Appendf(nil, "%x\r\n%s\r\n", len(b), b) }

var (
	ping   = message(0, "event: ping\ndata: {}\n\n")
	zipped = chunk([]byte{0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff})
)

// run follows Boardie until ctx ends.
func (l *live) run(ctx context.Context) {
	go l.watchTraffic(ctx)
	go func() {
		for t := time.NewTicker(time.Second); ; {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				l.mu.Lock()
				if time.Since(l.said) >= quiet {
					l.tell(ping)
				}
				l.mu.Unlock()
			}
		}
	}()
	for ctx.Err() == nil {
		if err := l.b.wait(ctx); err == nil {
			err = l.follow(ctx)
			if ctx.Err() == nil && err != nil {
				slog.Warn("following the board failed, trying again", "error", err)
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func (l *live) follow(ctx context.Context) error {
	l.mu.Lock()
	after := l.last
	l.mu.Unlock()
	req, err := http.NewRequestWithContext(ctx, "GET", fmt.Sprintf("http://%s/api/v1/events?after=%d", inside, after), nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+l.b.key)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("events: %d", res.StatusCode)
	}
	in := bufio.NewReader(res.Body)
	for {
		var text strings.Builder
		var kind string
		var data []byte
		var seq int64
		for {
			line, err := in.ReadBytes('\n')
			if err != nil {
				return nil // it starts again, or stops
			}
			if len(line) == 1 {
				break
			}
			text.Write(line)
			name, value, _ := bytes.Cut(bytes.TrimSpace(line), []byte(": "))
			switch string(name) {
			case "event":
				kind = string(value)
			case "id":
				seq, _ = strconv.ParseInt(string(value), 10, 64)
			case "data":
				data = value
			}
		}
		text.WriteByte('\n')
		switch kind {
		case "ping":
			l.hello(data)
		case "change":
			var v struct{ Type string }
			if json.Unmarshal(data, &v) == nil && v.Type == "board.shared" {
				l.hold(seq, text.String())
				break
			}
			l.change(message(seq, l.held()+text.String()))
		case "reset":
			var v struct{ Seq int64 }
			if err := json.Unmarshal(data, &v); err != nil {
				return err
			}
			l.again(v.Seq)
		}
	}
}

// hello is what Boardie says first: its version, and at the very first time where it starts.
func (l *live) hello(data []byte) {
	var v struct {
		Seq     int64
		Version string
	}
	if json.Unmarshal(data, &v) != nil || v.Version == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.version = v.Version
	if l.last < 0 {
		l.start, l.last = v.Seq, v.Seq
	}
}

func (l *live) newest() int64 {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.last
}

// hold keeps a message for the next one, because two take twice as long to send to everybody.
func (l *live) hold(seq int64, text string) {
	l.changed()
	l.mu.Lock()
	defer l.mu.Unlock()
	l.last = seq
	l.waiting += text
}

func (l *live) held() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	s := l.waiting
	l.waiting = ""
	return s
}

func (l *live) change(n news) {
	l.changed()
	l.mu.Lock()
	defer l.mu.Unlock()
	l.last = n.seq
	if l.recent = append(l.recent, n); len(l.recent) > kept {
		l.recent = append([]news(nil), l.recent[len(l.recent)-kept/2:]...)
	}
	l.tell(n)
}

// again tells everybody to load the board again, because it is back as it was at an event.
func (l *live) again(seq int64) {
	l.changed()
	l.mu.Lock()
	defer l.mu.Unlock()
	l.last, l.recent, l.waiting = seq, nil, ""
	l.tell(reset(seq))
}

// back is called when the board has been put back, before anybody can change it again.
func (l *live) back() {
	l.mu.Lock()
	start, same := l.start, l.last == l.start
	l.mu.Unlock()
	if !same {
		l.again(start)
	}
}

func reset(seq int64) news {
	return message(seq, fmt.Sprintf("event: reset\ndata: {\"seq\":%d}\n\n", seq))
}

// tell sends a message to everybody. Whoever hasn't taken the ones before is let go, and
// comes back for them.
func (l *live) tell(n news) {
	l.said = time.Now()
	sent := map[price]int{}
	for f := range l.followers {
		b := f.pick(n)
		sent[f.cost] += len(b) + perSend
		if !f.send(b) {
			delete(l.followers, f)
			f.conn.Close()
		}
	}
	for p, n := range sent {
		l.used.add(n, p)
	}
}

// watchTraffic lets everybody go when the traffic of this month is used up.
func (l *live) watchTraffic(ctx context.Context) {
	for t := time.NewTicker(time.Second); ; {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if !l.used.over() {
				continue
			}
			l.mu.Lock()
			for f := range l.followers {
				delete(l.followers, f)
				f.conn.Close()
			}
			l.mu.Unlock()
		}
	}
}

func (f *follower) pick(n news) []byte {
	if f.gzip {
		return n.gzip
	}
	return n.plain
}

// send never waits: what doesn't fit in the connection right now, doesn't go.
func (f *follower) send(b []byte) bool {
	n, failed := 0, error(nil)
	if err := f.raw.Write(func(fd uintptr) bool {
		n, failed = syscall.Write(int(fd), b)
		return true
	}); err != nil || failed != nil {
		return false
	}
	return n == len(b)
}

// join answers a visitor who wants to follow the board, and keeps the connection.
func (l *live) join(w http.ResponseWriter, r *http.Request, paid func(int), done func()) error {
	after, err := strconv.ParseInt(r.Header.Get("Last-Event-ID"), 10, 64)
	if err != nil {
		if after, err = strconv.ParseInt(r.URL.Query().Get("after"), 10, 64); err != nil {
			after = -1
		}
	}
	conn, _, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return err
	}
	conn.SetDeadline(noDeadline)
	c, ok := conn.(syscall.Conn)
	if !ok {
		conn.Close()
		return fmt.Errorf("a connection of another kind: %T", conn)
	}
	raw, err := c.SyscallConn()
	if err != nil {
		conn.Close()
		return err
	}
	f := &follower{conn: conn, raw: raw, gzip: strings.Contains(r.Header.Get("Accept-Encoding"), "gzip"), cost: priceFor(r), done: done}
	head := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Accel-Buffering: no\r\nX-Content-Type-Options: nosniff\r\nX-Robots-Tag: noindex, nofollow, noarchive\r\nVary: Accept-Encoding\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n"
	if f.gzip {
		head += "Content-Encoding: gzip\r\n"
	}
	first := []byte(head + "\r\n")
	if f.gzip {
		first = append(first, zipped...)
	}
	// The page can know of a change a moment before it is heard of here.
	for end := time.Now().Add(300 * time.Millisecond); after > l.newest() && time.Now().Before(end); {
		time.Sleep(5 * time.Millisecond)
	}
	l.mu.Lock()
	first = append(first, f.pick(message(0, fmt.Sprintf("event: ping\ndata: {\"seq\":%d,\"version\":%q}\n\n", l.last, l.version)))...)
	missed := l.recent
	for len(missed) > 0 && missed[0].seq <= after {
		missed = missed[1:]
	}
	oldest := l.start // everything after this one is still here
	if len(l.recent) >= kept/2 {
		oldest = l.recent[0].seq - 1
	}
	size := 0
	for _, n := range missed {
		size += len(f.pick(n))
	}
	switch {
	case after < 0:
	case after > l.last, after < oldest, size > mostMissed:
		first = append(first, f.pick(reset(l.last))...)
	default:
		for _, n := range missed {
			first = append(first, f.pick(n)...)
		}
	}
	paid(len(first))
	joined := f.send(first)
	if joined {
		l.followers[f] = struct{}{}
	}
	l.mu.Unlock()
	if !joined {
		conn.Close()
		done()
		return nil
	}
	go f.watch(l)
	return nil
}

// watch waits until the visitor is gone. Nothing else is ever sent this way.
func (f *follower) watch(l *live) {
	var b [1]byte
	f.conn.Read(b[:])
	l.mu.Lock()
	delete(l.followers, f)
	l.mu.Unlock()
	f.conn.Close()
	f.done()
}
