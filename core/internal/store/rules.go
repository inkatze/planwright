package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// inForce holds for a rule r that is no withdrawal and that nothing has
// superseded.
const inForce = "r.withdrawn=0 AND NOT EXISTS (SELECT 1 FROM rules n WHERE n.program=r.program AND n.supersedes=r.id)"

// ReplacesNothing is the declaration of a rule that replaces none.
const ReplacesNothing = "nothing"

// Rule is one entry of a program's rule store. A withdrawal is an entry that
// supersedes a rule and carries no text of its own.
type Rule struct {
	Program, ID, Text, Subject, Source, Scope string
	// Day is the entry's own date and Review the one it is looked at again by,
	// each as YYYY-MM-DD.
	Day, Review string
	Supersedes  string
	Withdrawn   bool
	// Standing marks a rule with no review date. With neither, the rule is
	// undeclared for its mark.
	Standing bool
	// Declares is the rule it replaces or ReplacesNothing, "" where it never
	// said.
	Declares string
}

// Marked reports whether the rule carries its mark.
func (r Rule) Marked() bool { return r.Standing || r.Review != "" }

// Past reports whether the rule's review date has passed by now.
func (r Rule) Past(now time.Time) bool {
	return r.Review != "" && r.Review < now.UTC().Format(time.DateOnly)
}

const ruleColumns = `r.program, r.id, r.text, coalesce(r.subject,''), coalesce(r.source,''), coalesce(r.scope,''), coalesce(r.day,''),
	coalesce(r.review,''), coalesce(r.supersedes,''), r.withdrawn, r.standing, coalesce(r.declares,'')`

// PutRules takes in a program's rule entries. One the store already holds
// keeps the mark and the declaration it has.
func (s *Store) PutRules(ctx context.Context, program string, given []Rule) error {
	if program == "" {
		return errors.New("store: a rule store is a program's")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		had, err := rules(ctx, tx, "r.program=?", program)
		if err != nil {
			return err
		}
		held := map[string]Rule{}
		for _, r := range had {
			held[r.ID] = r
		}
		for _, r := range given {
			if r.ID == "" {
				return errors.New("store: a rule needs an id")
			}
			r.Program, r.Text, r.Subject, r.Source = program, redact.Text(r.Text), redact.Text(r.Subject), redact.Text(r.Source)
			was, known := held[r.ID]
			if known && was.Marked() {
				r.Standing, r.Review = was.Standing, was.Review
			}
			if known && was.Declares != "" {
				r.Declares = was.Declares
			}
			if known && r == was {
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO rules (program,id,text,subject,source,day,scope,supersedes,withdrawn,standing,review,declares,at)
				VALUES (?,?,?,?,?,?,?,nullif(?,''),?,?,nullif(?,''),nullif(?,''),?) ON CONFLICT(program,id) DO UPDATE SET text=excluded.text,
				subject=excluded.subject, source=excluded.source, day=excluded.day, scope=excluded.scope, supersedes=excluded.supersedes,
				withdrawn=excluded.withdrawn, standing=excluded.standing, review=excluded.review, declares=excluded.declares`,
				program, r.ID, r.Text, r.Subject, r.Source, r.Day, r.Scope, r.Supersedes, r.Withdrawn, r.Standing, r.Review, r.Declares,
				s.clock.Now().Unix()); err != nil {
				return fmt.Errorf("store: the rule %s of %s: %w", r.ID, program, err)
			}
		}
		return nil
	})
}

// RulesInForce are a program's rules in force, by their number.
func (s *Store) RulesInForce(ctx context.Context, program string) ([]Rule, error) {
	return rules(ctx, s.db, "r.program=? AND "+inForce, program)
}

// Withdrawal is the entry that withdrew a program's rule, nil when none did.
func (s *Store) Withdrawal(ctx context.Context, program, id string) (*Rule, error) {
	rs, err := rules(ctx, s.db, "r.program=? AND r.supersedes=? AND r.withdrawn=1", program, id)
	if err != nil || len(rs) == 0 {
		return nil, err
	}
	return &rs[0], nil
}

// RulePrograms are the programs whose rules the store holds.
func (s *Store) RulePrograms(ctx context.Context) ([]string, error) {
	return texts(ctx, s.db, "SELECT DISTINCT program FROM rules WHERE program<>'' ORDER BY program")
}

func rules(ctx context.Context, q querier, where string, args ...any) ([]Rule, error) {
	rows, err := q.QueryContext(ctx, "SELECT "+ruleColumns+" FROM rules r WHERE "+where+" ORDER BY CAST(substr(r.id,3) AS INTEGER), r.id", args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Rule
	for rows.Next() {
		var r Rule
		if err := rows.Scan(&r.Program, &r.ID, &r.Text, &r.Subject, &r.Source, &r.Scope, &r.Day, &r.Review, &r.Supersedes, &r.Withdrawn,
			&r.Standing, &r.Declares); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}
