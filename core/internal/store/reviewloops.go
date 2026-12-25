package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
)

// ErrNoReviewLoop is a review loop the store does not hold in the asking
// work tree.
var ErrNoReviewLoop = errors.New("the store holds no such review loop in this work tree")

// NewReviewLoop stores a review loop begun in worktree, its state the body
// its caller keeps, and returns its id.
func (s *Store) NewReviewLoop(ctx context.Context, worktree, body string) (int64, error) {
	var id int64
	err := s.write(ctx, func(tx *sql.Tx) error {
		r, err := tx.ExecContext(ctx, "INSERT INTO review_loops (worktree, body, at) VALUES (?, ?, ?)",
			worktree, body, s.clock.Now().UnixNano())
		if err != nil {
			return err
		}
		id, err = r.LastInsertId()
		return err
	})
	return id, err
}

// ReviewLoops is the body of each review loop begun in worktree, in the order
// they were begun.
func (s *Store) ReviewLoops(ctx context.Context, worktree string) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT body FROM review_loops WHERE worktree=? ORDER BY id", worktree)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var bodies []string
	for rows.Next() {
		var body string
		if err := rows.Scan(&body); err != nil {
			return nil, busy(err)
		}
		bodies = append(bodies, body)
	}
	return bodies, busy(rows.Err())
}

// UpdateReviewLoop hands a loop's body to change and stores what it returns,
// in one transaction; a loop begun in another work tree is not found, and an
// error from change stores nothing.
func (s *Store) UpdateReviewLoop(ctx context.Context, id int64, worktree string, change func(string) (string, error)) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		var body string
		err := tx.QueryRowContext(ctx, "SELECT body FROM review_loops WHERE id=? AND worktree=?", id, worktree).Scan(&body)
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("%w: loop %d", ErrNoReviewLoop, id)
		}
		if err != nil {
			return err
		}
		if body, err = change(body); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE review_loops SET body=?, at=? WHERE id=?", body, s.clock.Now().UnixNano(), id)
		return err
	})
}
