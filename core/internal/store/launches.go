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
