package main

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

const (
	inside = "127.0.0.1:8101" // where only this program reaches Boardie
	reader = "Reader"         // nobody sees this name
)

//go:embed board.json
var example []byte

// boardie is the server behind the filter.
type boardie struct {
	program, dir string
	key          string // to read with, for everybody
	most         int    // people to make
	people       []*guest
	everybody    []byte      // what Boardie tells the app about whoever has the key
	code         string      // of the board
	owner        http.Client // signed in as the owner, while the board is made
	died         chan error
	back         func() // called when the board has been put back, before anybody can use it

	mu    sync.RWMutex
	ready chan struct{} // closed while it can be used
	cmd   *exec.Cmd
	ended chan struct{}
}

func (b *boardie) file(name string) string { return filepath.Join(b.dir, name) }

// prepare makes the board once, and keeps a copy of the database.
func (b *boardie) prepare(ctx context.Context) error {
	b.died = make(chan error, 1)
	b.ready = make(chan struct{})
	if err := os.RemoveAll(b.dir); err != nil {
		return err
	}
	if err := os.MkdirAll(b.file("files"), 0o700); err != nil {
		return err
	}
	if err := b.start(ctx); err != nil {
		return err
	}
	if err := b.fill(ctx); err != nil {
		return fmt.Errorf("making the board: %w", err)
	}
	if err := b.stop(); err != nil {
		return err
	}
	// Stopping has put everything in the one file.
	if err := copyFile(b.file("board.db"), b.file("start.db")); err != nil {
		return err
	}
	if err := b.restore(); err != nil {
		return err
	}
	if err := b.start(ctx); err != nil {
		return err
	}
	close(b.ready)
	return nil
}

// reset puts the board back. Requests wait for it, and open pages connect again.
func (b *boardie) reset(ctx context.Context) error {
	b.mu.Lock()
	b.ready = make(chan struct{})
	b.mu.Unlock()
	if err := b.stop(); err != nil {
		return err
	}
	if err := b.restore(); err != nil {
		return err
	}
	if err := b.start(ctx); err != nil {
		return err
	}
	b.back()
	close(b.ready)
	return nil
}

func (b *boardie) restore() error {
	for _, end := range []string{"-wal", "-shm"} {
		if err := os.Remove(b.file("board.db" + end)); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return copyFile(b.file("start.db"), b.file("board.db"))
}

// wait returns once Boardie can be used.
func (b *boardie) wait(ctx context.Context) error {
	b.mu.RLock()
	ready := b.ready
	b.mu.RUnlock()
	select {
	case <-ready:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(10 * time.Second):
		return errors.New("boardie takes too long to start")
	}
}

func (b *boardie) start(ctx context.Context) error {
	cmd := exec.Command(b.program, "serve")
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	cmd.Env = []string{
		"BOARDIE_URL=http://" + inside, "BOARDIE_LISTEN=" + inside,
		"BOARDIE_DATABASE_URL=sqlite:" + b.file("board.db"), "BOARDIE_FILES=" + b.file("files"),
		"BOARDIE_REQUESTS_PER_MINUTE=1000000", // the filter limits them
		"GOMEMLIMIT=110MiB", "TMPDIR=" + b.dir,
		"BOARDIE_LINK_TITLES=off", // visitors can't add links either
		"BOARDIE_ASSETS_URL=" + os.Getenv("DEMO_ASSETS_URL"),
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	ended := make(chan struct{})
	b.cmd, b.ended = cmd, ended
	go func() {
		err := cmd.Wait()
		close(ended)
		b.mu.RLock()
		mine := b.cmd == cmd
		b.mu.RUnlock()
		if mine {
			b.died <- err
		}
	}()
	for end := time.Now().Add(20 * time.Second); time.Now().Before(end) && ctx.Err() == nil; time.Sleep(10 * time.Millisecond) {
		res, err := http.Get("http://" + inside + "/healthz")
		if err != nil {
			continue
		}
		res.Body.Close()
		if res.StatusCode == http.StatusOK {
			return nil
		}
	}
	return errors.New("boardie doesn't start")
}

func (b *boardie) stop() error {
	b.mu.Lock()
	cmd, ended := b.cmd, b.ended
	b.cmd = nil // so that this isn't taken for a crash
	b.mu.Unlock()
	if cmd == nil {
		return nil
	}
	cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-ended:
		return nil
	case <-time.After(15 * time.Second):
		cmd.Process.Kill()
		<-ended
		return nil
	}
}

func copyFile(from, to string) error {
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	return os.WriteFile(to, data, 0o600)
}

// fill makes the board, as its owner, and the people that visitors can be.
func (b *boardie) fill(ctx context.Context) error {
	var board struct {
		Name, Code, Color string
		Lists             []struct {
			Name, Color string
			Cards       []struct {
				Title, Description string
				Checklist          []struct {
					Text string
					Done bool
				}
			}
		}
	}
	if err := json.Unmarshal(example, &board); err != nil {
		return err
	}
	jar, err := cookiejar.New(nil)
	if err != nil {
		return err
	}
	b.owner.Jar = jar
	if err := b.call(ctx, "POST", "/setup/skip", nil, nil); err != nil {
		return err
	}
	if err := b.call(ctx, "PATCH", "/me", map[string]any{"name": "Boardie"}, nil); err != nil {
		return err
	}
	var agent struct{ Key string }
	if err := b.call(ctx, "POST", "/agents", map[string]any{"name": reader}, &agent); err != nil {
		return err
	}
	b.key, b.code = agent.Key, board.Code
	names := []string{}
	for _, l := range board.Lists {
		names = append(names, l.Name)
	}
	if err := b.call(ctx, "POST", "/boards", map[string]any{"name": board.Name, "code": board.Code, "color": board.Color, "lists": names}, nil); err != nil {
		return err
	}
	var made struct{ Lists []struct{ ID string } }
	if err := b.call(ctx, "GET", "/boards/"+board.Code, nil, &made); err != nil {
		return err
	}
	type id struct{ ID string }
	for i, l := range board.Lists {
		if err := b.call(ctx, "PATCH", "/lists/"+made.Lists[i].ID, map[string]any{"color": l.Color}, nil); err != nil {
			return err
		}
		for _, c := range l.Cards {
			var card, list, item id
			if err := b.call(ctx, "POST", "/lists/"+made.Lists[i].ID+"/cards", map[string]any{"title": c.Title, "description": c.Description}, &card); err != nil {
				return err
			}
			if len(c.Checklist) == 0 {
				continue
			}
			if err := b.call(ctx, "POST", "/cards/"+card.ID+"/checklists", map[string]any{"name": "Checklist"}, &list); err != nil {
				return err
			}
			for _, t := range c.Checklist {
				if err := b.call(ctx, "POST", "/checklists/"+list.ID+"/items", map[string]any{"text": t.Text}, &item); err != nil {
					return err
				}
				if t.Done {
					if err := b.call(ctx, "PATCH", "/items/"+item.ID, map[string]any{"done": true}, nil); err != nil {
						return err
					}
				}
			}
		}
	}
	return b.invite(ctx)
}

func (b *boardie) call(ctx context.Context, method, path string, in, out any) error {
	return b.callAs(ctx, &b.owner, method, path, in, out)
}

func (b *boardie) callAs(ctx context.Context, as *http.Client, method, path string, in, out any) error {
	var body io.Reader
	if in != nil {
		data, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://"+inside+"/api/v1"+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := as.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	if err != nil {
		return err
	}
	if res.StatusCode >= 300 {
		return fmt.Errorf("%s %s: %d %s", method, path, res.StatusCode, data)
	}
	if out == nil {
		return nil
	}
	return json.Unmarshal(data, out)
}
