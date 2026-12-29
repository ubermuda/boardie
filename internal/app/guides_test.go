package app_test

import (
	"io"
	"net/http"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/cli"
)

func read(t *testing.T, address string) string {
	t.Helper()
	res, err := http.Get(address)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 || !strings.HasPrefix(res.Header.Get("Content-Type"), "text/markdown") {
		t.Fatalf("%s: %s %s", address, res.Status, b)
	}
	return string(b)
}

var (
	inText = regexp.MustCompile("`(boardie [^`]+)`")
	word   = regexp.MustCompile(`"[^"]*"|\S+`)
)

// What the guides and the help tell people and agents to run has to work.
func TestCommandsInGuides(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	owner.ok("POST", "/api/v1/boards", obj{"name": "Secret plans"}, nil)
	var examples string
	valid := cli.Valid
	if program := os.Getenv("BOARDIE_TEST_CLI"); program != "" {
		data, err := exec.Command(program, "--examples").Output()
		if err != nil {
			t.Fatal(err)
		}
		examples = string(data)
		valid = func(args []string) error {
			return exec.Command(program, append([]string{"--validate"}, args...)...).Run()
		}
	} else {
		examples = cli.Examples()
	}
	texts := map[string]string{"the help": examples}
	s := read(t, in.url+"/agents.md")
	if !strings.Contains(s, in.url) || !strings.Contains(s, "/skills/boardie/SKILL.md\n") || strings.Contains(s, "{{") || strings.Contains(s, "Secret") || strings.Contains(s, email) {
		t.Errorf("/agents.md is wrong:\n%s", s)
	}
	texts["/agents.md"] = s
	for _, p := range []string{"skills/boardie/SKILL.md", "docs/cli.md", "docs/agents.md"} {
		b, err := os.ReadFile("../../" + p)
		if err != nil {
			t.Fatal(err)
		}
		texts[p] = string(b)
	}
	for where, s := range texts {
		var lines []string
		for _, l := range strings.Split(s, "\n") {
			if l = strings.TrimSpace(l); strings.HasPrefix(l, "boardie ") {
				lines = append(lines, l)
			}
		}
		for _, m := range inText.FindAllStringSubmatch(strings.ReplaceAll(s, "\n", " "), -1) {
			lines = append(lines, m[1])
		}
		n := 0
		for _, l := range lines {
			l, _, _ = strings.Cut(l, " < ")
			var args []string
			for _, w := range word.FindAllString(l, -1)[1:] {
				args = append(args, strings.Trim(w, `"`))
			}
			// Text may name a command without what it works on.
			err := valid(args)
			if err != nil && len(args) == 2 && valid(append(args, "x")) == nil {
				err = nil
			}
			if err != nil {
				t.Errorf("%s says %q: %v", where, l, err)
			}
			n++
		}
		if n == 0 && where != "docs/agents.md" {
			t.Errorf("no commands found in %s", where)
		}
	}
	if valid([]string{"card", "add", "x", "--lisst", "y"}) == nil || valid([]string{"card", "create", "x"}) == nil {
		t.Error("wrong commands are not noticed")
	}
}
