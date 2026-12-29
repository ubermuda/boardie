package app_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/cli"
)

type output struct {
	code      int
	out, errs string
}

// Exercise the installed binary when testing Zig, including stdin, environment,
// streaming output, concurrent logins, and process exit codes.
func runCLI(ctx context.Context, version string, args []string, in io.Reader, out, errs io.Writer) int {
	program := os.Getenv("BOARDIE_TEST_CLI")
	if program == "" {
		return cli.Run(ctx, version, args, in, out, errs)
	}
	cmd := exec.CommandContext(ctx, program, args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = in, out, errs
	if err := cmd.Run(); err != nil {
		if exit, ok := err.(*exec.ExitError); ok {
			return exit.ExitCode()
		}
		fmt.Fprintln(errs, err)
		return 1
	}
	return 0
}

// boardie runs the command line tool.
func boardie(in string, args ...string) output {
	var out, errs bytes.Buffer
	code := runCLI(context.Background(), "test", args, strings.NewReader(in), &out, &errs)
	return output{code, out.String(), errs.String()}
}

func worked(t *testing.T, in string, args ...string) string {
	t.Helper()
	o := boardie(in, args...)
	if o.code != 0 {
		t.Fatalf("boardie %q: %d %s", args, o.code, o.errs)
	}
	return o.out
}

func refused(t *testing.T, code int, says string, args ...string) {
	t.Helper()
	if o := boardie("", args...); o.code != code || !strings.Contains(o.errs, says) {
		t.Fatalf("boardie %q: %d %s, wanted %d %s", args, o.code, o.errs, code, says)
	}
}

func made(t *testing.T, args ...string) string {
	t.Helper()
	var v struct{ ID string }
	if err := json.Unmarshal([]byte(worked(t, "", append(args, "--json")...)), &v); err != nil || v.ID == "" {
		t.Fatal(args, err)
	}
	return v.ID
}

func cliHome(t *testing.T) string {
	dir := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", dir)
	for _, k := range []string{"BOARDIE_URL", "BOARDIE_KEY", "BOARDIE_BOARD"} {
		t.Setenv(k, "")
	}
	return filepath.Join(dir, "boardie", "login.json")
}

func TestCommandLine(t *testing.T) {
	in := start(t)
	you := in.setUp()
	script, _ := in.agent(you, "Script")
	cliHome(t)
	refused(t, 4, "Sign in first", "board", "list")
	t.Setenv("BOARDIE_URL", in.url)
	refused(t, 4, "not signed in", "board", "list")
	t.Setenv("BOARDIE_KEY", script.key)

	worked(t, "", "board", "add", "Website", "--list", "To do", "--list", "Doing", "--list", "Done")
	worked(t, "", "board", "add", "House", "--list", "Doing", "--list", "Paint")
	refused(t, 3, "More than one list", "card", "add", "Fix login", "--list", "Doing")
	refused(t, 3, "There is no list", "card", "add", "Fix login", "--list", "Nope")
	card := made(t, "card", "add", "Fix login", "--list", "doing", "--board", "website")
	worked(t, "one\ntwo\n", "card", "add", "Second", "-l", "Doing", "-b", "Website", "-d", "-")
	// Cards are found on any board, and what follows is looked up on the same one.
	worked(t, "", "card", "move", "Second", "--first")
	worked(t, "", "card", "move", "fix login", "--list", "Done")
	worked(t, "", "card", "edit", "Fix login", "--title", "Fix \x1b[31mlogin", "--description", "First")
	worked(t, "", "card", "edit", card, "--description", "Later")
	worked(t, "", "checklist", "add", card, "Steps", "--item", "Reproduce", "--item", "Fix")
	refused(t, 1, "https://", "link", "add", card, "javascript:alert(1)")
	link := made(t, "link", "add", card, "https://example.com/pull/1", "--name", "Pull request")
	if out := worked(t, "", "card", "show", card); !strings.Contains(out, "Links:\n  "+link+"  Pull request  https://example.com/pull/1\n") {
		t.Fatal(out)
	}
	worked(t, "", "link", "delete", link, "--yes")
	comment := made(t, "comment", "add", card, "Only on Safari")

	pic := filepath.Join(t.TempDir(), "notes.txt")
	os.WriteFile(pic, []byte("hello"), 0o600)
	file := made(t, "file", "add", card, pic)
	t.Chdir(t.TempDir())
	worked(t, "", "file", "get", file)
	if b, _ := os.ReadFile("notes.txt"); string(b) != "hello" {
		t.Fatalf("%q", b)
	}
	refused(t, 1, "already exists", "file", "get", file)

	var v struct {
		Items   []struct{ ID string }
		History []struct {
			ID          string
			HasPrevious bool
		}
	}
	json.Unmarshal([]byte(worked(t, "", "card", "show", card, "--json")), &v)
	worked(t, "", "item", "check", v.Items[0].ID)
	seen := worked(t, "", "card", "show", card)
	for _, want := range []string{"In Done on Website", "Later", "[x] " + v.Items[0].ID, "Only on Safari", "notes.txt (text/plain", "Script"} {
		if !strings.Contains(seen, want) {
			t.Errorf("%q is missing in:\n%s", want, seen)
		}
	}
	if strings.Contains(seen, "\x1b") {
		t.Error("a title can control the terminal")
	}
	for _, h := range v.History {
		if h.HasPrevious {
			worked(t, "", "history", "restore", h.ID)
			break
		}
	}
	if seen = worked(t, "", "card", "show", card); !strings.Contains(seen, "First") {
		t.Error("the description didn’t come back", seen)
	}

	// Deleting needs a yes, and an archived card.
	refused(t, 2, "--yes", "comment", "delete", comment)
	worked(t, "", "comment", "delete", comment, "--yes")
	refused(t, 3, "no archived card", "card", "delete", "Second", "--yes")
	worked(t, "", "card", "archive", "Second")
	if seen = worked(t, "", "archive"); !strings.Contains(seen, "Second") {
		t.Error(seen)
	}
	refused(t, 2, "card Second for good", "card", "delete", "Second")
	worked(t, "", "card", "restore", "Second")
	worked(t, "", "card", "archive", "Second")
	worked(t, "", "card", "delete", "Second", "-y")
	refused(t, 2, "--limit takes a number", "list", "edit", "Paint", "--limit", "many")
	worked(t, "", "list", "edit", "Paint", "--limit", "3")
	if seen = worked(t, "", "board", "show", "House"); !strings.Contains(seen, "Paint (0 cards, limit 3)") {
		t.Error(seen)
	}

	// A list that shows only its last cards.
	refused(t, 2, "--show-last takes a number", "list", "edit", "Paint", "--show-last", "week")
	worked(t, "", "card", "add", "Red wall", "-l", "Paint")
	worked(t, "", "card", "add", "Blue wall", "-l", "Paint")
	worked(t, "", "list", "edit", "Paint", "--show-last", "1")
	if seen = worked(t, "", "board", "show", "House"); strings.Contains(seen, "Red wall") || !strings.Contains(seen, "Blue wall") || !strings.Contains(seen, `and 1 older card, see them with --list "Paint"`) || !strings.Contains(seen, "Paint (2 cards") {
		t.Error(seen)
	}
	if seen = worked(t, "", "board", "show", "House", "--list", "Paint"); !strings.Contains(seen, "Red wall") || strings.Contains(seen, "older") {
		t.Error(seen)
	}
	worked(t, "", "list", "edit", "Paint", "--show-last", "7d")
	if seen = worked(t, "", "board", "show", "House"); !strings.Contains(seen, "Red wall") {
		t.Error(seen)
	}

	// What is assigned, and lists where the cards are done.
	worked(t, "", "card", "edit", "Red wall", "--assign", "me")
	if seen = worked(t, "", "card", "assigned"); !strings.Contains(seen, "Red wall  in Paint on House") || strings.Contains(seen, "Blue wall") {
		t.Error(seen)
	}
	worked(t, "", "list", "edit", "Paint", "--done")
	if seen = worked(t, "", "card", "assigned"); !strings.Contains(seen, "No card is waiting.") || !strings.Contains(seen, "and 1 in Paint on House") {
		t.Error(seen)
	}
	if seen = worked(t, "", "board", "show", "House"); !strings.Contains(seen, "limit 3, done)") {
		t.Error(seen)
	}
	worked(t, "", "list", "edit", "Paint", "--done=false")
	if seen = worked(t, "", "card", "assigned"); !strings.Contains(seen, "Red wall") {
		t.Error(seen)
	}

	// Codes, former codes and short links.
	worked(t, "", "board", "add", "Garden", "--code", "grdn", "--list", "Beds")
	if seen = worked(t, "", "card", "add", "Water it", "-l", "Beds", "-b", "GRDN"); !strings.Contains(seen, "GRDN-1  "+in.url+"/b/GRDN-1") {
		t.Error(seen)
	}
	worked(t, "", "card", "add", "COVID-19", "-l", "Beds", "-b", "garden")
	worked(t, "", "board", "edit", "GRDN", "--code", "YARD")
	for _, ref := range []string{"yard-1", "GRDN-1", "Water it", in.url + "/b/YARD-1", in.url + "/b/grdn-1/"} {
		if seen = worked(t, "", "card", "show", ref); !strings.Contains(seen, "YARD-1  ") || !strings.Contains(seen, "In Beds on Garden") {
			t.Error(ref, seen)
		}
	}
	worked(t, "", "card", "show", "COVID-19")
	// The same code can be on another Boardie.
	for _, args := range [][]string{
		{"card", "edit", "https://other.example.com/b/YARD-1", "--title", "Wrong"}, {"card", "delete", "https://other.example.com/b/YARD-1", "--yes"},
		{"board", "show", "http://127.0.0.1:1/b/YARD"},
	} {
		refused(t, 2, "this command works on "+in.url, args...)
	}
	worked(t, "", "card", "add", "https://other.example.com/article", "-l", "Beds", "-b", "GRDN")
	worked(t, "", "card", "show", "https://other.example.com/article") // only a title
	refused(t, 3, "no board called", "board", "show", in.url+"/b/YARD-1")
	refused(t, 3, "no card called", "card", "show", in.url+"/b/YARD")
	worked(t, "", "card", "move", "YARD-2", "--first")
	worked(t, "", "card", "move", "YARD-2", "--after", "YARD-1")
	for _, ref := range []string{"YARD", "grdn", in.url + "/b/YARD"} {
		if seen = worked(t, "", "board", "show", ref); !strings.Contains(seen, "  YARD-1  Water it") {
			t.Error(ref, seen)
		}
	}
	worked(t, "", "board", "add", "Yard", "--code", "OTHER")
	refused(t, 3, "OTHER  Yard", "board", "show", "yard") // one's code, the other's name
	worked(t, "", "card", "archive", "YARD-1")
	worked(t, "", "card", "restore", "yard-1")

	t.Setenv("BOARDIE_KEY", "kb_wrong")
	refused(t, 4, "Sign in with: boardie login", "board", "list")
}

var approveURL = regexp.MustCompile(`http\S+/oauth/authorize\S+`)

func TestCommandLineSignIn(t *testing.T) {
	in := start(t)
	you := in.setUp()
	file := cliHome(t)

	var errs safe
	done := make(chan int)
	go func() {
		var out bytes.Buffer
		done <- runCLI(context.Background(), "test", []string{"login", in.url, "--name", "Shell"}, strings.NewReader(""), &out, &errs)
	}()
	var at string
	for range 100 {
		if at = approveURL.FindString(errs.String()); at != "" {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if at == "" {
		t.Fatal(errs.String())
	}
	_, h, _ := you.send("GET", strings.TrimPrefix(at, in.url), nil)
	page, _ := url.Parse(h.Get("Location"))
	var v struct{ URL string }
	you.ok("POST", "/api/v1/approvals/"+page.Query().Get("request"), obj{"approve": true, "name": "Shell"}, &v)
	res, err := http.Get(v.URL)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.StatusCode != 200 || res.Request.URL.String() != in.url+"/sign-in?cli=connected" {
		t.Fatal(res.Status, res.Request.URL)
	}
	if code := <-done; code != 0 {
		t.Fatal(code, errs.String())
	}
	worked(t, "", "board", "add", "Mine")
	if i, err := os.Stat(file); err != nil || i.Mode().Perm() != 0o600 {
		t.Fatal(i.Mode(), err)
	}

	// Commands that run together renew the access once, and all keep working.
	was, _ := os.ReadFile(file)
	var s map[string]any
	json.Unmarshal(was, &s)
	s["token"].(map[string]any)["expiry"] = time.Now().Add(-time.Hour)
	old, _ := json.Marshal(s)
	os.WriteFile(file, old, 0o600)
	var all sync.WaitGroup
	for range 8 {
		all.Go(func() {
			if o := boardie("", "board", "list"); o.code != 0 {
				t.Error(o)
			}
		})
	}
	all.Wait()
	if s := worked(t, "", "status", "--json"); !strings.Contains(s, `"person": "`+you.session().Person.Name+`"`) {
		t.Error(s)
	}

	// The sign-in is only for the address it was made for.
	t.Setenv("BOARDIE_URL", "http://127.0.0.1:1")
	refused(t, 4, "not signed in to http://127.0.0.1:1", "board", "list")
	t.Setenv("BOARDIE_URL", "")

	now, _ := os.ReadFile(file)
	worked(t, "", "logout")
	refused(t, 4, "Sign in first", "status")
	os.WriteFile(file, now, 0o600)
	refused(t, 4, "Sign in with: boardie login", "status")
}

type safe struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *safe) Write(b []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(b)
}
func (s *safe) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}
