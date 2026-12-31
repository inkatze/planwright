package store

import (
	"bufio"
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// The kinds of work product kept in one table.
const (
	FollowUp = "follow-up"
	Request  = "request"
)

// WorkProduct is a follow-up or a request-ledger row.
type WorkProduct struct {
	Kind, ID, Program, Text string
	// Day and Event are a follow-up's trigger: it is due once the day has come,
	// or an event of that kind, or kind and subject, is recorded after this.
	Day   time.Time
	Event string
	// Over is the decision log's entry of the refusal it was opened over, 0 for
	// none.
	Over int64
}

// exportsDir holds the text exports, beside the store's database.
const exportsDir = "exports"

// exported are the tables with a text export, by the export's name, each
// written one JSON object a row in the order given. The decision log is the
// decisions' own text form and needs none.
var exported = map[string]struct{ table, where, order string }{
	"rules":           {"rules", "1", "id"},
	"approvals":       {"approvals", "1", "at, id"},
	"capabilities":    {"capabilities", "1", "name"},
	"follow-ups":      {"work_products", "kind='follow-up'", "at, id"},
	"requests":        {"work_products", "kind='request'", "at, id"},
	"ledger":          {"requests", "trial=0", "seq"},
	"ledger-asks":     {"request_asks", "request IN (SELECT id FROM requests WHERE trial=0)", "id"},
	"ledger-evidence": {"evidence", "1", "id"},
	"commitments":     {"commitments", "1", "at, id"},
	"opened-over":     {"opened_over", "1", "subject"},
}

// OpenProduct records a new follow-up or request.
func (s *Store) OpenProduct(ctx context.Context, p WorkProduct) error {
	if p.ID == "" || p.Text == "" {
		return errors.New("store: a work product needs an id and a text")
	}
	if p.Kind != FollowUp && (!p.Day.IsZero() || p.Event != "") {
		return errors.New("store: only a follow-up has a trigger")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now().Unix()
		if _, err := tx.ExecContext(ctx, "INSERT INTO work_products (kind,id,program,text,at,day,event,since) VALUES (?,?,?,?,?,?,nullif(?,''),?)",
			p.Kind, p.ID, p.Program, redact.Text(p.Text), now, dayOf(p.Day), p.Event, now); err != nil || p.Over == 0 {
			return err
		}
		return s.openOver(ctx, tx, p.Kind+":"+p.ID, p.Over)
	})
}

func dayOf(t time.Time) sql.NullInt64 { return sql.NullInt64{Int64: t.Unix(), Valid: !t.IsZero()} }

// CloseProduct closes a follow-up or a request on the evidence given: one
// opened over a refusal only on what shows that refusal gone.
func (s *Store) CloseProduct(ctx context.Context, kind, id, evidence string) error {
	if evidence == "" {
		return fmt.Errorf("store: the %s %s closes on evidence", kind, id)
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		if err := s.replayed(ctx, tx, kind+":"+id, evidence); err != nil {
			return err
		}
		r, err := tx.ExecContext(ctx, "UPDATE work_products SET state='closed', evidence=? WHERE kind=? AND id=?", redact.Text(evidence), kind, id)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return errors.Join(err, fmt.Errorf("store: no %s %q", kind, id))
		}
		return s.endRaise(ctx, tx, id)
	})
}

// ExportsDue names the exports a change is still waiting to reach.
func (s *Store) ExportsDue(ctx context.Context) ([]string, error) {
	return texts(ctx, s.db, "SELECT name FROM exports_due ORDER BY name")
}

// flushExports writes every export due. A trigger marks one due inside the
// change's own transaction, so a crash or a failure here leaves it due for
// the next write or open.
func (s *Store) flushExports(ctx context.Context) error {
	due, err := s.ExportsDue(ctx)
	if err != nil || len(due) == 0 {
		return err
	}
	for _, name := range due {
		err = errors.Join(err, s.transact(ctx, func(tx *sql.Tx) error {
			b, err := render(ctx, tx, name)
			if err != nil {
				return err
			}
			if err := s.replaceExport(name, b); err != nil {
				return err
			}
			_, err = tx.ExecContext(ctx, "DELETE FROM exports_due WHERE name=?", name)
			return err
		}))
		// Each would wait as long for the same lock, and the caller with it.
		if errors.Is(err, ErrBusy) {
			break
		}
	}
	return err
}

func render(ctx context.Context, tx *sql.Tx, name string) ([]byte, error) {
	e, ok := exported[name]
	if !ok {
		return nil, fmt.Errorf("store: %q is not an export", name)
	}
	rows, err := tx.QueryContext(ctx, "SELECT * FROM "+e.table+" WHERE "+e.where+" ORDER BY "+e.order) //nolint:gosec // G202: the table is one of this package's own
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	columns, err := rows.Columns()
	if err != nil {
		return nil, err
	}
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	for rows.Next() {
		values := make([]any, len(columns))
		into := make([]any, len(columns))
		for i := range values {
			into[i] = &values[i]
		}
		if err := rows.Scan(into...); err != nil {
			return nil, err
		}
		row := map[string]any{}
		for i, c := range columns {
			if values[i] != nil {
				row[c] = values[i]
			}
		}
		if err := enc.Encode(row); err != nil {
			return nil, err
		}
	}
	return out.Bytes(), rows.Err()
}

// replaceExport writes an export beside its name and renames it over, so a
// reader never sees part of one.
func (s *Store) replaceExport(name string, b []byte) error {
	dir := filepath.Join(s.opts.Dir, exportsDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, "."+name+".*")
	if err != nil {
		return err
	}
	_, err = f.Write(b)
	if err = errors.Join(err, f.Sync(), f.Close()); err == nil {
		err = os.Rename(f.Name(), filepath.Join(dir, name+".jsonl"))
	}
	if err != nil {
		return errors.Join(err, os.Remove(f.Name()))
	}
	return nil
}

// Restore fills an empty store with the work products and decisions another
// store directory exported. An approval comes back used and expired, and a host
// capability disabled, each for the operator to give again. What waited for
// them to see an outcome or an answer is open again, as no item is restored.
func (s *Store) Restore(ctx context.Context, from string) error {
	old, err := os.Stat(from)
	if err != nil {
		return err
	}
	// Its own log would be read and written again behind itself.
	if own, err := os.Stat(s.opts.Dir); err != nil || os.SameFile(old, own) {
		return errors.Join(err, errors.New("store: a store is restored from another directory than its own"))
	}
	log, err := readLines(filepath.Join(from, logName))
	if err != nil {
		return err
	}
	rows := map[string][]map[string]any{}
	names := make([]string, 0, len(exported))
	for name := range exported {
		names = append(names, name)
		lines, err := readLines(filepath.Join(from, exportsDir, name+".jsonl"))
		if err != nil {
			return err
		}
		for _, l := range lines {
			row := map[string]any{}
			dec := json.NewDecoder(bytes.NewReader(l))
			dec.UseNumber()
			if err := dec.Decode(&row); err != nil {
				return fmt.Errorf("store: the %s export: %w", name, err)
			}
			rows[name] = append(rows[name], row)
		}
	}
	slices.Sort(names)
	now := s.clock.Now()
	return s.write(ctx, func(tx *sql.Tx) error {
		var held bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM rules) OR EXISTS (SELECT 1 FROM approvals) OR EXISTS (SELECT 1 FROM capabilities)
			OR EXISTS (SELECT 1 FROM work_products) OR EXISTS (SELECT 1 FROM decisions)`).Scan(&held); err != nil {
			return err
		}
		if held {
			return errors.New("store: exports are restored into an empty store only")
		}
		for _, name := range names {
			for _, row := range rows[name] {
				if err := restoreRow(ctx, tx, exported[name].table, row, now); err != nil {
					return fmt.Errorf("store: the %s export: %w", name, err)
				}
			}
		}
		if err := reopenWaiting(ctx, tx, now); err != nil {
			return err
		}
		for _, l := range log {
			var d DecisionEntry
			// A part line a crash left is no entry and was never indexed.
			if json.Unmarshal(l, &d) != nil || d.Outcome == "" || d.Digest == "" {
				continue
			}
			at, err := time.Parse(time.RFC3339, d.At)
			if err != nil {
				return fmt.Errorf("store: the decision log: %w", err)
			}
			if err := s.appendDecision(ctx, tx, d, at); err != nil {
				return err
			}
		}
		return nil
	})
}

// reopenWaiting opens again what a restored ledger had waiting on an item.
func reopenWaiting(ctx context.Context, tx *sql.Tx, now time.Time) error {
	if _, err := tx.ExecContext(ctx, "UPDATE evidence SET withdrawn=? WHERE withdrawn IS NULL AND ask IN (SELECT id FROM request_asks WHERE state='evidenced')",
		now.Unix()); err != nil {
		return err
	}
	for _, q := range []string{
		"UPDATE request_asks SET state='open', problem=0, fix=NULL WHERE state='evidenced'",
		"UPDATE requests SET nature=NULL, answered=NULL, replied=0, reply=NULL WHERE state='open' AND nature IS NOT NULL",
	} {
		if _, err := tx.ExecContext(ctx, q); err != nil {
			return err
		}
	}
	return nil
}

func restoreRow(ctx context.Context, tx *sql.Tx, table string, row map[string]any, now time.Time) error {
	columns, err := texts(ctx, tx, "SELECT name FROM pragma_table_info(?)", table)
	if err != nil {
		return err
	}
	switch table {
	case "approvals":
		if row["used"] == nil {
			row["used"] = now.Unix()
		}
		row["expires"] = 0
	case "capabilities":
		row["enabled"] = 0
	}
	var names, marks []string
	var values []any
	for name, v := range row {
		if !slices.Contains(columns, name) {
			return fmt.Errorf("the %s table has no column %q", table, name)
		}
		if n, ok := v.(json.Number); ok {
			if v, err = n.Int64(); err != nil {
				return err
			}
		}
		names, marks, values = append(names, name), append(marks, "?"), append(values, v)
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO "+table+" ("+strings.Join(names, ",")+") VALUES ("+strings.Join(marks, ",")+")", values...) //nolint:gosec // G202: the table is this package's own and each column one of its
	return err
}

// readLines reads a file's lines, none when there is no file.
func readLines(path string) ([][]byte, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var out [][]byte
	for r := bufio.NewReader(f); ; {
		line, err := r.ReadBytes('\n')
		if line = bytes.TrimSpace(line); len(line) > 0 {
			out = append(out, line)
		}
		if errors.Is(err, io.EOF) {
			return out, nil
		}
		if err != nil {
			return nil, err
		}
	}
}
