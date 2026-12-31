// Package store is the core's embedded state: one SQLite file in WAL mode, no
// service, forward-only migrations, and credentials redacted before storage.
package store

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"

	"modernc.org/sqlite"
	sqlite3 "modernc.org/sqlite/lib"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	dbName  = "core.db"
	logName = "decisions.jsonl"
)

// policyKey is the knob name grammar planwright's config resolver accepts.
var policyKey = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)

// sessionRelease is the version a release worker's row names.
var sessionRelease = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$`)

// The errors a store reports for its own refusals.
var (
	// ErrNewerStore is a store migrated past this executable's schema.
	ErrNewerStore = errors.New("the store is newer than this executable")
	// ErrBusy is a write lock not free within the busy timeout.
	ErrBusy = errors.New("the store's write lock was not free in time")
	// ErrInRepository is a store directory inside a git work tree.
	ErrInRepository = errors.New("the store may not sit inside a repository")
	// ErrPermissions is a store file or directory others can reach.
	ErrPermissions = errors.New("the store must be readable by its user only")
	// ErrMigrationDiffers is a store whose applied migrations differ from the
	// ones this executable holds.
	ErrMigrationDiffers = errors.New("the store applied a migration this executable does not hold")
	// ErrNotRelease is a non-release build asked to open the operator's store.
	ErrNotRelease = errors.New("only a release build opens the operator's store")
)

// release is "true" only in an executable the release recipe linked
// (scripts/core-dist.sh stamps it with -X); no caller can set it.
var release string

// Release reports whether this executable is a release build, the only kind
// that opens the operator's store.
func Release() bool { return release == "true" }

// Session is a stored session row.
type Session = call.Session

// Options configure one store.
type Options struct {
	Dir         string
	BusyTimeout time.Duration
	// Snapshots is how many snapshots are kept.
	Snapshots int
	// Clock stamps every record and is required: Open reads it once and
	// refuses when there is none or reading it panics. There is no default,
	// so no store reads the real clock unasked.
	Clock clock.Clock
}

// Store is an open store.
type Store struct {
	db    *sql.DB
	opts  Options
	clock clock.Clock
	// migrated is set once the store has this executable's schema, which
	// the exports read.
	migrated bool
}

// Admits says whether Open would take dir as a place for a store, by the
// checks it makes before it creates anything there. A caller that keeps a
// file of its own beside the store asks first.
func Admits(dir string) error {
	if !filepath.IsAbs(dir) {
		return fmt.Errorf("store: %q is not an absolute directory", dir)
	}
	if err := outsideRepository(dir); err != nil {
		return err
	}
	if release != "true" {
		return notOperatorStore(dir)
	}
	return nil
}

// Present says whether dir already holds a store, creating nothing. A
// reader that must not make a fresh, empty store asks before Open.
func Present(dir string) error {
	fi, err := os.Lstat(filepath.Join(dir, dbName))
	if err != nil {
		return fmt.Errorf("store: no store at %q: %w", dir, err)
	}
	if !fi.Mode().IsRegular() {
		return fmt.Errorf("store: no store at %q: its database is not a regular file", dir)
	}
	return nil
}

// Open opens or creates the store at o.Dir, migrating it to this
// executable's schema.
func Open(ctx context.Context, o Options) (*Store, error) { return openWith(ctx, o, migrations) }

func openWith(ctx context.Context, o Options, steps []string) (*Store, error) {
	if !filepath.IsAbs(o.Dir) || o.BusyTimeout < time.Millisecond || o.Snapshots < 1 {
		return nil, errors.New("store: want an absolute directory, a busy timeout of at least a millisecond and a snapshot count")
	}
	if !readable(o.Clock) {
		return nil, errors.New("store: want a clock that can be read")
	}
	if err := Admits(o.Dir); err != nil {
		return nil, err
	}
	// The directory checked below is the one opened. Not before Admits, which
	// a build that is not a release needs to see the path as given.
	o.Dir = filepath.Clean(o.Dir)
	if err := os.MkdirAll(o.Dir, 0o700); err != nil {
		return nil, err
	}
	if err := userOnly(o.Dir); err != nil {
		return nil, err
	}
	file := filepath.Join(o.Dir, dbName)
	f, err := os.OpenFile(file, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := f.Close(); err != nil {
		return nil, err
	}
	if err := userOnly(file); err != nil {
		return nil, err
	}
	// Every transaction takes the write lock up front, so a writer never
	// upgrades a read halfway.
	q := url.Values{"_txlock": {"immediate"}, "_pragma": {
		fmt.Sprintf("busy_timeout(%d)", o.BusyTimeout.Milliseconds()),
		"journal_mode(WAL)", "foreign_keys(1)", "synchronous(NORMAL)",
	}}
	db, err := sql.Open(driverName, (&url.URL{Scheme: "file", Path: file, RawQuery: q.Encode()}).String())
	if err != nil {
		return nil, err
	}
	s := &Store{db: db, opts: o, clock: o.Clock}
	if err := s.migrate(ctx, steps); err != nil {
		return nil, errors.Join(fmt.Errorf("store %s: %w", file, busy(err)), db.Close())
	}
	// A test opens the store at an earlier schema, which has no exports.
	if s.migrated = len(steps) >= len(migrations); s.migrated {
		_ = s.flushExports(ctx)
	}
	return s, nil
}

// readable reports whether clk gives a reading. A nil pointer of a clock type
// is not a nil Clock and panics when read, so the clock is read once here
// rather than compared to nil.
func readable(clk clock.Clock) (ok bool) {
	if clk == nil {
		return false
	}
	defer func() {
		if recover() != nil {
			ok = false
		}
	}()
	clk.Now()
	return true
}

// driverName is the database/sql name the SQLite driver registers.
const driverName = "sqlite"

// Close closes the store's database.
func (s *Store) Close() error { return s.db.Close() }

// lstat looks up a .git entry; a test stands in for one it cannot read.
var lstat = os.Lstat

func outsideRepository(dir string) error {
	p := filepath.Clean(dir)
	for existing := p; ; existing = filepath.Dir(existing) {
		resolved, err := filepath.EvalSymlinks(existing)
		if err != nil && existing != filepath.Dir(existing) {
			continue
		}
		if err != nil {
			return err
		}
		for ; ; resolved = filepath.Dir(resolved) {
			if _, err := lstat(filepath.Join(resolved, ".git")); err == nil {
				return fmt.Errorf("%w: %s", ErrInRepository, dir)
			} else if !errors.Is(err, os.ErrNotExist) {
				// A .git the store cannot look at may be a repository.
				return fmt.Errorf("store: cannot tell whether %s is in a repository: %w", dir, err)
			}
			if resolved == filepath.Dir(resolved) {
				return nil
			}
		}
	}
}

func userOnly(p string) error {
	fi, err := os.Lstat(p)
	if err != nil {
		return err
	}
	if fi.Mode().Perm()&0o077 != 0 || fi.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("%w: %s", ErrPermissions, p)
	}
	return nil
}

// busy marks an error SQLite raised for a lock it could not take in time.
func busy(err error) error {
	var se *sqlite.Error
	// An extended result code keeps its primary code in the low byte, so the
	// mask also takes SQLite's SQLITE_BUSY_* variants.
	if errors.As(err, &se) && se.Code()&0xff == sqlite3.SQLITE_BUSY {
		return fmt.Errorf("%w: %w", ErrBusy, err)
	}
	return err
}

func (s *Store) migrate(ctx context.Context, steps []string) error {
	for {
		have, recorded, err := s.applied(ctx)
		if err != nil {
			return err
		}
		if have > len(steps) {
			return fmt.Errorf("%w: the store has schema %d, this executable supports %d", ErrNewerStore, have, len(steps))
		}
		if len(recorded) != have {
			return fmt.Errorf("%w: the store records a digest for %d of its %d migrations, so it cannot be shown to match", ErrMigrationDiffers, len(recorded), have)
		}
		for i, d := range recorded {
			if d != digest(steps[i]) {
				return fmt.Errorf("%w: migration %d differs from the one the store applied, so this executable was built from another migration list", ErrMigrationDiffers, i+1)
			}
		}
		if have == len(steps) {
			return nil
		}
		if have > 0 {
			if err := s.Snapshot(ctx); err != nil {
				return fmt.Errorf("no snapshot, so no migration: %w", err)
			}
		}
		err = s.write(ctx, func(tx *sql.Tx) error {
			// Another process may have migrated while this one waited.
			var now int
			if err := tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&now); err != nil || now != have {
				return err
			}
			if _, err := tx.ExecContext(ctx, appliedTable); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, steps[have]); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, "INSERT INTO applied_migrations (position, digest) VALUES (?, ?)", have+1, digest(steps[have])); err != nil {
				return err
			}
			_, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version = %d", have+1))
			return err
		})
		if err != nil {
			return fmt.Errorf("migration %d: %w", have+1, err)
		}
	}
}

// appliedTable sits outside the migration list, as user_version does: the
// record of the list cannot be an entry in it.
const appliedTable = `CREATE TABLE IF NOT EXISTS applied_migrations (
  position INTEGER PRIMARY KEY, digest TEXT NOT NULL
) STRICT`

// digest is what the store records for an applied migration, and what
// migrations.sum lists for it.
func digest(step string) string {
	h := sha256.Sum256([]byte(step))
	return hex.EncodeToString(h[:])
}

// applied reads the schema version and the recorded digests, in position
// order, from one statement, so a migration committing meanwhile cannot fall
// between them.
func (s *Store) applied(ctx context.Context) (int, []string, error) {
	var have int
	var recorded bool
	err := s.db.QueryRowContext(ctx, `SELECT user_version, EXISTS (SELECT 1 FROM sqlite_schema
		WHERE type='table' AND name='applied_migrations') FROM pragma_user_version`).Scan(&have, &recorded)
	// The table comes with the first migration, in its transaction, and is
	// never dropped.
	if err != nil || !recorded {
		return have, nil, err
	}
	rows, err := s.db.QueryContext(ctx, `SELECT v.user_version, m.position, m.digest
		FROM pragma_user_version AS v LEFT JOIN applied_migrations AS m ORDER BY m.position`)
	if err != nil {
		return 0, nil, err
	}
	defer rows.Close()
	var digests []string
	for rows.Next() {
		var pos sql.NullInt64
		var d sql.NullString
		if err := rows.Scan(&have, &pos, &d); err != nil {
			return 0, nil, err
		}
		if !pos.Valid {
			continue
		}
		if pos.Int64 != int64(len(digests)+1) {
			return 0, nil, fmt.Errorf("%w: the store's record of applied migrations skips position %d", ErrMigrationDiffers, len(digests)+1)
		}
		digests = append(digests, d.String)
	}
	return have, digests, rows.Err()
}

// notOperatorStore refuses a directory inside the Claude directory, the plugin
// data directory or the PLANWRIGHT_CORE_HOME override, where a release build
// keeps the operator's store, or
// one it cannot tell apart from them. Case is folded, since macOS file systems
// usually fold it.
func notOperatorStore(dir string) error {
	if filepath.Clean(dir) != dir {
		// Lexical cleaning reads a .. after a link differently from the file
		// system.
		return fmt.Errorf("%w: %s is not a clean path, so it cannot be told from the operator's store", ErrNotRelease, dir)
	}
	var homes []string
	for _, v := range []string{"CLAUDE_CONFIG_DIR", "CLAUDE_DIR"} {
		if p := os.Getenv(v); p != "" {
			homes = append(homes, p)
		}
	}
	if home, err := os.UserHomeDir(); err == nil {
		homes = append(homes, filepath.Join(home, ".claude"))
	}
	if len(homes) == 0 {
		return fmt.Errorf("%w: neither HOME nor a Claude directory is set, so %s cannot be told from the operator's store", ErrNotRelease, dir)
	}
	// These name a data home, not the Claude directory, so alone they cannot
	// show that no other copy of the operator's store exists.
	for _, v := range []string{"CLAUDE_PLUGIN_DATA", "PLANWRIGHT_CORE_HOME"} {
		if p := os.Getenv(v); p != "" {
			homes = append(homes, p)
		}
	}
	at := strings.ToLower(resolved(dir))
	for _, h := range homes {
		h, err := filepath.Abs(h)
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(strings.ToLower(resolved(h)), at)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return fmt.Errorf("%w: %s is inside %s", ErrNotRelease, dir, h)
		}
	}
	return nil
}

// resolved follows the links in the longest part of the clean path p that
// exists.
func resolved(p string) string {
	rest := ""
	for {
		if r, err := filepath.EvalSymlinks(p); err == nil {
			return filepath.Join(r, rest)
		}
		parent := filepath.Dir(p)
		if parent == p {
			return filepath.Join(p, rest)
		}
		rest = filepath.Join(filepath.Base(p), rest)
		p = parent
	}
}

// write runs f in one transaction, then writes the text exports it made due.
// A failed export leaves the change standing and the export due.
func (s *Store) write(ctx context.Context, f func(*sql.Tx) error) error {
	err := s.transact(ctx, f)
	if err == nil && s.migrated {
		_ = s.flushExports(ctx)
	}
	return err
}

// transact runs f in one transaction holding the write lock from the start.
//
// database/sql rolls back a transaction whose context ends, freeing the lock
// while f may still be working outside the database: another writer could
// then take a decision's log offset before that decision's line lands, and a
// statement f runs once its point of no return is past would fail. The
// transaction runs on a context the caller's cancel does not end. ctx can
// still end the wait for the lock, and reaches f through the statements f runs
// with it. SQLite also rolls back the whole transaction when a cancel
// interrupts a write statement, so a statement f runs past its point of no
// return must not run on ctx.
func (s *Store) transact(ctx context.Context, f func(*sql.Tx) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	txCtx, end := context.WithCancel(context.WithoutCancel(ctx))
	defer end()
	detach := context.AfterFunc(ctx, end)
	tx, err := s.db.BeginTx(txCtx, nil)
	if !detach() {
		if err == nil {
			_ = tx.Rollback()
		}
		return ctx.Err()
	}
	if err != nil {
		return busy(err)
	}
	// A callback that panics must not keep the write lock; after a commit the
	// rollback does nothing, and its error says only that.
	defer func() { _ = tx.Rollback() }()
	if err := f(tx); err != nil {
		return busy(err)
	}
	return busy(tx.Commit())
}

func (s *Store) exec(ctx context.Context, q string, args ...any) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, q, args...)
		return err
	})
}

// snapshots lists the snapshots oldest first. An empty file is a copy a crash
// cut short, or a name still being written, and is no snapshot.
func (s *Store) snapshots() ([]string, error) {
	found, err := filepath.Glob(filepath.Join(s.opts.Dir, "snapshots", "*.db"))
	var whole []string
	for _, p := range found {
		if fi, err := os.Stat(p); err == nil && fi.Size() > 0 {
			whole = append(whole, p)
		}
	}
	sort.Strings(whole)
	return whole, err
}

// stampOf reads the clock reading a snapshot's name starts with.
func stampOf(p string) (int64, bool) {
	stamp, _, _ := strings.Cut(filepath.Base(p), "-")
	at, err := strconv.ParseInt(stamp, 10, 64)
	return at, err == nil
}

// removeFile removes a pruned snapshot; a test stands in for another process.
var removeFile = os.Remove

// Snapshot copies the store and drops the oldest copies past the kept count.
func (s *Store) Snapshot(ctx context.Context) error {
	dir := filepath.Join(s.opts.Dir, "snapshots")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	kept, err := s.snapshots()
	if err != nil {
		return err
	}
	// A clock that reads the same twice must not make a snapshot, and so a
	// migration, impossible: the sequence keeps names apart and in order. One
	// that steps back must not name the new copy older than the newest kept.
	at := s.clock.Now().UnixNano()
	if len(kept) > 0 {
		if newest, ok := stampOf(kept[len(kept)-1]); ok && newest >= at {
			at = newest + 1
		}
	}
	var name string
	for seq := 0; ; seq++ {
		if seq == 1000 {
			return fmt.Errorf("store: no free snapshot name for %d", at)
		}
		name = filepath.Join(dir, fmt.Sprintf("%020d-%03d.db", at, seq))
		f, err := os.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			return err
		}
		if err := f.Close(); err != nil {
			return errors.Join(err, os.Remove(name))
		}
		break
	}
	// The copy is written beside its name and renamed over it whole, so a crash
	// leaves an empty name, never a partial snapshot.
	// Created first, empty and owner-only, since VACUUM INTO would make it
	// under the process umask.
	tmp := name + ".tmp"
	t, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		os.Remove(name)
		return err
	}
	if err := t.Close(); err != nil {
		os.Remove(tmp)
		os.Remove(name)
		return err
	}
	if _, err := s.db.ExecContext(ctx, "VACUUM INTO ?", tmp); err != nil {
		os.Remove(tmp)
		os.Remove(name)
		return busy(err)
	}
	if err := os.Rename(tmp, name); err != nil {
		os.Remove(tmp)
		os.Remove(name)
		return err
	}
	if kept, err = s.snapshots(); err != nil {
		return err
	}
	for i := 0; len(kept)-i > s.opts.Snapshots && kept[i] != name; i++ {
		// Another process pruning the same copy first has lost nothing.
		if err := removeFile(kept[i]); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

// SnapshotIfDue takes a snapshot when the newest is older than interval.
func (s *Store) SnapshotIfDue(ctx context.Context, interval time.Duration) (bool, error) {
	kept, err := s.snapshots()
	if err != nil {
		return false, err
	}
	if len(kept) > 0 {
		if at, ok := stampOf(kept[len(kept)-1]); ok && s.clock.Now().Sub(time.Unix(0, at)) < interval {
			return false, nil
		}
	}
	return true, s.Snapshot(ctx)
}

// rowValues checks a session row and gives its list columns as stored.
func rowValues(r Session) (protected, policy string, err error) {
	if r.ID == "" || !call.KnownType(r.Type) {
		return "", "", errors.New("store: a session row needs an id and a known type")
	}
	p, err := json.Marshal(r.Protected)
	if err != nil {
		return "", "", err
	}
	if r.Protected == nil {
		p = []byte("[]")
	}
	for k, v := range r.Policy {
		if !policyKey.MatchString(k) || v == "" || strings.ContainsFunc(v, unicode.IsControl) {
			return "", "", fmt.Errorf("store: policy value for %q is malformed", k)
		}
	}
	q, err := json.Marshal(r.Policy)
	if err != nil {
		return "", "", err
	}
	if r.Policy == nil {
		q = []byte("{}")
	}
	if (r.Repo != "" && !verb.WellFormed(verb.Repo, r.Repo)) || (r.Release != "" && !sessionRelease.MatchString(r.Release)) {
		return "", "", errors.New("store: a session row's repository is owner/name and its release a version")
	}
	return string(p), string(q), nil
}

// PutSession writes a session row. It writes no launch record and no
// attended mark: those come from LaunchSession and RegisterSelf alone.
func (s *Store) PutSession(ctx context.Context, r Session) error {
	protected, policy, err := rowValues(r)
	if err != nil {
		return err
	}
	at := s.clock.Now().Unix()
	return s.exec(ctx, `INSERT INTO sessions (id,type,program,owner,unit,branch,pr,worktree,protected,policy,repo,release,created,updated)
		VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET type=excluded.type, program=excluded.program,
		owner=excluded.owner, unit=excluded.unit, branch=excluded.branch, pr=excluded.pr,
		worktree=excluded.worktree, protected=excluded.protected, policy=excluded.policy, repo=excluded.repo,
		release=excluded.release, updated=excluded.updated`,
		r.ID, r.Type, r.Program, r.Owner, r.Unit, r.Branch, r.PR, r.Worktree, protected, policy,
		r.Repo, r.Release, at, at)
}

// SessionFor returns the row of the session the harness says made the call,
// or nil when there is none. Nothing the call itself carries is read.
func (s *Store) SessionFor(ctx context.Context, hookInput []byte) (*Session, error) {
	id, err := harnessSession(hookInput)
	if err != nil {
		return nil, err
	}
	return s.Session(ctx, id)
}

// Session returns the live row of the session with the id the harness gave
// it, or nil when there is none.
func (s *Store) Session(ctx context.Context, id string) (*Session, error) {
	var r Session
	var protected, policy string
	err := s.db.QueryRowContext(ctx, `SELECT id,type,coalesce(program,''),coalesce(owner,''),coalesce(unit,''),
		coalesce(branch,''),coalesce(pr,''),coalesce(worktree,''),protected,policy,coalesce(repo,''),coalesce(release,''),
		coalesce(scratch,'') FROM sessions WHERE id=? AND state='live'`, id).
		Scan(&r.ID, &r.Type, &r.Program, &r.Owner, &r.Unit, &r.Branch, &r.PR, &r.Worktree, &protected, &policy, &r.Repo, &r.Release,
			&r.Scratch)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // no row is the engine's "no-row" input, not a failure
	}
	if err != nil {
		return nil, busy(err)
	}
	if err := json.Unmarshal([]byte(protected), &r.Protected); err != nil {
		return nil, err
	}
	if err := json.Unmarshal([]byte(policy), &r.Policy); err != nil {
		return nil, err
	}
	return &r, nil
}

// harnessSession reads the top-level session_id, refusing a repeated one:
// parsers disagree on which of two wins.
func harnessSession(b []byte) (string, error) {
	dec := json.NewDecoder(bytes.NewReader(b))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return "", errors.New("store: the hook input is not an object")
	}
	id, seen := "", 0
	for dec.More() {
		k, err := dec.Token()
		if err != nil {
			return "", err
		}
		var v json.RawMessage
		if err := dec.Decode(&v); err != nil {
			return "", err
		}
		if key, _ := k.(string); strings.EqualFold(key, "session_id") {
			seen++
			if err := json.Unmarshal(v, &id); err != nil {
				return "", err
			}
		}
	}
	if _, err := dec.Token(); err != nil {
		return "", err
	}
	if _, err := dec.Token(); err != io.EOF {
		return "", errors.New("store: the hook input holds more than one object")
	}
	if seen != 1 || id == "" {
		return "", errors.New("store: the hook input names no single session")
	}
	return id, nil
}

// PutRule writes a rule of no program.
func (s *Store) PutRule(ctx context.Context, id, text string) error {
	return s.exec(ctx, "INSERT INTO rules (id,text,at) VALUES (?,?,?) ON CONFLICT(program,id) DO UPDATE SET text=excluded.text, at=excluded.at",
		id, redact.Text(text), s.clock.Now().Unix())
}

// PutPrompt stores a prompt envelope.
func (s *Store) PutPrompt(ctx context.Context, id, session, envelope string) error {
	return s.exec(ctx, "INSERT INTO prompts (id,session,envelope,at) VALUES (?,?,?,?)",
		id, session, redact.Text(envelope), s.clock.Now().Unix())
}

// AddEvent appends an event.
func (s *Store) AddEvent(ctx context.Context, session, kind, body string) error {
	return s.exec(ctx, "INSERT INTO events (session,kind,body,at) VALUES (?,?,?,?)",
		session, kind, redact.Text(body), s.clock.Now().Unix())
}

// DecisionEntry is one line of the decision log.
type DecisionEntry struct {
	At      string `json:"at"`
	Session string `json:"session"`
	// Kind is the session's type, where one is known.
	Kind    string `json:"kind,omitempty"`
	Program string `json:"program,omitempty"`
	// Event is the hook event the entry was written at, where a hook wrote it.
	Event   string `json:"event,omitempty"`
	Tool    string `json:"tool,omitempty"`
	ToolUse string `json:"tool_use,omitempty"`
	// Verb is the core verb a harness refusal names.
	Verb    string `json:"verb,omitempty"`
	Outcome string `json:"outcome"`
	Tier    string `json:"tier"`
	Class   string `json:"class,omitempty"`
	Reason  string `json:"reason,omitempty"`
	// Path is where a refusal outside the floor sends the act instead, as
	// kind:name.
	Path   string `json:"path,omitempty"`
	Digest string `json:"digest"`
	// Call is the digest of the call apart from its session: equal for two
	// sessions of one kind making the same call.
	Call string `json:"call,omitempty"`
	// Floor names the floor acts an allowed call holds: a floor disagreement.
	Floor string `json:"floor,omitempty"`
	// Uncounted says why a shadow run left the call out of its window's
	// differences.
	Uncounted string `json:"uncounted,omitempty"`
	// Detail is what an excused difference held.
	Detail string `json:"detail,omitempty"`
}

// Excused is the outcome of a difference a slice's own list excuses.
const Excused = "excused"

// ExcusedBy returns every excused difference logged for a slice, oldest first.
func (s *Store) ExcusedBy(ctx context.Context, slice string) ([]DecisionEntry, error) {
	return s.logLines(ctx, "SELECT log_offset FROM decisions WHERE outcome=? AND class=? ORDER BY id", Excused, slice)
}

// DecisionsOf returns every entry logged under a class, oldest first.
func (s *Store) DecisionsOf(ctx context.Context, class string) ([]DecisionEntry, error) {
	return s.logLines(ctx, "SELECT log_offset FROM decisions WHERE class=? ORDER BY id", class)
}

// Decisions returns the entries logged from since up to, not including,
// until, oldest first. It reads each by its index row, so a line no row
// points at (a part line, or one whose index write failed) is never an entry;
// a row whose line is gone or is no entry is an error, not a decision left
// out.
func (s *Store) Decisions(ctx context.Context, since, until time.Time) ([]DecisionEntry, error) {
	if !since.Before(until) {
		return nil, errors.New("store: the window is empty")
	}
	return s.logLines(ctx, "SELECT log_offset FROM decisions WHERE at >= ? AND at < ? ORDER BY id", since.Unix(), until.Unix())
}

// logLines reads the entries at the log offsets a query of the index gives.
func (s *Store) logLines(ctx context.Context, offsetsOf string, args ...any) ([]DecisionEntry, error) {
	rows, err := s.db.QueryContext(ctx, offsetsOf, args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var offsets []int64
	for rows.Next() {
		var off int64
		if err := rows.Scan(&off); err != nil {
			return nil, err
		}
		offsets = append(offsets, off)
	}
	if err := rows.Err(); err != nil || len(offsets) == 0 {
		return nil, err
	}
	f, err := os.Open(filepath.Join(s.opts.Dir, logName))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	out := make([]DecisionEntry, 0, len(offsets))
	for _, off := range offsets {
		line, err := bufio.NewReader(io.NewSectionReader(f, off, 1<<62)).ReadBytes('\n')
		if err != nil && err != io.EOF {
			return nil, err
		}
		var d DecisionEntry
		if err := json.Unmarshal(line, &d); err != nil {
			return nil, fmt.Errorf("store: the decision log holds no entry at offset %d: %w", off, err)
		}
		out = append(out, d)
	}
	return out, nil
}

// SessionID reads the session the harness says made the call, by the rules
// SessionFor reads it, with no store row needed.
func SessionID(hookInput []byte) (string, error) { return harnessSession(hookInput) }

// LogDecision appends to the log file, then indexes the line. The write lock
// spans both, so an index row always points at a whole line. ctx is checked
// before the line is written and once it is: an end before writes nothing, an
// end between leaves the line in the log unindexed, both returning ctx's error;
// an end after the second check no longer stops the decision.
func (s *Store) LogDecision(ctx context.Context, d DecisionEntry) error {
	at := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error { return s.appendDecision(ctx, tx, d, at) })
}

// appendDecision writes one line and its index row inside tx.
func (s *Store) appendDecision(ctx context.Context, tx *sql.Tx, d DecisionEntry, at time.Time) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	d.At, d.Reason, d.Detail = at.Format(time.RFC3339), redact.Text(d.Reason), redact.Text(d.Detail)
	line, err := json.Marshal(d)
	if err != nil {
		return err
	}
	path := filepath.Join(s.opts.Dir, logName)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	fi, err := f.Stat()
	if err != nil {
		return errors.Join(err, f.Close())
	}
	off, line := fi.Size(), append(line, '\n')
	if off > 0 {
		last := make([]byte, 1)
		if _, err := f.ReadAt(last, off-1); err != nil {
			return errors.Join(err, f.Close())
		}
		// A part line an earlier failed write left ends here, so this
		// line starts a line of its own.
		if last[0] != '\n' {
			line, off = append([]byte{'\n'}, line...), off+1
		}
	}
	// A line the file system did not take whole, a failed close
	// included, must not be indexed.
	_, err = f.Write(line)
	err = errors.Join(err, f.Close())
	if err == nil {
		err = ctx.Err()
	}
	if err != nil {
		// What was written stays, unindexed, even a part line, which the
		// next line ends first: readers go by the index, never by the file
		// alone.
		return err
	}
	// Not ctx: once the line is written and ctx checked, a cancel no longer
	// stops the decision. A failed INSERT leaves the line unindexed too;
	// trimming it back could cut a line another writer appended once SQLite
	// had rolled this transaction back itself.
	_, err = tx.ExecContext(context.WithoutCancel(ctx), "INSERT INTO decisions (session,outcome,tier,class,digest,call,tool_use,log_offset,at) VALUES (?,?,?,?,?,nullif(?,''),nullif(?,''),?,?)",
		d.Session, d.Outcome, d.Tier, d.Class, d.Digest, d.Call, d.ToolUse, off, at.Unix())
	return err
}

// Limit bounds a table by age and by rows; zero leaves that bound off.
type Limit struct {
	MaxAge  time.Duration
	MaxRows int
}

// Prune trims one table to its limit and records what it removed.
func (s *Store) Prune(ctx context.Context, table string, l Limit) (int64, error) {
	if !prunable[table] {
		return 0, fmt.Errorf("store: %q is not pruned", table)
	}
	if l.MaxAge <= 0 && l.MaxRows <= 0 {
		return 0, errors.New("store: a retention limit needs an age or a row count")
	}
	var total int64
	now := s.clock.Now()
	err := s.write(ctx, func(tx *sql.Tx) error {
		del := func(q string, args ...any) error {
			r, err := tx.ExecContext(ctx, q, args...)
			if err != nil {
				return err
			}
			n, err := r.RowsAffected()
			total += n
			return err
		}
		keep := ""
		switch table {
		case "decisions":
			// A slice's go-live report shows those that say what they held,
			// however late it comes; no column here tells them from the rest.
			keep = "outcome<>'" + Excused + "' AND "
		case "prompts":
			keep = "state<>'pending' AND id NOT IN (SELECT prompt FROM inbox) AND "
		case "inbox_items":
			// Only what its owner has read, and an answer once its asking
			// session has it. What raised a thing still open stays, or the
			// thing would be raised again.
			keep = `(state='read' OR (state='answered' AND sent IS NOT NULL))
				AND NOT (kind='follow-up' AND coalesce(refers,'') IN (SELECT id FROM work_products WHERE kind='follow-up' AND state='open'))
				AND NOT (kind='request' AND coalesce(refers,'') IN (SELECT id FROM requests WHERE state='open')) AND `
		}
		if l.MaxAge > 0 {
			if err := del("DELETE FROM "+table+" WHERE "+keep+"at < ?", now.Add(-l.MaxAge).Unix()); err != nil {
				return err
			}
		}
		if l.MaxRows > 0 {
			if err := del("DELETE FROM "+table+" WHERE "+keep+"rowid NOT IN (SELECT rowid FROM "+table+
				" ORDER BY at DESC, rowid DESC LIMIT ?)", l.MaxRows); err != nil {
				return err
			}
		}
		if total == 0 {
			return nil
		}
		if table == "inbox_items" {
			// What a prompt asked is withdrawn with it.
			if _, err := tx.ExecContext(ctx, `UPDATE asks SET state='withdrawn' WHERE state='open' AND prompt IS NOT NULL
				AND prompt NOT IN (SELECT id FROM inbox_items)`); err != nil {
				return err
			}
		}
		_, err := tx.ExecContext(ctx, "INSERT INTO prunings (subject,rows,rule,at) VALUES (?,?,?,?)",
			table, total, fmt.Sprintf("age %s, rows %d", l.MaxAge, l.MaxRows), now.Unix())
		return err
	})
	if err != nil {
		return 0, err
	}
	return total, nil
}
