package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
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
// once it is delivered, but for a session's message and one passed on to a
// session at work on its request. A push tried after its first argument, and
// not after its second, the time now, is not owed yet.
const owed = `state IN ('queued','delivered') AND (pushed IS NOT NULL OR (owner='operator' AND kind NOT IN ('message','thread') AND state='delivered'))
	AND NOT EXISTS (SELECT 1 FROM inbox_notices AS n WHERE n.item=inbox_items.id
		AND (n.at >= coalesce(pushed,0) OR (n.tried >= coalesce(pushed,0) AND n.tried > ? AND n.tried <= ?)))`

// Notifications claims, and returns, the pushes owed to the operator now, the
// oldest first and no more than most, without the items' text. One claimed is
// not given again until the redelivery interval has passed, and stays owed
// until Notified says the notification seam took it.
func (s *Store) Notifications(ctx context.Context, rt Routing, most int) ([]Push, error) {
	var out []Push
	err := s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now()
		its, err := scan(ctx, tx, owed, now.Add(-rt.Redeliver).Unix(), now.Unix())
		if err != nil {
			return err
		}
		out = nil
		for _, it := range its {
			if len(out) == most {
				break
			}
			if !rt.moves(&it) {
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO inbox_notices (item, tried) VALUES (?,?)
				ON CONFLICT (item) DO UPDATE SET tried=excluded.tried`, it.ID, now.Unix()); err != nil {
				return err
			}
			p := Push{Item: it, Text: summary(it, now.Sub(it.At))}
			if it.Kind == KindRequest && it.Source == "core" {
				// The ledger's own push names what is open, and no words of it.
				if err := tx.QueryRowContext(ctx, "SELECT body FROM inbox_items WHERE id=?", it.ID).Scan(&p.Text); err != nil {
					return err
				}
			}
			out = append(out, p)
		}
		return nil
	})
	return out, err
}

// Notified records that the notification seam took the push owed for an item,
// at no time before the one it was owed from, wherever the clock is set.
func (s *Store) Notified(ctx context.Context, id string) error {
	return s.exec(ctx, "UPDATE inbox_notices SET at=max(?, coalesce((SELECT pushed FROM inbox_items WHERE id=item),0)) WHERE item=?",
		s.clock.Now().Unix(), id)
}

// placed selects the items a pass can deliver now. One for a mission control
// no live session holds waits, its timer running.
const placed = `(owner NOT LIKE 'role:%' OR EXISTS (SELECT 1 FROM sessions AS h WHERE h.state='live' AND h.holds=substr(inbox_items.owner,6)))`

// Due reports whether an inbox pass has work: an item to deliver, a timer to
// fire or a push owed. It only reads, so a caller with nothing due takes no
// write lock.
func (s *Store) Due(ctx context.Context, rt Routing) (bool, error) {
	now := s.clock.Now()
	// No list is every session: null, unlike an empty one.
	sources, err := json.Marshal(rt.Sources)
	if err != nil {
		return false, err
	}
	var due bool
	err = s.db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM inbox_items
		WHERE (json_type(?)='null' OR source IN (SELECT value FROM json_each(?))) AND ((state='queued' AND kind<>'outcome' AND `+placed+`)
		OR (state='delivered' AND kind NOT IN ('answer','outcome') AND delivered <= ? AND `+placed+`)
		OR (kind='outcome' AND state IN ('queued','delivered') AND pushed IS NULL AND at <= ?)
		OR (kind IN ('prompt','result','request','follow-up') AND state IN ('queued','delivered') AND pushed IS NULL AND at <= ? AND (raised_to IS NULL OR at <= ?))
		OR (`+owed+`)))`,
		string(sources), string(sources), now.Add(-rt.Redeliver).Unix(), now.Add(-rt.Timer).Unix(), now.Add(-rt.Timer).Unix(), now.Add(-2*rt.Timer).Unix(),
		now.Add(-rt.Redeliver).Unix(), now.Unix()).Scan(&due)
	return due, busy(err)
}

// Fits says whether this executable could open the store at dir as it is, or
// by migrating it, and migrates nothing.
func Fits(ctx context.Context, dir string, wait time.Duration) (err error) {
	if err := errors.Join(Admits(dir), Present(dir)); err != nil {
		return err
	}
	q := url.Values{"mode": {"ro"}, "_pragma": {fmt.Sprintf("busy_timeout(%d)", wait.Milliseconds())}}
	db, err := sql.Open(driverName, (&url.URL{Scheme: "file", Path: filepath.Join(dir, dbName), RawQuery: q.Encode()}).String())
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, db.Close()) }()
	have, recorded, err := (&Store{db: db}).applied(ctx)
	if err != nil {
		return busy(err)
	}
	if have > len(migrations) {
		return fmt.Errorf("%w: the store has schema %d, this executable supports %d", ErrNewerStore, have, len(migrations))
	}
	if len(recorded) != have {
		return fmt.Errorf("%w: schema %d records %d migration(s)", ErrMigrationDiffers, have, len(recorded))
	}
	for i, d := range recorded {
		if d != digest(migrations[i]) {
			return fmt.Errorf("%w: migration %d", ErrMigrationDiffers, i+1)
		}
	}
	return nil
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
	sum := sha256.Sum256([]byte(installed))
	itemFor := func(id string) string { return "stale-root:" + id + ":" + hex.EncodeToString(sum[:8]) }
	stale := func(root string) bool { return root != "" && root != installed }
	// Most turns after an update find every session raised, and take no write
	// lock.
	raised := true
	for id, root := range roots {
		if !stale(root) {
			continue
		}
		it, err := itemOf(ctx, s.db, itemFor(id))
		if err != nil {
			return nil, err
		}
		raised = raised && it != nil
	}
	if raised {
		return nil, nil
	}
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
			item := itemFor(id)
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
