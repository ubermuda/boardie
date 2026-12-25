package config

import (
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// Both compose files pass the same settings on, apart from the database.
func TestComposeFilesAgree(t *testing.T) {
	setting := regexp.MustCompile(`(?m)^ +BOARDIE_\w+: .*$`)
	settings := func(name string) []string {
		b, err := os.ReadFile("../../" + name)
		if err != nil {
			t.Fatal(err)
		}
		return slices.DeleteFunc(setting.FindAllString(string(b), -1), func(s string) bool {
			return strings.Contains(s, "BOARDIE_DATABASE_URL")
		})
	}
	first, second := settings("compose.yaml"), settings("compose.sqlite.yaml")
	if len(first) == 0 || !slices.Equal(first, second) {
		t.Fatalf("the settings differ:\n%s\n\n%s", strings.Join(first, "\n"), strings.Join(second, "\n"))
	}
}
