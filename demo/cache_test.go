package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestWhatABrowserHasIsItsOwn(t *testing.T) {
	c, asked := newCache(), 0
	get := func(has string) int {
		r := httptest.NewRequest("GET", "/icon.svg", nil)
		r.Header.Set("If-None-Match", has)
		w := httptest.NewRecorder()
		c.serve(w, r, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			asked++
			if r.Header.Get("If-None-Match") != "" {
				t.Error("one browser's own copy decides for the others")
			}
			w.Header().Set("ETag", `"a"`)
			w.Write([]byte("icon"))
		}))
		return w.Code
	}
	if got := []int{get(`W/"a"`), get(""), get(`"b"`)}; got[0] != 304 || got[1] != 200 || got[2] != 200 || asked != 1 {
		t.Errorf("got %v, asked %d times", got, asked)
	}
}
