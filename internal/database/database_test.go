package database_test

import (
	"bytes"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/database/dbtest"
	"github.com/ubermuda/boardie/internal/postgres/pgtest"
	"github.com/ubermuda/boardie/internal/sqlite"
)

// fill puts one row in every table, by hand, so that a new column that isn't
// here fails the test.
func fill(t *testing.T, d database.DB) {
	t.Helper()
	tx, err := d.Load(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	id := make([]string, 9)
	for i := range id {
		id[i] = string(core.NewID())
	}
	at := time.Date(2026, 12, 24, 23, 59, 59, 123456000, time.UTC)
	text := "Größe 🐦 \"x\" \\ \n%_'"
	bin := []byte{0, 1, 255, 0}
	js := `{"a": [1, "é", null]}`
	owner, board, list, card, checklist, agent := id[0], id[1], id[2], id[3], id[4], id[5]
	for _, r := range []struct {
		table  string
		values []any
	}{
		{"account (only_one, owner_id, local_sign_in, created_at, hidden_is_local)", []any{true, owner, "ask", at, true}},
		{"people (id, owner_id, name, named, color, picture, email, password_hash, oidc_issuer, oidc_subject, round, invite_hash, invite_until, created_at, last_active_at, removed_at, quiet, invited_by, invite_email)", []any{owner, owner, text, true, "rose", "p", text, "h", "i", "s", 3, bin, at, at, at, nil, true, agent, text}},
		{"accepted_terms (person_id, version, at)", []any{owner, text, at}},
		{"waiting (id, email, at)", []any{card, text, at}},
		{"seats (total)", []any{100}},
		{"paused_teams (owner_id, message, paused_at)", []any{owner, text, at}},
		{"pictures (person_id, data)", []any{owner, bin}},
		{"reset_links (hash, person_id, until)", []any{bin, owner, at}},
		{"browsers (id, browser, person_id, name, state, at)", []any{card, text, owner, text, "asking", at}},
		{"secrets (name, value)", []any{"key", bin}},
		{"sessions (token, data, expires)", []any{"token", bin, at}},
		{"agents (id, person_id, name, kind, key_hash, key_ending, created_at, last_active_at, color, icon, read_only, paused, picked)", []any{agent, owner, text, "key", bin, "abcd", at, nil, "rose", "claude", true, true, true}},
		{"boards (id, owner_id, name, color, created_at, archived_at, code, last_card)", []any{board, owner, text, "blue", at, nil, "ABC", 42}},
		{"board_codes (owner_id, code, board_id)", []any{owner, "ABC", board}},
		{"board_people (board_id, person_id, role)", []any{board, owner, "admin"}},
		{"lists (id, board_id, name, color, card_limit, collapsed, position, archived_at, show_last, show_days, done)", []any{list, board, text, "", 5, true, "a0", at, 20, true, true}},
		{"cards (id, board_id, list_id, title, description, position, items_done, items_total, comment_count, attachment_count, created_at, archived_at, number, in_list_since, assigned_at)", []any{card, board, list, text, text, "a0", 1, 2, 3, 4, at, at, 42, at, at}},
		{"checklists (id, card_id, name, position)", []any{checklist, card, text, "a0"}},
		{"checklist_items (id, checklist_id, card_id, text, done, position)", []any{id[6], checklist, card, text, false, "a1"}},
		{"links (id, card_id, url, name, created_at)", []any{id[7], card, "https://example.com", text, at}},
		{"comments (id, card_id, author_name, author_automated, text, created_at, edited_at, author_agent, author_color, author_icon, author_person)", []any{id[7], card, text, true, text, at, at, agent, "rose", "claude", owner}},
		{"card_history (id, card_id, actor_name, actor_automated, text, at, previous_description, actor_person)", []any{id[8], card, text, false, text, at, text, owner}},
		{"attachments (id, card_id, name, size, type, has_preview, file_key, created_at)", []any{id[6], card, text, int64(5_000_000_000), "image/png", true, "file", at}},
		{"streams (owner_id, seq)", []any{owner, 7}},
		{"events (owner_id, seq, payload, created_at)", []any{owner, 7, js, at}},
		{"event_things (owner_id, seq, thing_id)", []any{owner, 7, board}},
		{"unseen (person_id, board_id, owner_id, seq)", []any{owner, board, owner, 7}},
		{"oauth_clients (id, metadata, approved, created_at)", []any{"client", js, true, at}},
		{"oauth_documents (id, domain, record, expires_at)", []any{"doc", "example.com", js, at}},
		{"oauth_requests (id, query, expires_at)", []any{"request", text, at}},
		{"oauth_challenges (client_id, challenge, expires_at)", []any{"client", "c", at}},
		{"oauth_grants (kind, signature, request_id, client_id, agent_id, data, active, expires_at)", []any{"code", "s", "r", "client", agent, js, false, at}},
	} {
		marks := make([]string, len(r.values))
		for i := range marks {
			marks[i] = fmt.Sprintf("$%d", i+1)
		}
		if _, err := tx.ExecContext(t.Context(), "INSERT INTO "+r.table+" VALUES ("+strings.Join(marks, ", ")+")", r.values...); err != nil {
			t.Fatalf("%s: %v", r.table, err)
		}
	}
	if _, err := tx.ExecContext(t.Context(), "UPDATE updates SET daily = $1, checked_at = $2, latest = $3, dismissed = $4", true, at, js, "1.2.3"); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
}

// everything returns the rows of all tables as text that is the same for both
// databases, and the names of the tables with their columns.
func everything(t *testing.T, d database.DB) (rows, columns []string) {
	t.Helper()
	tx, err := d.Dump(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	names := query(t, tx, tableNames(d))
	for _, n := range names {
		table := n[0].(string)
		in, err := tx.QueryContext(t.Context(), "SELECT * FROM "+table)
		if err != nil {
			t.Fatal(err)
		}
		cols, _ := in.Columns()
		in.Close()
		slices.Sort(cols)
		columns = append(columns, table+": "+strings.Join(cols, ", "))
		for _, r := range query(t, tx, "SELECT "+strings.Join(cols, ", ")+" FROM "+table) {
			line := table
			for _, v := range r {
				switch x := v.(type) {
				case time.Time:
					v = x.UTC().Format(time.RFC3339Nano)
				case []byte:
					v = string(x)
				}
				line += fmt.Sprintf(" | %+q", fmt.Sprint(v))
			}
			rows = append(rows, line)
		}
	}
	slices.Sort(rows)
	return rows, columns
}

func tableNames(d database.DB) string {
	if _, ok := d.(*sqlite.DB); ok {
		return "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'goose%' AND name NOT LIKE 'sqlite%' ORDER BY name"
	}
	return "SELECT table_name::text FROM information_schema.tables WHERE table_schema = 'public' AND table_name NOT LIKE 'goose%' ORDER BY table_name COLLATE \"C\""
}

func query(t *testing.T, tx *sql.Tx, q string) [][]any {
	t.Helper()
	in, err := tx.QueryContext(t.Context(), q)
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	cols, err := in.ColumnTypes()
	if err != nil {
		t.Fatal(err)
	}
	var out [][]any
	for in.Next() {
		row, targets := make([]any, len(cols)), make([]any, len(cols))
		for i := range row {
			targets[i] = &row[i]
		}
		if err := in.Scan(targets...); err != nil {
			t.Fatal(err)
		}
		for i, v := range row {
			if n, ok := v.(int64); ok && cols[i].DatabaseTypeName() == "BOOLEAN" {
				row[i] = n != 0
			}
		}
		out = append(out, row)
	}
	if err := in.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

// copied leaves out what each database has of its own.
func copied(rows []string) []string {
	return slices.DeleteFunc(slices.Clone(rows), func(r string) bool { return strings.HasPrefix(r, "install ") })
}

func TestCopy(t *testing.T) {
	first := dbtest.Open(t, pgtest.URL(t))
	fill(t, first)
	want, wantColumns := everything(t, first)
	want = copied(want)
	before, _ := everything(t, first)
	installs := slices.DeleteFunc(before, func(r string) bool { return !strings.HasPrefix(r, "install ") })
	tables := map[string]bool{}
	for _, r := range want {
		tables[strings.Fields(r)[0]] = true
	}
	if len(tables) != len(wantColumns)-1 { // without install
		t.Fatalf("rows in %d of %d tables, add the new table to fill", len(tables), len(wantColumns))
	}
	from := first
	for _, to := range []database.DB{dbtest.Open(t, dbtest.SQLite(t)), dbtest.Open(t, dbtest.SQLite(t)), dbtest.Open(t, pgtest.URL(t)), dbtest.Open(t, pgtest.URL(t))} {
		n, err := database.Copy(t.Context(), from, to)
		if err != nil {
			t.Fatal(err)
		}
		all, columns := everything(t, to)
		got := copied(all)
		if install := slices.DeleteFunc(all, func(r string) bool { return !strings.HasPrefix(r, "install ") }); len(install) != 1 || slices.Contains(installs, install[0]) {
			t.Fatalf("the copy has the ID of another install, or not one: %v", install)
		} else {
			installs = append(installs, install[0])
		}
		if !slices.Equal(columns, wantColumns) {
			t.Fatalf("the tables differ:\n%s\n\n%s", strings.Join(columns, "\n"), strings.Join(wantColumns, "\n"))
		}
		if n != len(want) || !slices.Equal(got, want) {
			t.Fatalf("copied %d rows:\n%s\n\nwant %d:\n%s", n, strings.Join(got, "\n"), len(want), strings.Join(want, "\n"))
		}
		if _, err := database.Copy(t.Context(), from, to); err == nil {
			t.Fatal("copied over a database that is in use")
		}
		from = to
	}
}

func TestOneServer(t *testing.T) {
	address := dbtest.SQLite(t)
	release, err := sqlite.Claim(t.Context(), address, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sqlite.Claim(t.Context(), address, 200*time.Millisecond); err == nil {
		t.Fatal("two servers use the same file")
	}
	// As with an update: the next one starts while this one is stopping.
	time.AfterFunc(300*time.Millisecond, func() { release() })
	next, err := sqlite.Claim(t.Context(), address, 10*time.Second)
	if err != nil {
		t.Fatalf("didn't wait for the other server to stop: %v", err)
	}
	next()
}

func TestBackup(t *testing.T) {
	address := dbtest.SQLite(t)
	d, err := sqlite.Open(t.Context(), address)
	if err != nil {
		t.Fatal(err)
	}
	fill(t, d)
	want, _ := everything(t, d)
	var saved bytes.Buffer
	if err := sqlite.Backup(t.Context(), address, &saved); err != nil {
		t.Fatal(err)
	}
	d.Close()

	other := dbtest.SQLite(t)
	release, err := sqlite.Claim(t.Context(), other, 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := sqlite.Restore(t.Context(), other, bytes.NewReader(saved.Bytes())); err == nil {
		t.Fatal("replaced the database of a running server")
	}
	release()

	for _, missing := range []int{1, 100, 4096, 5000, saved.Len() / 2, saved.Len()} {
		if err := sqlite.Restore(t.Context(), address, bytes.NewReader(saved.Bytes()[:saved.Len()-missing])); err == nil {
			t.Fatalf("restored a backup without its last %d bytes", missing)
		}
	}
	if got, _ := everything(t, dbtest.Open(t, address)); !slices.Equal(got, want) {
		t.Fatal("a failed restore changed the database")
	}
	if err := sqlite.Restore(t.Context(), other, &saved); err != nil {
		t.Fatal(err)
	}
	if got, _ := everything(t, dbtest.Open(t, other)); !slices.Equal(got, want) {
		t.Fatalf("restored:\n%s\n\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

// An older version doesn't know what a newer one changed.
func TestNewerDatabase(t *testing.T) {
	for name, address := range map[string]string{"sqlite": dbtest.SQLite(t), "postgres": pgtest.URL(t)} {
		t.Run(name, func(t *testing.T) {
			d := dbtest.Open(t, address)
			tx, err := d.Load(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			if _, err := tx.ExecContext(t.Context(), "INSERT INTO goose_db_version (version_id, is_applied) VALUES (9999, true)"); err != nil {
				t.Fatal(err)
			}
			if err := tx.Commit(); err != nil {
				t.Fatal(err)
			}
			if _, err := database.Open(t.Context(), address); !errors.Is(err, core.ErrNewer) {
				t.Fatal(err)
			}
			// A backup changes nothing, so it works with every version.
			if name == "sqlite" {
				if err := sqlite.Backup(t.Context(), address, io.Discard); err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}

func TestNoDatabaseThere(t *testing.T) {
	path := filepath.Join(t.TempDir(), "typo.db")
	if err := sqlite.Backup(t.Context(), sqlite.Scheme+path, io.Discard); err == nil {
		t.Fatal("made a backup of nothing")
	}
	if _, err := database.OpenExisting(t.Context(), sqlite.Scheme+path); err == nil {
		t.Fatal("copies from nothing")
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("it was made")
	}
}
