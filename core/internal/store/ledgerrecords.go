package store

import (
	"context"
	"fmt"
	"strings"
)

// records are the kinds of record a name of the form kind:id can stand for in
// the store, each with what finds one of a program's: a rule only while it is
// in force.
var records = map[string]string{
	"rule":      "SELECT EXISTS (SELECT 1 FROM rules r WHERE id=?1 AND program IN (?2,'') AND " + inForce + ")",
	"follow-up": "SELECT EXISTS (SELECT 1 FROM work_products WHERE kind='follow-up' AND id=?1 AND coalesce(program,'')=?2)",
	"duty":      "SELECT EXISTS (SELECT 1 FROM duties WHERE id=?1 AND coalesce(program,'')=?2 AND state='open')",
	"request":   "SELECT EXISTS (SELECT 1 FROM requests WHERE id=?1 AND program=?2 AND state='open' AND trial=0)",
}

// HasRecord reports whether the store holds the record a program names as
// kind:id, a request only while it is open.
func (s *Store) HasRecord(ctx context.Context, program, name string) (bool, error) {
	kind, id, _ := strings.Cut(name, ":")
	q, known := records[kind]
	if !known || id == "" {
		return false, fmt.Errorf("store: %q names no record of the store", name)
	}
	var has bool
	err := s.db.QueryRowContext(ctx, q, id, program).Scan(&has)
	return has, busy(err)
}
