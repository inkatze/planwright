package store

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// The classes of the decision log's records of launches. No retention limit
// trims them: a relaunch may come long after the launch it repeats.
const (
	LaunchPurpose  = "launch-purpose"
	LaunchDispatch = "launch-dispatch"
)

// LogLaunch logs records of a launch in one transaction. One that says what
// the latest of its class and digest says already is left out.
func (s *Store) LogLaunch(ctx context.Context, records ...DecisionEntry) error {
	for _, d := range records {
		if (d.Class != LaunchPurpose && d.Class != LaunchDispatch) || d.Outcome == "" || d.Digest == "" {
			return fmt.Errorf("store: %q is no record of a launch", d.Class)
		}
	}
	at := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		for _, d := range records {
			// One that cannot be read says nothing this record repeats.
			if was, err := s.latestLaunch(ctx, tx, d.Class, d.Digest); err == nil && was != nil &&
				was.Outcome == d.Outcome && was.Reason == redact.Text(d.Reason) && was.Detail == redact.Text(d.Detail) {
				continue
			}
			if err := s.appendDecision(ctx, tx, d, at); err != nil {
				return err
			}
		}
		return nil
	})
}

// LatestLaunch is the last record logged of a class and digest, nil when there
// is none. No other line of the log is read.
func (s *Store) LatestLaunch(ctx context.Context, class, digest string) (*DecisionEntry, error) {
	d, err := s.latestLaunch(ctx, s.db, class, digest)
	return d, busy(err)
}

// LaunchRecords are the records of a class logged since a time, oldest first.
// One whose line cannot be read has its time, session, class and digest alone,
// and so no outcome.
func (s *Store) LaunchRecords(ctx context.Context, class string, since time.Time) ([]DecisionEntry, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT log_offset,coalesce(session,''),digest,at FROM decisions WHERE class=? AND at >= ? ORDER BY id", class, since.Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var records []DecisionEntry
	var offsets []int64
	for rows.Next() {
		d := DecisionEntry{Class: class}
		var off, at int64
		if err := rows.Scan(&off, &d.Session, &d.Digest, &at); err != nil {
			return nil, err
		}
		d.At = time.Unix(at, 0).UTC().Format(time.RFC3339)
		records, offsets = append(records, d), append(offsets, off)
	}
	if err := rows.Err(); err != nil || len(records) == 0 {
		return nil, busy(err)
	}
	f, err := os.Open(filepath.Join(s.opts.Dir, logName))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	for i, d := range records {
		if whole, err := launchAt(f, offsets[i], class, d.Digest); err == nil {
			records[i], records[i].At = *whole, d.At
		}
	}
	return records, nil
}

type rowQuerier interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

func (s *Store) latestLaunch(ctx context.Context, q rowQuerier, class, digest string) (*DecisionEntry, error) {
	var off int64
	err := q.QueryRowContext(ctx, "SELECT log_offset FROM decisions WHERE digest=? AND class=? ORDER BY id DESC LIMIT 1", digest, class).Scan(&off)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // no record is an answer
	}
	if err != nil {
		return nil, err
	}
	f, err := os.Open(filepath.Join(s.opts.Dir, logName))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return launchAt(f, off, class, digest)
}

// launchAt reads the record of a class and digest at an offset of the log.
func launchAt(f io.ReaderAt, off int64, class, digest string) (*DecisionEntry, error) {
	line, err := bufio.NewReader(io.NewSectionReader(f, off, 1<<62)).ReadBytes('\n')
	if err != nil {
		return nil, fmt.Errorf("store: the decision log at offset %d: %w", off, err)
	}
	var d DecisionEntry
	if err := json.Unmarshal(line, &d); err != nil {
		return nil, fmt.Errorf("store: the decision log holds no entry at offset %d: %w", off, err)
	}
	if d.Class != class || d.Digest != digest || d.Outcome == "" {
		return nil, fmt.Errorf("store: the decision log holds another entry at offset %d", off)
	}
	return &d, nil
}
