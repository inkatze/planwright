package store

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// ErrSessionAmbiguous is a worktree two live sessions claim: neither row is
// taken for it.
var ErrSessionAmbiguous = errors.New("store: more than one live session works in that worktree")

// ActReadyFlip is the act an operator approval record names for a pull
// request's ready flip, its target <owner>/<name>#<number>.
const ActReadyFlip = "ready-flip"

// SessionAt returns the live row of the one session working in worktree, or
// nil when there is none.
func (s *Store) SessionAt(ctx context.Context, worktree string) (*Session, error) {
	if worktree == "" {
		return nil, nil //nolint:nilnil // no worktree names no session
	}
	ids, err := textPairs(ctx, s.db, "SELECT id, '' FROM sessions WHERE worktree=? AND state='live' LIMIT 2", worktree)
	if err != nil {
		return nil, busy(err)
	}
	switch len(ids) {
	case 0:
		return nil, nil //nolint:nilnil // no row is an answer, not a failure
	case 1:
		return s.Session(ctx, ids[0][0])
	}
	return nil, ErrSessionAmbiguous
}

// StepRunsOnBranch reads every run of every worktree a unit of branch ran
// in, oldest first: the runs the machine adopted there carry no branch, so
// the worktree is what ties them to it.
func (s *Store) StepRunsOnBranch(ctx context.Context, branch string) ([]StepRun, error) {
	var out []StepRun
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		keys, err := textPairs(ctx, tx, `SELECT worktree, run FROM step_runs
			WHERE worktree IN (SELECT worktree FROM step_units WHERE branch=?) ORDER BY opened, id`, branch)
		if err != nil {
			return err
		}
		for _, k := range keys {
			r, _, err := readStepRun(ctx, tx, k[0], k[1])
			if err != nil {
				return err
			}
			out = append(out, *r)
		}
		return nil
	})
	return out, err
}

// FlipApproval is an operator approval record for a ready flip: its id and
// the commit it names.
type FlipApproval struct {
	ID     string
	Commit string
}

// FlipApprovals reads the unexpired approval records for target's ready
// flip, oldest first. Whether one was spent does not matter: it names the
// head it approved either way.
func (s *Store) FlipApprovals(ctx context.Context, target string) ([]FlipApproval, error) {
	pairs, err := textPairs(ctx, s.db, `SELECT id, commit_sha FROM approvals
		WHERE act=? AND target=? AND (expires IS NULL OR expires > ?) ORDER BY at, id`,
		ActReadyFlip, target, s.clock.Now().Unix())
	if err != nil {
		return nil, busy(err)
	}
	var out []FlipApproval
	for _, p := range pairs {
		out = append(out, FlipApproval{ID: p[0], Commit: p[1]})
	}
	return out, nil
}

// ApprovalsSince reads the unused, unexpired approval records written after a
// time that name the target and an act beginning act, each its id and act.
func (s *Store) ApprovalsSince(ctx context.Context, act, target string, after time.Time) ([][2]string, error) {
	pairs, err := textPairs(ctx, s.db, `SELECT id, act FROM approvals
		WHERE substr(act,1,length(?1))=?1 AND target=?2 AND at>?3 AND used IS NULL AND (expires IS NULL OR expires>?4) ORDER BY at, id`,
		act, target, after.Unix(), s.clock.Now().Unix())
	return pairs, busy(err)
}

// textPairs reads a query of two text columns.
func textPairs(ctx context.Context, db querier, q string, args ...any) ([][2]string, error) {
	rows, err := db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out [][2]string
	for rows.Next() {
		var p [2]string
		if err := rows.Scan(&p[0], &p[1]); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}
