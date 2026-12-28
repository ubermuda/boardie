package api

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestInTime(t *testing.T) {
	was := bodyTime
	paused := uploadPause
	bodyTime, uploadPause = 200*time.Millisecond, 800*time.Millisecond
	t.Cleanup(func() { bodyTime, uploadPause = was, paused })
	mux := http.NewServeMux()
	mux.HandleFunc("/read", func(w http.ResponseWriter, r *http.Request) {
		if _, err := io.ReadAll(r.Body); err != nil {
			w.WriteHeader(http.StatusRequestTimeout)
		}
	})
	mux.HandleFunc("/ignore", func(http.ResponseWriter, *http.Request) {})
	mux.HandleFunc("/upload", func(w http.ResponseWriter, r *http.Request) {
		keepMoving(w, r)
		b, err := io.ReadAll(r.Body)
		fmt.Fprint(w, len(b), err)
	})
	// An answer that goes on for longer than the limit.
	mux.HandleFunc("/long", func(w http.ResponseWriter, r *http.Request) {
		io.Copy(io.Discard, r.Body)
		select {
		case <-r.Context().Done():
			t.Error("the limit ended an answer")
		case <-time.After(3 * bodyTime):
			fmt.Fprint(w, "done")
		}
	})
	srv := httptest.NewServer(InTime(mux))
	t.Cleanup(srv.Close)

	// send starts a request of 5 bytes, and sends the rest of it after a while.
	send := func(t *testing.T, path, first, rest string) string {
		c, err := net.Dial("tcp", strings.TrimPrefix(srv.URL, "http://"))
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		fmt.Fprintf(c, "POST %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: 5\r\n\r\n%s", path, first)
		if rest != "" {
			time.Sleep(3 * bodyTime)
			io.WriteString(c, rest)
		}
		c.SetReadDeadline(time.Now().Add(10 * time.Second))
		b, err := io.ReadAll(c)
		if err != nil {
			t.Fatalf("the connection stayed open: %v", err)
		}
		return string(b)
	}
	for _, c := range []struct{ name, path, first, rest, want string }{
		{"a body that never comes", "/read", "1", "", " 408 "},
		{"a body nobody reads", "/ignore", "1", "", " 200 "},
		{"a slow upload", "/upload", "1", "2345", "5 <nil>"},
		{"an upload that stops", "/upload", "1", "", "i/o timeout"},
		{"a long answer", "/long", "12345", "", "done"},
	} {
		t.Run(c.name, func(t *testing.T) {
			if got := send(t, c.path, c.first, c.rest); !strings.Contains(got, c.want) {
				t.Fatalf("got %q, want %q", got, c.want)
			}
		})
	}
}
