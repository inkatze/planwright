package store

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

// VerbFailure is a core verb the harness keeps refusing for one kind of
// session in a program: open from its first refusal until the verb next
// succeeds for a session of that kind there.
type VerbFailure struct {
	Program, Kind, Verb string
	Since               time.Time
	Refusals            int
}

// VerbRefused counts the harness refusing a core verb for a session of kind
// in program. The first refusal of a spell raises the failure once, as a
// record for the operator; it reports whether this one raised it.
func (s *Store) VerbRefused(ctx context.Context, program, kind, verb string) (bool, error) {
	if kind == "" || verb == "" {
		return false, errors.New("store: a refused verb needs the session's kind and the verb")
	}
	var raised bool
	err := s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now()
		r, err := tx.ExecContext(ctx, `INSERT INTO verb_failures (program,kind,verb,first,refusals) VALUES (?,?,?,?,1)
			ON CONFLICT (program,kind,verb) DO NOTHING`, program, kind, verb, now.Unix())
		if err != nil {
			return err
		}
		n, err := r.RowsAffected()
		if err != nil {
			return err
		}
		if raised = n == 1; !raised {
			_, err := tx.ExecContext(ctx, "UPDATE verb_failures SET refusals=refusals+1 WHERE program=? AND kind=? AND verb=?",
				program, kind, verb)
			return err
		}
		where := program
		if where == "" {
			where = "no program"
		}
		// A spell can reopen within the second the last one closed in, so the
		// second alone would not tell their items apart.
		spell := make([]byte, 4)
		if _, err := rand.Read(spell); err != nil {
			return err
		}
		return s.insertItem(ctx, tx, Item{
			ID: fmt.Sprintf("verb-failure:%s:%s:%s:%d:%x", program, kind, verb, now.Unix(), spell), Kind: KindFailure,
			Program: program, Source: "core", Owner: Operator, State: "queued", At: now.UTC(),
			Body: fmt.Sprintf("the core verb %s is refused by the harness for %s sessions in %s", verb, kind, where),
		})
	})
	return raised, err
}

// VerbSucceeded closes the failure of verb for sessions of kind in program;
// a success for another kind closes nothing.
func (s *Store) VerbSucceeded(ctx context.Context, program, kind, verb string) error {
	return s.exec(ctx, "DELETE FROM verb_failures WHERE program=? AND kind=? AND verb=?", program, kind, verb)
}

// VerbFailures lists the open failures, oldest first.
func (s *Store) VerbFailures(ctx context.Context) ([]VerbFailure, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT program,kind,verb,first,refusals FROM verb_failures ORDER BY first, program, kind, verb")
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []VerbFailure
	for rows.Next() {
		var f VerbFailure
		var first int64
		if err := rows.Scan(&f.Program, &f.Kind, &f.Verb, &first, &f.Refusals); err != nil {
			return nil, err
		}
		f.Since = time.Unix(first, 0).UTC()
		out = append(out, f)
	}
	return out, rows.Err()
}
