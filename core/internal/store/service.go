package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"slices"
	"time"
)

// A host capability's acts, as an approval record names them; the record's
// target is the capability.
const (
	ActHostEnable  = "host-enable"
	ActHostDisable = "host-disable"
)

// CapabilityService is service mode: the per-user daemon.
const CapabilityService = "service"

// capabilities are the capabilities a host can be given.
var capabilities = []string{CapabilityService}

// TierHost is the decision log tier a change to a host capability is logged
// under.
const TierHost = "host"

// Capability is what the operator said of one host capability: their words,
// and when they gave them. One never given is not enabled.
type Capability struct {
	Name    string
	Enabled bool
	Words   string
	At      time.Time
}

// Capability reads one host capability.
func (s *Store) Capability(ctx context.Context, name string) (Capability, error) {
	c := Capability{Name: name}
	var at int64
	err := s.db.QueryRowContext(ctx, "SELECT enabled, words, at FROM capabilities WHERE name=?", name).Scan(&c.Enabled, &c.Words, &at)
	if errors.Is(err, sql.ErrNoRows) {
		return c, nil
	}
	c.At = time.Unix(at, 0).UTC()
	return c, busy(err)
}

// SetCapability enables or disables a host capability, only on the approval
// record named, which must name the act, the capability and the commit. The
// row carries the record's words and its time.
func (s *Store) SetCapability(ctx context.Context, name string, enabled bool, approval, commit string) error {
	if !slices.Contains(capabilities, name) {
		return fmt.Errorf("store: %q is not a host capability", name)
	}
	if approval == "" {
		return fmt.Errorf("%w: no approval record is named", ErrNoApproval)
	}
	act, word := ActHostEnable, "enabled"
	if !enabled {
		act, word = ActHostDisable, "disabled"
	}
	now := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		single, err := matchApproval(ctx, tx, ApprovalUse{ID: approval, Act: act, Target: name, Commit: commit}, now)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO capabilities (name, enabled, words, at)
			SELECT ?, ?, words, at FROM approvals WHERE id=?
			ON CONFLICT (name) DO UPDATE SET enabled=excluded.enabled, words=excluded.words, at=excluded.at`,
			name, enabled, approval); err != nil {
			return err
		}
		if single {
			if _, err := tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE id=?", now.Unix(), approval); err != nil {
				return err
			}
		}
		text := fmt.Sprintf("the host capability %s was %s on approval record %s", name, word, approval)
		if _, err := tx.ExecContext(ctx, "INSERT INTO events (kind, body, at) VALUES (?,?,?)", OperatorReport, text, now.Unix()); err != nil {
			return err
		}
		sum := sha256.Sum256([]byte(act + "\x00" + name + "\x00" + approval))
		return s.appendDecision(ctx, tx, DecisionEntry{Outcome: word, Tier: TierHost, Class: act, Reason: text,
			Digest: "sha256:" + hex.EncodeToString(sum[:])}, now)
	})
}

// owed selects the items a push to the operator is owed for: one its timer
// pushed since the seam last took a push for it, and one the operator owns
// once it is delivered. Its argument is the time a push tried since then
// may be tried again from.
const owed = `state IN ('queued','delivered') AND (pushed IS NOT NULL OR (owner='operator' AND kind<>'message' AND state='delivered'))
	AND NOT EXISTS (SELECT 1 FROM inbox_notices AS n WHERE n.item=inbox_items.id
		AND (n.at >= coalesce(pushed,0) OR (n.tried >= coalesce(pushed,0) AND n.tried > ?)))`

// Notifications claims, and returns, the pushes owed to the operator now,
// without the items' text. One claimed is not given again until the
// redelivery interval has passed, and stays owed until Notified says the
// notification seam took it.
func (s *Store) Notifications(ctx context.Context, rt Routing) ([]Push, error) {
	var out []Push
	err := s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now()
		its, err := scan(ctx, tx, owed, now.Add(-rt.Redeliver).Unix())
		if err != nil {
			return err
		}
		out = make([]Push, 0, len(its))
		for _, it := range its {
			if _, err := tx.ExecContext(ctx, `INSERT INTO inbox_notices (item, tried) VALUES (?,?)
				ON CONFLICT (item) DO UPDATE SET tried=excluded.tried`, it.ID, now.Unix()); err != nil {
				return err
			}
			out = append(out, Push{Item: it, Text: summary(it, now.Sub(it.At))})
		}
		return nil
	})
	return out, err
}

// Notified records that the notification seam took the push owed for an item.
func (s *Store) Notified(ctx context.Context, id string) error {
	return s.exec(ctx, "UPDATE inbox_notices SET at=? WHERE item=?", s.clock.Now().Unix(), id)
}

// Due reports whether an inbox pass has work: an item to deliver, a timer to
// fire or a push owed. It only reads, so a caller with nothing due takes no
// write lock.
func (s *Store) Due(ctx context.Context, rt Routing) (bool, error) {
	now := s.clock.Now()
	var due bool
	err := s.db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM inbox_items WHERE state='queued'
		OR (state='delivered' AND delivered <= ?)
		OR (kind IN ('prompt','result') AND state='delivered' AND pushed IS NULL AND at <= ? AND (raised_to IS NULL OR at <= ?))
		OR (`+owed+`))`,
		now.Add(-rt.Redeliver).Unix(), now.Add(-rt.Timer).Unix(), now.Add(-2*rt.Timer).Unix(),
		now.Add(-rt.Redeliver).Unix()).Scan(&due)
	return due, busy(err)
}

// SeenRoot records the planwright root a session's own hook ran from. A
// session with no live row records nothing.
func (s *Store) SeenRoot(ctx context.Context, id, root string) error {
	var known sql.NullString
	err := s.db.QueryRowContext(ctx, "SELECT root FROM sessions WHERE id=? AND state='live'", id).Scan(&known)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && (root == "" || known.String == root)) {
		return nil
	}
	if err != nil {
		return busy(err)
	}
	return s.exec(ctx, "UPDATE sessions SET root=?, updated=? WHERE id=? AND state='live'", root, s.clock.Now().Unix(), id)
}

// SessionRoots are the live sessions and the root each runs from, "" for one
// whose root is not recorded.
func (s *Store) SessionRoots(ctx context.Context) (map[string]string, error) {
	return sessionRoots(ctx, s.db)
}

func sessionRoots(ctx context.Context, q querier) (map[string]string, error) {
	rows, err := q.QueryContext(ctx, "SELECT id, coalesce(root,'') FROM sessions WHERE state='live'")
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	out := map[string]string{}
	for rows.Next() {
		var id, root string
		if err := rows.Scan(&id, &root); err != nil {
			return nil, err
		}
		out[id] = root
	}
	return out, rows.Err()
}

// RaiseStaleRoots raises every live session recorded on a root other than
// the installed one to its owner, as a failure, once for each install it is
// behind. It returns what it raised.
func (s *Store) RaiseStaleRoots(ctx context.Context, rt Routing, installed string) ([]Item, error) {
	if installed == "" {
		return nil, errors.New("store: the installed root is not known")
	}
	roots, err := s.SessionRoots(ctx)
	if err != nil {
		return nil, err
	}
	stale := func(root string) bool { return root != "" && root != installed }
	behind := false
	for _, root := range roots {
		behind = behind || stale(root)
	}
	if !behind {
		return nil, nil
	}
	sum := sha256.Sum256([]byte(installed))
	var out []Item
	err = s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		roots, err := sessionRoots(ctx, tx)
		if err != nil {
			return err
		}
		for id, root := range roots {
			if !stale(root) {
				continue
			}
			item := "stale-root:" + id + ":" + hex.EncodeToString(sum[:8])
			if it, err := itemOf(ctx, tx, item); err != nil {
				return err
			} else if it != nil {
				continue
			}
			src, err := memberOf(ctx, tx, id)
			if err != nil {
				return err
			}
			owner, err := ownerFor(ctx, tx, rt, src)
			if err != nil {
				return err
			}
			it := Item{ID: item, Kind: KindFailure, Program: src.program, Source: id, Owner: owner, State: "queued", At: s.clock.Now().UTC(),
				Body: fmt.Sprintf("session %s runs from %s, but planwright is installed at %s: relaunch it to move it onto the installed version", id, root, installed)}
			if err := s.insertItem(ctx, tx, it); err != nil {
				return err
			}
			out = append(out, it)
		}
		return nil
	})
	return out, err
}
