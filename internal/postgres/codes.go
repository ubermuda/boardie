package postgres

import (
	"context"
	"database/sql"

	"github.com/ubermuda/boardie/internal/boards"
)

// giveCodes is migration 8. It gives boards from before there were codes the
// one they would get today, the oldest first.
func giveCodes(ctx context.Context, tx *sql.Tx) error {
	rows, err := tx.QueryContext(ctx, `SELECT id, owner_id, name FROM boards ORDER BY created_at, id`)
	if err != nil {
		return err
	}
	defer rows.Close()
	type board struct{ id, owner, name string }
	var all []board
	for rows.Next() {
		var b board
		if err := rows.Scan(&b.id, &b.owner, &b.name); err != nil {
			return err
		}
		all = append(all, b)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	used := map[string][]string{}
	for _, b := range all {
		code := boards.FreeCode(b.name, used[b.owner])
		used[b.owner] = append(used[b.owner], code)
		if _, err := tx.ExecContext(ctx, `UPDATE boards SET code = $2 WHERE id = $1`, b.id, code); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO board_codes (owner_id, code, board_id) VALUES ($1, $2, $3)`, b.owner, code, b.id); err != nil {
			return err
		}
	}
	return nil
}
