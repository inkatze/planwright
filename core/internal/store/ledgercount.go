package store

import (
	"context"
	"maps"
	"slices"
	"time"
)

// LedgerDay is what a program's request ledger did on one calendar day.
type LedgerDay struct {
	Day      string
	Captured int
	// Closed counts what closed by the kind of evidence that closed it, or by
	// what the message was where none is asked for.
	Closed map[string]int
	// Raised are the requests raised as unanswered. Held are the turns that
	// ended, or would have been held, over an open request, and TakesRefused
	// the takes that were, or would have been, refused.
	Raised, Held, TakesRefused int
}

// LedgerDays counts a program's ledger from since on, by the day in a zone. A
// day on which nothing happened is not among them.
func (s *Store) LedgerDays(ctx context.Context, program string, since time.Time, zone *time.Location) ([]LedgerDay, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT 'captured', '', at FROM requests WHERE program=?1 AND trial=0 AND at>=?2
		UNION ALL SELECT 'closed', nature, closed FROM requests WHERE program=?1 AND trial=0 AND state='closed' AND nature<>'ask' AND closed>=?2
		UNION ALL SELECT 'closed', e.kind, r.closed FROM requests r JOIN request_asks k ON k.request=r.id
			JOIN evidence e ON e.id=(SELECT max(id) FROM evidence WHERE ask=k.id AND withdrawn IS NULL)
			WHERE r.program=?1 AND r.trial=0 AND r.state='closed' AND r.nature='ask' AND r.closed>=?2
		UNION ALL SELECT 'raised', '', overdue FROM requests WHERE program=?1 AND trial=0 AND overdue>=?2
		UNION ALL SELECT 'held', '', h.at FROM ledger_holds h JOIN sessions n ON n.id=h.session WHERE n.program=?1 AND h.at>=?2
		UNION ALL SELECT 'refused', '', at FROM takes_refused WHERE program=?1 AND at>=?2`, program, since.Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	days := map[string]*LedgerDay{}
	for rows.Next() {
		var what, kind string
		var at int64
		if err := rows.Scan(&what, &kind, &at); err != nil {
			return nil, err
		}
		day := time.Unix(at, 0).In(zone).Format(time.DateOnly)
		d := days[day]
		if d == nil {
			d = &LedgerDay{Day: day, Closed: map[string]int{}}
			days[day] = d
		}
		switch what {
		case "captured":
			d.Captured++
		case "closed":
			d.Closed[kind]++
		case "raised":
			d.Raised++
		case "held":
			d.Held++
		case "refused":
			d.TakesRefused++
		}
	}
	out := make([]LedgerDay, 0, len(days))
	for _, day := range slices.Sorted(maps.Keys(days)) {
		out = append(out, *days[day])
	}
	return out, rows.Err()
}
