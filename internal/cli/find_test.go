package cli

import (
	"net/url"
	"testing"
)

func TestSameHost(t *testing.T) {
	for _, c := range []struct {
		a, b string
		same bool
	}{
		{"https://boardie.example.com/b/WEB-2", "https://boardie.example.com", true},
		{"http://Boardie.example.com:80/b/WEB-2", "https://boardie.example.com", true},
		{"https://boardie.example.com:443/b/WEB-2", "https://boardie.example.com", true},
		{"https://other.example.com/b/WEB-2", "https://boardie.example.com", false},
		{"http://localhost:8091/b/WEB-2", "http://localhost:8090", false},
		{"http://nas:8090/b/WEB-2", "https://nas", false},
	} {
		a, _ := url.Parse(c.a)
		b, _ := url.Parse(c.b)
		if sameHost(a, b) != c.same {
			t.Error(c.a, c.b)
		}
	}
}
