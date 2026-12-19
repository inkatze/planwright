package store

import (
	"context"
	"database/sql"
	"errors"
)

// LastPolicy returns the routine-classes policy kept last, or empty strings
// when none was.
func (s *Store) LastPolicy(ctx context.Context) (digest, body string, err error) {
	err = s.db.QueryRowContext(ctx, "SELECT digest, body FROM policies ORDER BY id DESC LIMIT 1").Scan(&digest, &body)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", nil
	}
	return digest, body, err
}

// KeepPolicy keeps a routine-classes policy that loaded, as the one a later
// failed load falls back to. A policy kept before stays one row, moved to
// the newest, so builds that alternate between two files do not grow the
// table.
func (s *Store) KeepPolicy(ctx context.Context, digest, body string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO policies (digest, body, at) VALUES (?,?,?)
ON CONFLICT(digest) DO UPDATE SET id = (SELECT max(id) + 1 FROM policies), at = excluded.at`,
			digest, body, s.clock.Now().Unix())
		return err
	})
}
