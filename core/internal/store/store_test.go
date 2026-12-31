package store

import (
	"bytes"
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"modernc.org/sqlite"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/prepared"
)

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

func options(t *testing.T) Options {
	t.Helper()
	return Options{
		Dir:         filepath.Join(t.TempDir(), "core"),
		BusyTimeout: 100 * time.Millisecond,
		Snapshots:   3,
		Clock:       clock.NewFake(epoch),
	}
}

// fake is the settable clock options gives a store.
func fake(s *Store) *clock.Fake {
	f, ok := s.clock.(*clock.Fake)
	if !ok {
		panic("the store does not hold the fake clock options gives it")
	}
	return f
}

// openFresh opens o.Dir as it stands, putting no copy there first. A test about
// how Open makes or migrates a store, about snapshots or about two openers at
// once uses it, never open.
func openFresh(t *testing.T, o Options) *Store {
	t.Helper()
	s, err := Open(context.Background(), o)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

// open is openFresh over a copy of what Open makes of an empty place, where
// nothing is there yet: migrating one costs a test more than all else it does.
func open(t *testing.T, o Options) *Store {
	t.Helper()
	if _, err := os.Lstat(o.Dir); errors.Is(err, os.ErrNotExist) {
		copyStore(t, o)
	}
	return openFresh(t, o)
}

// copyStore puts at o.Dir a copy of what Open makes of an empty place.
func copyStore(t *testing.T, o Options) {
	t.Helper()
	name := fmt.Sprintf("store %d %d", o.Clock.Now().UnixNano(), o.Snapshots)
	prepared.Dir(t, name, o.Dir, func(at string) error {
		fresh := o
		fresh.Dir = at
		s, err := Open(context.Background(), fresh)
		if err != nil {
			return err
		}
		return s.Close()
	})
}

// The copy open works on is the store Open makes: the same schema, version and
// applied migrations, and the same file names and modes.
func TestACopiedStoreIsAFreshOne(t *testing.T) {
	seen := func(put func(*testing.T, Options)) string {
		o := options(t)
		put(t, o)
		s := openFresh(t, o)
		var files []string
		err := filepath.WalkDir(o.Dir, func(p string, d os.DirEntry, err error) error {
			if err != nil {
				return err
			}
			fi, err := d.Info()
			if err != nil {
				return err
			}
			files = append(files, strings.TrimPrefix(p, o.Dir)+" "+fi.Mode().String())
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
		return strings.Join([]string{
			"version " + s.one(t, "PRAGMA user_version"),
			s.one(t, "SELECT group_concat(position||' '||digest, char(10)) FROM (SELECT * FROM applied_migrations ORDER BY position)"),
			s.one(t, "SELECT group_concat(type||' '||name||' '||ifnull(sql,''), char(10)) FROM (SELECT * FROM sqlite_schema ORDER BY type, name)"),
			strings.Join(files, "\n"),
		}, "\n")
	}
	fresh := seen(func(*testing.T, Options) {})
	copied := seen(func(t *testing.T, o Options) {
		t.Helper()
		copyStore(t, o)
		// Open would make good a copy that held nothing.
		if fi, err := os.Stat(filepath.Join(o.Dir, dbName)); err != nil || fi.Size() == 0 {
			t.Fatalf("the copy holds no store before it is opened: %v", err)
		}
	})
	if fresh != copied {
		t.Errorf("a copied store holds\n%s\na fresh one\n%s", copied, fresh)
	}
	if want := fmt.Sprintf("version %d\n", len(migrations)); !strings.HasPrefix(fresh, want) {
		t.Errorf("a fresh store reads %.20q, want %q", fresh, want)
	}
}

func (s *Store) one(t *testing.T, q string, args ...any) string {
	t.Helper()
	var v sql.NullString
	if err := s.db.QueryRowContext(t.Context(), q, args...).Scan(&v); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
	return v.String
}

// REQ-B1.2: WAL, with no service running, and FTS5 in the build.
func TestOpensInWALWithEveryTable(t *testing.T) {
	s := openFresh(t, options(t))
	if m := s.one(t, "PRAGMA journal_mode"); m != "wal" {
		t.Errorf("journal mode %q", m)
	}
	for _, table := range []string{"sessions", "leases", "events", "prompts", "inbox", "approvals",
		"rules", "duties", "step_records", "decisions", "capabilities", "prunings", "live_switches",
		"shadow_windows", "shadow_tallies", "processes", "event_subjects", "event_requests", "event_drops",
		"event_wakes", "work_products", "exports_due", "collection_candidates", "collections"} {
		if s.one(t, "SELECT count(*) FROM sqlite_master WHERE type='table' AND name=?", table) != "1" {
			t.Errorf("no table %s", table)
		}
	}
	if s.one(t, "SELECT sqlite_compileoption_used('ENABLE_FTS5')") != "1" {
		t.Error("the build has no FTS5")
	}
}

// REQ-B1.9: store files are user-only and never inside a repository.
func TestFilesAreUserOnlyAndOutsideRepositories(t *testing.T) {
	o := options(t)
	openFresh(t, o)
	for p, want := range map[string]os.FileMode{o.Dir: 0o700, filepath.Join(o.Dir, dbName): 0o600} {
		fi, err := os.Stat(p)
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != want {
			t.Errorf("%s is %o, want %o", p, fi.Mode().Perm(), want)
		}
	}
	for _, marker := range []string{"dir", "file"} {
		repo := t.TempDir()
		git := filepath.Join(repo, ".git")
		mk := func() error { return os.Mkdir(git, 0o755) }
		if marker == "file" {
			mk = func() error { return os.WriteFile(git, []byte("gitdir: x"), 0o644) }
		}
		if err := mk(); err != nil {
			t.Fatal(err)
		}
		o := options(t)
		o.Dir = filepath.Join(repo, "a", "b")
		if _, err := Open(context.Background(), o); !errors.Is(err, ErrInRepository) {
			t.Errorf(".git %s: %v", marker, err)
		}
		link := filepath.Join(t.TempDir(), "link")
		if err := os.Symlink(repo, link); err != nil {
			t.Fatal(err)
		}
		o.Dir = filepath.Join(link, "a")
		if _, err := Open(context.Background(), o); !errors.Is(err, ErrInRepository) {
			t.Errorf(".git %s through a link: %v", marker, err)
		}
	}
	loose := options(t)
	if err := os.MkdirAll(loose.Dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(loose.Dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(context.Background(), loose); !errors.Is(err, ErrPermissions) {
		t.Errorf("a group-readable store directory opened: %v", err)
	}
}

func TestNoStoreOpensThroughALinkHoweverItIsWritten(t *testing.T) {
	stamp(t, "true")
	o := options(t)
	openFresh(t, o)
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(o.Dir, link); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{link, link + "/", link + "/."} {
		o.Dir = dir
		s, err := Open(t.Context(), o)
		if err == nil {
			s.Close()
		}
		if !errors.Is(err, ErrPermissions) {
			t.Errorf("the store at %q opens with %v", dir, err)
		}
	}
}

// REQ-B1.9: a snapshot precedes each migration, and an executable older than
// the store refuses to write it, naming both versions.
func TestMigrationSnapshotsFirstAndOlderExecutableRefuses(t *testing.T) {
	o := options(t)
	// Room for every snapshot, so the one this test adds is not trimmed away.
	o.Snapshots = len(migrations) + 1
	s := openFresh(t, o)
	if err := s.PutRule(context.Background(), "r-1", "kept"); err != nil {
		t.Fatal(err)
	}
	s.Close()
	before, _ := filepath.Glob(filepath.Join(o.Dir, "snapshots", "*.db"))

	next := append(append([]string{}, migrations...), "CREATE TABLE later (id TEXT)")
	newer, err := openWith(context.Background(), o, next)
	if err != nil {
		t.Fatal(err)
	}
	newer.Close()
	snaps, _ := filepath.Glob(filepath.Join(o.Dir, "snapshots", "*.db"))
	if len(snaps) != len(before)+1 {
		t.Fatalf("want one snapshot more than %v, got %v", before, snaps)
	}
	sort.Strings(snaps)
	db, err := sql.Open("sqlite", snaps[len(snaps)-1])
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var text string
	var n int
	if err := db.QueryRowContext(t.Context(), "SELECT text FROM rules WHERE id='r-1'").Scan(&text); err != nil || text != "kept" {
		t.Errorf("snapshot rule %q, %v", text, err)
	}
	if err := db.QueryRowContext(t.Context(), "SELECT count(*) FROM sqlite_master WHERE name='later'").Scan(&n); err != nil || n != 0 {
		t.Error("the snapshot was taken after the migration")
	}

	_, err = Open(context.Background(), o)
	if !errors.Is(err, ErrNewerStore) {
		t.Fatalf("an older executable opened a newer store: %v", err)
	}
	for _, v := range []string{fmt.Sprintf("schema %d", len(migrations)+1), fmt.Sprintf("supports %d", len(migrations))} {
		if !strings.Contains(err.Error(), v) {
			t.Errorf("%q does not name %q", err, v)
		}
	}
}

func TestAFailedMigrationLeavesTheStoreAsItWas(t *testing.T) {
	o := options(t)
	openFresh(t, o).Close()
	bad := append(append([]string{}, migrations...), "CREATE TABLE later (id TEXT); SELECT broken(")
	if _, err := openWith(context.Background(), o, bad); err == nil {
		t.Fatal("a broken migration opened")
	}
	s := openFresh(t, o)
	if s.one(t, "PRAGMA user_version") != strconv.Itoa(len(migrations)) || s.one(t, "SELECT count(*) FROM sqlite_master WHERE name='later'") != "0" {
		t.Error("a failed migration left a change behind")
	}
}

// REQ-B1.9, REQ-A1.3: an unreadable store refuses.
func TestACorruptStoreRefuses(t *testing.T) {
	o := options(t)
	if err := os.MkdirAll(o.Dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(o.Dir, dbName), []byte(strings.Repeat("not a database ", 100)), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(context.Background(), o); err == nil {
		t.Fatal("a corrupt store opened")
	}
}

// REQ-A1.8: a store given no clock refuses rather than reading the real one.
func TestAStoreWithNoClockRefuses(t *testing.T) {
	o := options(t)
	o.Clock = nil
	if _, err := Open(context.Background(), o); err == nil {
		t.Fatal("a store with no clock opened")
	}
}

// brokenClock panics when read.
type brokenClock struct{ clock.Clock }

func (brokenClock) Now() time.Time { panic("no reading") }

// ownClock is a clock held by pointer, as the fake is.
type ownClock struct {
	clock.Clock
	at time.Time
}

func (o *ownClock) Now() time.Time { return o.at }

// A clock that cannot be read refuses the same way: a nil pointer of a clock
// type is not a nil clock, and would panic at the first record.
func TestAStoreWithABrokenClockRefuses(t *testing.T) {
	for name, clk := range map[string]clock.Clock{
		"a nil fake":             (*clock.Fake)(nil),
		"a nil clock of its own": (*ownClock)(nil),
		"a clock that panics":    brokenClock{},
	} {
		o := options(t)
		o.Clock = clk
		s, err := Open(context.Background(), o)
		if err == nil {
			s.Close()
			t.Errorf("%s: the store opened", name)
		}
		if _, statErr := os.Stat(o.Dir); statErr == nil {
			t.Errorf("%s: a refused store left its directory", name)
		}
	}
}

// REQ-B1.9: a direct-mode write past its busy timeout refuses.
func TestAWritePastItsBusyTimeoutRefuses(t *testing.T) {
	o := options(t)
	s := openFresh(t, o)
	holder := openFresh(t, o)
	conn, err := holder.db.Conn(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(context.Background(), "BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	// SQLite waits out the timeout on the real clock, out of the fake's
	// reach, so the test reads back the timeout it was given instead of
	// timing the wait.
	if got, want := s.one(t, "PRAGMA busy_timeout"), strconv.FormatInt(o.BusyTimeout.Milliseconds(), 10); got != want {
		t.Errorf("busy timeout %s ms, want %s", got, want)
	}
	err = s.PutRule(context.Background(), "r-2", "late")
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("want ErrBusy, got %v", err)
	}
	if _, err := conn.ExecContext(context.Background(), "ROLLBACK"); err != nil {
		t.Fatal(err)
	}
	if err := s.PutRule(context.Background(), "r-2", "on time"); err != nil {
		t.Errorf("a free lock refused: %v", err)
	}
}

// A session row keeps the policy values it was launched with.
func TestSessionRowKeepsItsPolicy(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	policy := map[string]string{"merge_policy": "policy-class", "ready_flip_policy": "human"}
	if err := s.PutSession(ctx, Session{ID: "w", Type: "headless-worker", Policy: policy}); err != nil {
		t.Fatal(err)
	}
	if err := s.PutSession(ctx, Session{ID: "none", Type: "tower"}); err != nil {
		t.Fatal(err)
	}
	row, err := s.SessionFor(ctx, []byte(`{"session_id":"w"}`))
	if err != nil || row == nil || len(row.Policy) != 2 || row.Policy["merge_policy"] != "policy-class" || row.Policy["ready_flip_policy"] != "human" {
		t.Errorf("row %+v, %v", row, err)
	}
	if row, err := s.SessionFor(ctx, []byte(`{"session_id":"none"}`)); err != nil || row == nil || len(row.Policy) != 0 {
		t.Errorf("a row with no policy read back %+v, %v", row, err)
	}
	for name, p := range map[string]map[string]string{
		"a key of another shape": {"Merge Policy": "human"},
		"an empty value":         {"merge_policy": ""},
		"a control byte":         {"merge_policy": "human\n"},
	} {
		if err := s.PutSession(ctx, Session{ID: "bad", Type: "tower", Policy: p}); err == nil {
			t.Errorf("%s was stored", name)
		}
	}
}

// A store made before policies existed reads its rows with none.
func TestAnOlderStoreGainsPolicies(t *testing.T) {
	o := options(t)
	old, err := openWith(context.Background(), o, migrations[:1])
	if err != nil {
		t.Fatal(err)
	}
	if _, err := old.db.ExecContext(t.Context(), `INSERT INTO sessions (id,type,created,updated) VALUES ('w','headless-worker',1,1)`); err != nil {
		t.Fatal(err)
	}
	old.Close()
	s := openFresh(t, o)
	if row, err := s.SessionFor(context.Background(), []byte(`{"session_id":"w"}`)); err != nil || row == nil || len(row.Policy) != 0 {
		t.Errorf("row %+v, %v", row, err)
	}
}

// REQ-B1.9: a call naming another session's id is judged as the harness's.
func TestCallerIdentityComesFromTheHarness(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	for _, id := range []string{"mine", "theirs"} {
		if err := s.PutSession(ctx, Session{ID: id, Type: "headless-worker", Owner: "owner-of-" + id}); err != nil {
			t.Fatal(err)
		}
	}
	row, err := s.SessionFor(ctx, []byte(`{"session_id":"mine","tool_name":"Bash","tool_input":{"session_id":"theirs","command":"PLANWRIGHT_SESSION=theirs x"}}`))
	if err != nil || row == nil || row.Owner != "owner-of-mine" {
		t.Errorf("row %+v, %v", row, err)
	}
	for name, hook := range map[string]string{
		"an unknown session":   `{"session_id":"nobody","tool_input":{"session_id":"mine"}}`,
		"no session":           `{"tool_input":{"session_id":"mine"}}`,
		"a duplicated session": `{"session_id":"nobody","session_id":"mine"}`,
		"not JSON":             `session_id=mine`,
	} {
		if row, err := s.SessionFor(ctx, []byte(hook)); row != nil {
			t.Errorf("%s resolved to %+v (%v)", name, row, err)
		}
	}
}

// REQ-B1.9: credentials never reach the store or the decision log.
func TestCredentialsAreRedactedBeforeStorage(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	secret := "ghp_" + strings.Repeat("a1B2", 9)
	if err := s.PutSession(ctx, Session{ID: "x", Type: "headless-worker"}); err != nil {
		t.Fatal(err)
	}
	if err := s.PutPrompt(ctx, "p-1", "x", `{"command":"curl -H 'Authorization: token `+secret+`'"}`); err != nil {
		t.Fatal(err)
	}
	if err := s.PutRule(ctx, "r-1", "use "+secret); err != nil {
		t.Fatal(err)
	}
	if err := s.AddEvent(ctx, "x", "note", "token="+secret); err != nil {
		t.Fatal(err)
	}
	if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "ask", Tier: "ask", Reason: "saw " + secret, Digest: "sha256:0"}); err != nil {
		t.Fatal(err)
	}
	s.Close()
	err := filepath.WalkDir(o.Dir, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := os.ReadFile(p)
		if strings.Contains(string(b), secret) {
			t.Errorf("%s holds the credential", p)
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
}

// REQ-B1.6: the decision log is an append-only file the store indexes.
func TestDecisionLogIsAFileTheStoreIndexes(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	for _, d := range []string{"sha256:1", "sha256:2"} {
		if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: d}); err != nil {
			t.Fatal(err)
		}
	}
	b, err := os.ReadFile(filepath.Join(o.Dir, logName))
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(b), "\n"); n != 2 {
		t.Errorf("the log holds %d lines", n)
	}
	if n := s.one(t, "SELECT count(*) FROM decisions WHERE digest='sha256:2'"); n != "1" {
		t.Errorf("index holds %s rows", n)
	}
}

// REQ-E1.16: the index finds a decision by the digest of its call, and holds
// none for an entry about no call.
func TestTheDecisionIndexHoldsTheCallDigest(t *testing.T) {
	s := open(t, options(t))
	for _, call := range []string{"call:sha256:1", ""} {
		if err := s.LogDecision(t.Context(), DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:1", Call: call}); err != nil {
			t.Fatal(err)
		}
	}
	if n := s.one(t, "SELECT count(*)||'/'||count(call) FROM decisions WHERE call='call:sha256:1' OR call IS NULL"); n != "2/1" {
		t.Errorf("entries/with a call digest: %s, want 2/1", n)
	}
}

// REQ-B1.9: pruning past a configured age or size writes its own record.
func TestPruningRecordsItself(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	fake(s).Set(epoch.Add(-48 * time.Hour))
	for range 2 {
		if err := s.AddEvent(ctx, "x", "old", "a"); err != nil {
			t.Fatal(err)
		}
	}
	fake(s).Set(epoch)
	for range 5 {
		if err := s.AddEvent(ctx, "x", "new", "b"); err != nil {
			t.Fatal(err)
		}
	}
	n, err := s.Prune(ctx, "events", Limit{MaxAge: 24 * time.Hour, MaxRows: 3})
	if err != nil || n != 4 {
		t.Fatalf("pruned %d, %v", n, err)
	}
	if got := s.one(t, "SELECT count(*) FROM events"); got != "3" {
		t.Errorf("%s events left", got)
	}
	if got := s.one(t, "SELECT rows FROM prunings WHERE subject='events'"); got != "4" {
		t.Errorf("the pruning recorded %q rows", got)
	}
	if n, _ := s.Prune(ctx, "events", Limit{MaxAge: 24 * time.Hour, MaxRows: 3}); n != 0 {
		t.Errorf("a second pruning removed %d", n)
	}
	if got := s.one(t, "SELECT count(*) FROM prunings"); got != "1" {
		t.Errorf("an empty pruning was recorded (%s rows)", got)
	}
	for _, table := range []string{"rules", "approvals", "sqlite_master", "events; DROP TABLE rules"} {
		if _, err := s.Prune(ctx, table, Limit{MaxRows: 1}); err == nil {
			t.Errorf("pruned %q", table)
		}
	}
	if _, err := s.Prune(ctx, "events", Limit{}); err == nil {
		t.Error("a limit that limits nothing was accepted")
	}
}

// A clock that reads the same twice still gives two snapshots, newest last.
func TestSnapshotsAtOneClockReading(t *testing.T) {
	o := options(t)
	o.Snapshots = len(migrations) + 2
	s := openFresh(t, o)
	before, _ := filepath.Glob(filepath.Join(o.Dir, "snapshots", "*.db"))
	for _, rule := range []string{"first", "second"} {
		if err := s.PutRule(context.Background(), "r", rule); err != nil {
			t.Fatal(err)
		}
		if err := s.Snapshot(context.Background()); err != nil {
			t.Fatalf("snapshot after %s: %v", rule, err)
		}
	}
	snaps, _ := filepath.Glob(filepath.Join(o.Dir, "snapshots", "*.db"))
	if len(snaps) != len(before)+2 {
		t.Fatalf("%d snapshots, want %d", len(snaps), len(before)+2)
	}
	sort.Strings(snaps)
	db, err := sql.Open("sqlite", snaps[len(snaps)-1])
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var text string
	if err := db.QueryRowContext(t.Context(), "SELECT text FROM rules WHERE id='r'").Scan(&text); err != nil || text != "second" {
		t.Errorf("the newest snapshot holds %q, %v", text, err)
	}
}

// REQ-B1.9: interval snapshots keep the configured count.
func TestSnapshotsKeepTheConfiguredCount(t *testing.T) {
	o := options(t)
	s := openFresh(t, o)
	c := fake(s)
	// Opening migrated the store and snapshotted it first, so none is due yet.
	if took, err := s.SnapshotIfDue(context.Background(), time.Hour); err != nil || took {
		t.Fatalf("a snapshot was due right after the migration's: %v %v", took, err)
	}
	c.Advance(2 * time.Hour)
	for i := range 5 {
		if took, err := s.SnapshotIfDue(context.Background(), time.Hour); err != nil || !took {
			t.Fatalf("snapshot %d: %v %v", i, took, err)
		}
		if took, _ := s.SnapshotIfDue(context.Background(), time.Hour); took {
			t.Fatal("a snapshot was taken before its interval")
		}
		c.Advance(2 * time.Hour)
	}
	snaps, _ := filepath.Glob(filepath.Join(o.Dir, "snapshots", "*.db"))
	if len(snaps) != o.Snapshots {
		t.Errorf("%d snapshots kept, want %d", len(snaps), o.Snapshots)
	}
	for _, p := range snaps {
		if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
			t.Errorf("%s is %o", p, fi.Mode().Perm())
		}
	}
}

// A clock that steps back must not make the snapshot just taken the oldest,
// and so the one pruned: a migration would run with no copy of what it changed.
func TestABackwardsClockKeepsTheNewestSnapshot(t *testing.T) {
	o := options(t)
	o.Snapshots = 1
	s := openFresh(t, o)
	ctx := context.Background()
	if err := s.PutRule(ctx, "r", "after"); err != nil {
		t.Fatal(err)
	}
	fake(s).Set(epoch.Add(-time.Hour))
	if err := s.Snapshot(ctx); err != nil {
		t.Fatal(err)
	}
	kept, err := s.snapshots()
	if err != nil || len(kept) != 1 {
		t.Fatalf("kept %v, %v", kept, err)
	}
	db, err := sql.Open("sqlite", kept[0])
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var text string
	if err := db.QueryRowContext(t.Context(), "SELECT text FROM rules WHERE id='r'").Scan(&text); err != nil || text != "after" {
		t.Errorf("the kept snapshot is the older one: %q, %v", text, err)
	}
}

// Two processes pruning the same oldest snapshot: the one that finds it gone
// has lost a harmless race, not failed its snapshot.
func TestALostPruneRaceIsNoFailure(t *testing.T) {
	o := options(t)
	o.Snapshots = 1
	s := openFresh(t, o)
	removeFile = func(string) error { return os.ErrNotExist }
	t.Cleanup(func() { removeFile = os.Remove })
	if err := s.Snapshot(context.Background()); err != nil {
		t.Errorf("a snapshot already pruned by another process failed this one: %v", err)
	}
}

// A snapshot file left empty, as a crash during its copy leaves it, is no
// snapshot: it must not stand in for a fresh one.
func TestAnEmptySnapshotFileIsNotTrusted(t *testing.T) {
	o := options(t)
	s := openFresh(t, o)
	empty := filepath.Join(o.Dir, "snapshots", fmt.Sprintf("%020d-000.db", epoch.Add(time.Hour).UnixNano()))
	if err := os.WriteFile(empty, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	fake(s).Set(epoch.Add(90 * time.Minute))
	if took, err := s.SnapshotIfDue(context.Background(), time.Hour); err != nil || !took {
		t.Errorf("an empty snapshot file counted as fresh: took %v, %v", took, err)
	}
}

// indexed reads, in log order, the digest of each line an index row points
// at; a row whose offset falls outside the log, or whose line names another
// digest, fails the test.
func (s *Store) indexed(t *testing.T) []string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(s.opts.Dir, logName))
	if err != nil {
		t.Fatal(err)
	}
	rows, err := s.db.QueryContext(t.Context(), "SELECT digest, log_offset FROM decisions ORDER BY log_offset")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var digests []string
	for rows.Next() {
		var digest string
		var off int64
		if err := rows.Scan(&digest, &off); err != nil {
			t.Fatal(err)
		}
		if off < 0 || off >= int64(len(b)) {
			t.Errorf("row %s points at offset %d, outside the %d-byte log", digest, off, len(b))
			continue
		}
		line, _, _ := bytes.Cut(b[off:], []byte("\n"))
		var d DecisionEntry
		if err := json.Unmarshal(line, &d); err != nil || d.Digest != digest {
			t.Errorf("row %s at offset %d points at %q", digest, off, line)
		}
		digests = append(digests, digest)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return digests
}

// A decision whose index row cannot be written leaves its line in the log,
// unindexed, and the decisions around it are still indexed at their own whole
// lines.
func TestAFailedIndexWriteLeavesItsLineUnindexed(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	if _, err := s.db.ExecContext(ctx, `CREATE TRIGGER refuse BEFORE INSERT ON decisions
		WHEN NEW.digest = 'sha256:refused' BEGIN SELECT RAISE(ABORT, 'refused'); END`); err != nil {
		t.Fatal(err)
	}
	for _, digest := range []string{"sha256:1", "sha256:refused", "sha256:3"} {
		err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: digest})
		if (err != nil) != (digest == "sha256:refused") {
			t.Fatalf("decision %s: %v", digest, err)
		}
	}
	b, err := os.ReadFile(filepath.Join(o.Dir, logName))
	if err != nil {
		t.Fatal(err)
	}
	if lines := bytes.Count(b, []byte("\n")); lines != 3 {
		t.Errorf("the log holds %d lines, want 3 with the refused one kept", lines)
	}
	if indexed, want := s.indexed(t), []string{"sha256:1", "sha256:3"}; !reflect.DeepEqual(indexed, want) {
		t.Errorf("indexed %v, want %v", indexed, want)
	}
}

// Every field of a session row comes back as written, and writing the row
// again replaces it.
func TestSessionRowKeepsEveryField(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	want := Session{ID: "s", Type: "headless-worker", Program: "p", Owner: "mc", Unit: "u", Branch: "b",
		PR: "7", Worktree: "/w", Protected: []string{"release/*"}, Policy: map[string]string{"worker_base_merge": "deny"}}
	for _, branch := range []string{"b", "c"} {
		want.Branch = branch
		if err := s.PutSession(ctx, want); err != nil {
			t.Fatal(err)
		}
		got, err := s.SessionFor(ctx, []byte(`{"session_id":"s"}`))
		if err != nil || got == nil || !reflect.DeepEqual(*got, want) {
			t.Errorf("wrote %+v, read %+v, %v", want, got, err)
		}
	}
}

// Pruning prompts keeps a pending one and one still in an inbox, whatever its
// age or the row cap.
func TestPruningKeepsPendingAndQueuedPrompts(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	fake(s).Set(epoch.Add(-48 * time.Hour))
	for _, id := range []string{"pending", "queued", "done"} {
		if err := s.PutPrompt(ctx, id, "s", "{}"); err != nil {
			t.Fatal(err)
		}
	}
	fake(s).Set(epoch)
	if _, err := s.db.ExecContext(t.Context(), `UPDATE prompts SET state='answered', answer='allow' WHERE id IN ('queued','done')`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.ExecContext(t.Context(), `INSERT INTO inbox (owner,prompt,at) VALUES ('mc','queued',0)`); err != nil {
		t.Fatal(err)
	}
	for _, l := range []Limit{{MaxAge: time.Hour}, {MaxRows: 1}} {
		if _, err := s.Prune(ctx, "prompts", l); err != nil {
			t.Fatal(err)
		}
	}
	if got := s.one(t, "SELECT group_concat(id) FROM (SELECT id FROM prompts ORDER BY id)"); got != "pending,queued" {
		t.Errorf("prompts left: %q", got)
	}
}

// Pruning decisions trims the index by age; the log keeps every line, and
// each remaining row's offset points at its own whole line.
func TestDecisionPruningAndOffsets(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	fake(s).Set(epoch.Add(-48 * time.Hour))
	if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:old"}); err != nil {
		t.Fatal(err)
	}
	fake(s).Set(epoch)
	for _, d := range []string{"sha256:a", "sha256:b"} {
		if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "ask", Tier: "ask", Digest: d}); err != nil {
			t.Fatal(err)
		}
	}
	if n, err := s.Prune(ctx, "decisions", Limit{MaxAge: time.Hour}); err != nil || n != 1 {
		t.Fatalf("pruned %d, %v", n, err)
	}
	b, err := os.ReadFile(filepath.Join(o.Dir, logName))
	if err != nil || strings.Count(string(b), "\n") != 3 {
		t.Fatalf("the log holds %q, %v", b, err)
	}
	if fi, _ := os.Stat(filepath.Join(o.Dir, logName)); fi.Mode().Perm() != 0o600 {
		t.Errorf("the log is %o", fi.Mode().Perm())
	}
	if seen := s.indexed(t); len(seen) != 2 {
		t.Errorf("index rows left for %v, want 2", seen)
	}
}

// REQ-H1.14: a difference a slice's list excused is read back by slice, its
// detail masked as its reason is, and no retention limit trims it, since a
// go-live may come long after it.
func TestAnExcusedDifferenceIsKept(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	fake(s).Set(epoch.Add(-48 * time.Hour))
	token := "ghp_" + strings.Repeat("a1B2", 9)
	for _, d := range []DecisionEntry{
		{Outcome: Excused, Tier: "live-switch", Class: "loop", Detail: "pass 2: b.go " + token, Digest: "sha256:1"},
		{Outcome: Excused, Tier: "live-switch", Class: "steps", Digest: "sha256:2"},
		{Outcome: "ask", Tier: "ask", Class: "loop", Digest: "sha256:3"},
	} {
		if err := s.LogDecision(ctx, d); err != nil {
			t.Fatal(err)
		}
	}
	fake(s).Set(epoch)
	if err := s.LogDecision(ctx, DecisionEntry{Outcome: "ask", Tier: "ask", Digest: "sha256:4"}); err != nil {
		t.Fatal(err)
	}
	if n, err := s.Prune(ctx, "decisions", Limit{MaxAge: time.Hour, MaxRows: 1}); err != nil || n != 1 {
		t.Fatalf("pruned %d, %v; want the old answer alone", n, err)
	}
	got, err := s.ExcusedBy(ctx, "loop")
	if err != nil || len(got) != 1 || !strings.HasPrefix(got[0].Detail, "pass 2: b.go ") || strings.Contains(got[0].Detail, token) {
		t.Errorf("read back %+v, %v; want the loop's one, its token masked", got, err)
	}
}

// A .git the store cannot look at may be a repository: refused, not read as
// absent.
func TestAnUnreadableGitEntryRefuses(t *testing.T) {
	lstat = func(p string) (os.FileInfo, error) {
		if filepath.Base(p) == ".git" {
			return nil, &os.PathError{Op: "lstat", Path: p, Err: os.ErrPermission}
		}
		return os.Lstat(p)
	}
	t.Cleanup(func() { lstat = os.Lstat })
	if s, err := Open(context.Background(), options(t)); err == nil {
		s.Close()
		t.Error("a store opened under a .git it could not look at")
	}
}

// Hook input with anything after its object is two inputs, not one.
func TestTrailingHookInputRefuses(t *testing.T) {
	for _, in := range []string{`{"session_id":"a"}{"session_id":"b"}`, `{"session_id":"a"} x`, `{"session_id":"a"},`} {
		if id, err := harnessSession([]byte(in)); err == nil {
			t.Errorf("%s resolved to %q", in, id)
		}
	}
	if id, err := harnessSession([]byte(`{"session_id":"a"}` + "\n")); err != nil || id != "a" {
		t.Errorf("a trailing newline refused: %q, %v", id, err)
	}
}

// A write whose callback panics releases the write lock.
func TestAPanickingWriteReleasesTheLock(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	func() {
		defer func() {
			if r := recover(); r != "callback" {
				t.Fatalf("the write did not panic in its callback: %v", r)
			}
		}()
		_ = s.write(ctx, func(tx *sql.Tx) error {
			if _, err := tx.ExecContext(ctx, "INSERT INTO rules (id,text,at) VALUES ('p','x',0)"); err != nil {
				return err
			}
			panic("callback")
		})
	}()
	if err := s.PutRule(ctx, "r", "after"); err != nil {
		t.Errorf("a write after a panicking one: %v", err)
	}
	if got := s.one(t, "SELECT count(*) FROM rules WHERE id='p'"); got != "0" {
		t.Error("the panicking write was kept")
	}
}

// A part line an earlier failed write left does not swallow the next
// decision: the log ends that part line first, so every decision is a line of
// its own.
func TestATornLineDoesNotSwallowTheNextDecision(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:1"}); err != nil {
		t.Fatal(err)
	}
	log := filepath.Join(o.Dir, logName)
	f, err := os.OpenFile(log, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteString(`{"at":"2026-12`)
	if err := errors.Join(err, f.Close()); err != nil {
		t.Fatal(err)
	}
	if err := s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:2"}); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	var whole []string
	for line := range bytes.Lines(b) {
		var d DecisionEntry
		if json.Unmarshal(line, &d) == nil {
			whole = append(whole, d.Digest)
		}
	}
	if want := []string{"sha256:1", "sha256:2"}; !reflect.DeepEqual(whole, want) {
		t.Errorf("whole lines in the log: %v, want %v", whole, want)
	}
	if got, want := s.indexed(t), []string{"sha256:1", "sha256:2"}; !reflect.DeepEqual(got, want) {
		t.Errorf("indexed %v, want %v", got, want)
	}
}

// A caller that cancels while its write runs keeps the write lock until the
// write has undone its own work, so a second writer cannot append a decision
// that the undo then cuts from the log.
func TestACancelledWriteHoldsTheLockUntilItsCallbackReturns(t *testing.T) {
	o := options(t)
	s, other := openFresh(t, o), openFresh(t, o)
	log := filepath.Join(o.Dir, logName)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var otherErr error
	err := s.write(ctx, func(tx *sql.Tx) error {
		cancel()
		otherErr = other.LogDecision(context.WithoutCancel(ctx), DecisionEntry{Session: "other", Outcome: "allow", Tier: "floor", Digest: "sha256:2"})
		// Stands in for a callback undoing its own work outside the database.
		if _, err := tx.ExecContext(ctx, "INSERT INTO rules (id,text,at) VALUES ('c','x',0)"); err == nil {
			t.Error("a statement ran on a cancelled context")
		}
		return errors.Join(ctx.Err(), os.Truncate(log, 0))
	})
	if !errors.Is(err, context.Canceled) {
		t.Errorf("want the caller's cancellation, got %v", err)
	}
	if !errors.Is(otherErr, ErrBusy) {
		t.Errorf("a second writer took the lock while the cancelled write still ran: %v", otherErr)
	}
	fi, err := os.Stat(log)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	var size int64
	if fi != nil {
		size = fi.Size()
	}
	if past := s.one(t, "SELECT count(*) FROM decisions WHERE log_offset >= ?", size); past != "0" {
		t.Errorf("%s indexed lines start past the end of the %d-byte log", past, size)
	}
}

// heldIn and letGo hold a statement that calls test_hold() until the test lets
// it go.
var heldIn, letGo chan struct{}

var registerHold = sync.OnceValue(func() error {
	return sqlite.RegisterScalarFunction("test_hold", 0, func(*sqlite.FunctionContext, []driver.Value) (driver.Value, error) {
		heldIn <- struct{}{}
		<-letGo
		return int64(0), nil
	})
})

// A cancel landing while a decision is being indexed does not interrupt the
// INSERT: its line is already in the log, so the decision is indexed whole
// rather than left unindexed.
func TestACancelWhileIndexingLeavesTheDecisionWhole(t *testing.T) {
	if err := registerHold(); err != nil {
		t.Fatal(err)
	}
	o := options(t)
	s := open(t, o)
	// The count after the hold runs long enough for an interrupt to land.
	if _, err := s.db.ExecContext(t.Context(), `CREATE TRIGGER hold AFTER INSERT ON decisions BEGIN
		SELECT test_hold();
		SELECT count(*) FROM (WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 5000) SELECT x FROM c);
	END`); err != nil {
		t.Fatal(err)
	}
	heldIn, letGo = make(chan struct{}), make(chan struct{})
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	got := make(chan error, 1)
	go func() {
		got <- s.LogDecision(ctx, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:1"})
	}()
	select {
	case <-heldIn:
	case err := <-got:
		t.Fatalf("the decision returned before it was indexed: %v", err)
	}
	cancel()
	close(letGo)
	if err := <-got; err != nil {
		t.Fatalf("a decision cancelled while it was indexed: %v", err)
	}
	fi, err := os.Stat(filepath.Join(o.Dir, logName))
	if err != nil {
		t.Fatal(err)
	}
	if rows := s.one(t, "SELECT count(*) FROM decisions WHERE log_offset = 0"); rows != "1" || fi.Size() == 0 {
		t.Errorf("%s index rows over a %d-byte log", rows, fi.Size())
	}
}

// A cancel landing after the line is written, before it is indexed, leaves
// the line unindexed and reaches the caller.
func TestACancelBeforeIndexingLeavesTheLineUnindexed(t *testing.T) {
	o := options(t)
	s := open(t, o)
	log := filepath.Join(o.Dir, logName)
	stop := errors.New("the caller stopped")
	err := s.LogDecision(endsOnceLogged(log, stop), DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:1"})
	if !errors.Is(err, stop) {
		t.Errorf("want the caller's cancel, got %v", err)
	}
	if fi, err := os.Stat(log); err != nil {
		t.Error(err)
	} else if fi.Size() == 0 {
		t.Error("the cancelled decision's line was taken out of the log")
	}
	if rows := s.one(t, "SELECT count(*) FROM decisions"); rows != "0" {
		t.Errorf("%s rows indexed a cancelled decision", rows)
	}
}

// A cancel landing after a switch change's decision line is written takes the
// whole change back: the switch, its report and the approval it used, as well
// as the index row.
func TestACancelAfterASwitchLineIsWrittenTakesTheChangeBack(t *testing.T) {
	o := options(t)
	s := open(t, o)
	if _, err := s.db.ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at)
		VALUES ('a-1','switch','slice','c0ffee','yes','selector',0)`); err != nil {
		t.Fatal(err)
	}
	stop := errors.New("the caller stopped")
	ctx := endsOnceLogged(filepath.Join(o.Dir, logName), stop)
	use := &ApprovalUse{ID: "a-1", Act: "switch", Target: "slice", Commit: "c0ffee"}
	err := s.UpdateSwitch(ctx, "slice", use, func(Switch, time.Time) (*SwitchWrite, error) {
		return &SwitchWrite{State: SwitchOn, Report: "on", Log: &DecisionEntry{Session: "x", Outcome: "allow", Tier: "floor", Digest: "sha256:1"}}, nil
	})
	if !errors.Is(err, stop) {
		t.Errorf("want the caller's cancel, got %v", err)
	}
	for q, want := range map[string]string{
		"SELECT count(*) FROM decisions":                           "0",
		"SELECT count(*) FROM live_switches":                       "0",
		"SELECT count(*) FROM events WHERE kind='operator-report'": "0",
		"SELECT count(*) FROM approvals WHERE used IS NOT NULL":    "0",
	} {
		if got := s.one(t, q); got != want {
			t.Errorf("%s: %s, want %s", q, got, want)
		}
	}
}

// A cancel that has landed by the time the decision is to be written leaves
// no line at all.
func TestACancelBeforeTheLineIsWrittenLeavesNoLine(t *testing.T) {
	o := options(t)
	s := open(t, o)
	stop := errors.New("the caller stopped")
	err := s.LogDecision(endsOnceBegun{Context: context.Background(), s: s, err: stop}, DecisionEntry{Session: "x", Outcome: "deny", Tier: "floor", Digest: "sha256:1"})
	if !errors.Is(err, stop) {
		t.Errorf("want the caller's cancel, got %v", err)
	}
	if _, err := os.Stat(filepath.Join(o.Dir, logName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the log was opened for a decision cancelled before it: %v", err)
	}
	if rows := s.one(t, "SELECT count(*) FROM decisions"); rows != "0" {
		t.Errorf("%s rows indexed a cancelled decision", rows)
	}
}

// endsOnceBegun is a caller's context whose Err reports err once the store
// holds a connection, that is once the write has begun. It has no done
// signal: a watcher of one would end the write at a moment the test cannot
// place.
type endsOnceBegun struct {
	context.Context
	s   *Store
	err error
}

func (c endsOnceBegun) Err() error {
	if c.s.db.Stats().InUse > 0 {
		return c.err
	}
	return nil
}

// endingContext is a caller's context the test ends: once ended reports true,
// Err reports err, and the first Err or Done call from then on closes Done; a
// watcher only waiting on Done never sees the end by itself.
type endingContext struct {
	context.Context
	ended func() bool
	err   error
	once  sync.Once
	done  chan struct{}
}

// endingWhen builds an endingContext whole; its zero value has no done
// channel to close.
func endingWhen(ended func() bool, err error) *endingContext {
	return &endingContext{Context: context.Background(), ended: ended, err: err, done: make(chan struct{})}
}

// endsOnceLogged ends once the log at path holds a line.
func endsOnceLogged(path string, err error) *endingContext {
	return endingWhen(func() bool {
		fi, err := os.Stat(path)
		return err == nil && fi.Size() > 0
	}, err)
}

func (c *endingContext) Done() <-chan struct{} {
	_ = c.Err()
	return c.done
}

// Err stops asking ended once Done is closed: the context package's watcher
// goroutine can read Err after the test has returned and its directory is
// gone, when ended reports false again, and a nil error there panics.
func (c *endingContext) Err() error {
	select {
	case <-c.done:
		return c.err
	default:
	}
	if c.ended() {
		c.once.Do(func() { close(c.done) })
		return c.err
	}
	return nil
}

// An ended context keeps its error whatever ended reports afterwards, as
// context.Context has Err do once Done is closed.
func TestAnEndedContextKeepsItsError(t *testing.T) {
	stop := errors.New("the caller stopped")
	ended := true
	c := endingWhen(func() bool { return ended }, stop)
	<-c.Done()
	ended = false
	if err := c.Err(); !errors.Is(err, stop) {
		t.Errorf("Err once Done is closed: %v", err)
	}
}

// A context already done runs no write, and one that ends while the write
// waits to begin ends the wait with its own error.
func TestADoneContextEndsTheWriteBeforeItRuns(t *testing.T) {
	s := open(t, options(t))
	ran := errors.New("the write ran")
	run := func(*sql.Tx) error { return ran }
	done, cancel := context.WithCancel(context.Background())
	cancel()
	if err := s.write(done, run); !errors.Is(err, context.Canceled) {
		t.Errorf("a cancelled write: %v", err)
	}
	// With its only connection taken, the write waits inside BeginTx, as it
	// waits there for SQLite's lock, but at a point the test can see.
	s.db.SetMaxOpenConns(1)
	conn, err := s.db.Conn(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	stop := errors.New("the caller stopped")
	waiting := &endedWith{Context: context.Background(), done: make(chan struct{}), err: stop}
	got := make(chan error, 1)
	go func() { got <- s.write(waiting, run) }()
	for s.db.Stats().WaitCount == 0 {
		select {
		case err := <-got:
			t.Fatalf("the write returned before it waited: %v", err)
		default:
			runtime.Gosched()
		}
	}
	close(waiting.done)
	// The wait itself ends with context.Canceled; only the caller's own error
	// shows the write reported the cancel rather than the wait it ended.
	if err := <-got; !errors.Is(err, stop) {
		t.Errorf("a cancel while the write waited: %v", err)
	}
}

// endedWith is a context the test ends, whose error is the test's own.
type endedWith struct {
	context.Context
	done chan struct{}
	err  error
}

func (c *endedWith) Done() <-chan struct{} { return c.done }

func (c *endedWith) Err() error {
	select {
	case <-c.done:
		return c.err
	default:
		return nil
	}
}

// A busy timeout under a millisecond would reach SQLite as none at all.
func TestASubMillisecondBusyTimeoutRefuses(t *testing.T) {
	o := options(t)
	o.BusyTimeout = 500 * time.Microsecond
	if s, err := Open(context.Background(), o); err == nil {
		s.Close()
		t.Error("a busy timeout under a millisecond was accepted")
	}
}

// REQ-D1.1: the decisions of a window are read back whole, by the index, in
// the order they were logged, with every field an entry carries.
func TestDecisionsAreReadBackThroughTheIndex(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	first := DecisionEntry{Session: "a", Kind: "tower", Event: "pretooluse", Tool: "Bash", ToolUse: "toolu_1",
		Program: "planwright", Outcome: "deny", Tier: "floor", Class: "merge", Reason: "a merge", Digest: "sha256:1", Floor: "merge"}
	if err := s.LogDecision(ctx, first); err != nil {
		t.Fatal(err)
	}
	// A part line a failed write left is no entry and hides none.
	f, err := os.OpenFile(filepath.Join(o.Dir, logName), os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString(`{"at":"torn`); err != nil {
		t.Fatal(err)
	}
	f.Close()
	fake(s).Advance(time.Hour)
	second := DecisionEntry{Session: "b", Event: "permission-denied", Verb: "push", Outcome: "deny", Tier: "harness", Digest: "sha256:2"}
	if err := s.LogDecision(ctx, second); err != nil {
		t.Fatal(err)
	}
	got, err := s.Decisions(ctx, epoch.Add(-time.Minute), epoch.Add(2*time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	first.At, second.At = epoch.Format(time.RFC3339), epoch.Add(time.Hour).Format(time.RFC3339)
	if len(got) != 2 || got[0] != first || got[1] != second {
		t.Errorf("read back %+v, want %+v then %+v", got, first, second)
	}
	// The window takes its start and leaves out its end.
	got, err = s.Decisions(ctx, epoch.Add(time.Hour), epoch.Add(2*time.Hour))
	if err != nil || len(got) != 1 || got[0].Session != "b" {
		t.Errorf("the later window read %+v, %v", got, err)
	}
	if got, err := s.Decisions(ctx, epoch, epoch.Add(time.Hour)); err != nil || len(got) != 1 || got[0].Session != "a" {
		t.Errorf("the earlier window read %+v, %v", got, err)
	}
	if _, err := s.Decisions(ctx, epoch, epoch); err == nil {
		t.Error("an empty window was read")
	}
}

// An index row whose line is gone or is not an entry is an error, never a
// decision left out.
func TestAnIndexedDecisionWithNoLineRefuses(t *testing.T) {
	o := options(t)
	s := open(t, o)
	ctx := context.Background()
	if err := s.LogDecision(ctx, DecisionEntry{Session: "a", Outcome: "ask", Tier: "ask", Digest: "sha256:1"}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(o.Dir, logName), []byte("not an entry\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, err := s.Decisions(ctx, epoch.Add(-time.Minute), epoch.Add(time.Minute)); err == nil {
		t.Errorf("a log that lost its line read as %+v", got)
	}
}

// A place is a store only once its database file is there, and asking makes
// nothing.
func TestPresentNamesOnlyAStoreThatIsThere(t *testing.T) {
	o := options(t)
	if err := Present(o.Dir); err == nil {
		t.Error("a place with no store read as one")
	}
	openFresh(t, o)
	if err := Present(o.Dir); err != nil {
		t.Errorf("an opened store read as absent: %v", err)
	}
	odd := t.TempDir()
	if err := os.Mkdir(filepath.Join(odd, dbName), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := Present(odd); err == nil {
		t.Error("a directory in the database's place read as a store")
	}
}

// REQ-B1.9: the session the harness names is read without a store row.
func TestSessionIDIsTheHarnessOwn(t *testing.T) {
	if id, err := SessionID([]byte(`{"session_id":"mine","tool_input":{"session_id":"theirs"}}`)); err != nil || id != "mine" {
		t.Errorf("read %q, %v", id, err)
	}
	for name, hook := range map[string]string{
		"no session":           `{"tool_input":{"session_id":"mine"}}`,
		"a duplicated session": `{"session_id":"nobody","session_id":"mine"}`,
		"not JSON":             `session_id=mine`,
	} {
		if id, err := SessionID([]byte(hook)); err == nil {
			t.Errorf("%s read as %q", name, id)
		}
	}
}
