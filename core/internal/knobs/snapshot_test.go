package knobs

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// counting is a root whose resolver answers 5s for a duration and 7 for a
// count, and adds a line to the file it returns at each call.
func counting(t *testing.T) (dir, calls string) {
	t.Helper()
	calls = filepath.Join(t.TempDir(), "calls")
	return root(t, "echo x >>'"+calls+"'\ncase \"$*\" in *duration*) echo 5s ;; *) echo 7 ;; esac\n"), calls
}

func lookups(t *testing.T, calls string) int {
	t.Helper()
	b, err := os.ReadFile(calls)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return strings.Count(string(b), "\n")
}

var snapshotKeys = map[string]string{"core_hook_time_limit": "duration", "core_snapshot_keep": "posint"}

func snapshotAt(t *testing.T, dir, scope string) (*clock.Fake, SnapshotOptions) {
	t.Helper()
	return clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)),
		SnapshotOptions{Root: dir, Dir: filepath.Join(t.TempDir(), "settings"), Scope: scope, TTL: time.Hour, Keys: snapshotKeys}
}

// A hook cannot pay the resolver at every call: a snapshot is resolved once,
// then read from its file until it is older than its lifetime.
func TestASnapshotResolvesOncePerLifetime(t *testing.T) {
	dir, calls := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/a")
	for i := range 3 {
		got, err := Snapshot(t.Context(), clk, o)
		if err != nil {
			t.Fatal(err)
		}
		if got["core_hook_time_limit"] != "5s" || got["core_snapshot_keep"] != "7" {
			t.Fatalf("read %d: %v", i, got)
		}
		clk.Advance(10 * time.Minute)
	}
	if n := lookups(t, calls); n != len(snapshotKeys) {
		t.Errorf("three reads within the lifetime ran the resolver %d times, want once per setting", n)
	}
	clk.Advance(time.Hour)
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if n := lookups(t, calls); n != 2*len(snapshotKeys) {
		t.Errorf("a read past the lifetime left the resolver at %d calls, want a second round", n)
	}
	// A clock set back before the snapshot was taken does not trust it.
	clk.Advance(-3 * time.Hour)
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if n := lookups(t, calls); n != 3*len(snapshotKeys) {
		t.Errorf("a snapshot from the clock's future was trusted (%d resolver calls)", n)
	}
}

// Another repository reads other layers, so it never shares a snapshot.
func TestASnapshotIsPerScope(t *testing.T) {
	dir, calls := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/a")
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	o.Scope = "/repo/b"
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if n := lookups(t, calls); n != 2*len(snapshotKeys) {
		t.Errorf("a second repository ran the resolver %d times in all, want a round of its own", n)
	}
}

// A snapshot file that is damaged, lacks a setting or is not the user's own
// is resolved again, never read.
func TestADamagedSnapshotIsResolvedAgain(t *testing.T) {
	for name, damage := range map[string]func(t *testing.T, file string){
		"not a snapshot": func(t *testing.T, file string) {
			t.Helper()
			if err := os.WriteFile(file, []byte("core_hook_time_limit\t1h\n"), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"a setting missing": func(t *testing.T, file string) {
			t.Helper()
			b, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			kept := strings.Replace(string(b), "core_snapshot_keep\t7\n", "", 1)
			if kept == string(b) {
				t.Fatalf("the snapshot holds no core_snapshot_keep line:\n%s", b)
			}
			if err := os.WriteFile(file, []byte(kept), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"a value not of its type": func(t *testing.T, file string) {
			t.Helper()
			b, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			bad := strings.Replace(string(b), "core_snapshot_keep\t7\n", "core_snapshot_keep\t0\n", 1)
			if bad == string(b) {
				t.Fatalf("the snapshot holds no core_snapshot_keep line:\n%s", b)
			}
			if err := os.WriteFile(file, []byte(bad), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"another scope's snapshot": func(t *testing.T, file string) {
			t.Helper()
			b, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			other := strings.Replace(string(b), `"/repo/a"`, `"/repo/b"`, 1)
			if other == string(b) {
				t.Fatalf("the snapshot's first line names no scope:\n%s", b)
			}
			if err := os.WriteFile(file, []byte(other), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"open to others": func(t *testing.T, file string) {
			t.Helper()
			if err := os.Chmod(file, 0o644); err != nil {
				t.Fatal(err)
			}
		},
		"a link": func(t *testing.T, file string) {
			t.Helper()
			moved := file + ".real"
			if err := os.Rename(file, moved); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(moved, file); err != nil {
				t.Fatal(err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			dir, calls := counting(t)
			clk, o := snapshotAt(t, dir, "/repo/a")
			if _, err := Snapshot(t.Context(), clk, o); err != nil {
				t.Fatal(err)
			}
			files, err := filepath.Glob(filepath.Join(o.Dir, "*.tsv"))
			if err != nil || len(files) != 1 {
				t.Fatalf("the snapshot directory holds %v (%v), want one file", files, err)
			}
			damage(t, files[0])
			got, err := Snapshot(t.Context(), clk, o)
			if err != nil || got["core_hook_time_limit"] != "5s" || got["core_snapshot_keep"] != "7" {
				t.Fatalf("read %v, %v", got, err)
			}
			if n := lookups(t, calls); n != 2*len(snapshotKeys) {
				t.Errorf("the damaged snapshot was read: %d resolver calls", n)
			}
		})
	}
}

// A setting that cannot be read refuses and leaves no snapshot to trust.
func TestAnUnreadableSettingLeavesNoSnapshot(t *testing.T) {
	clk, o := snapshotAt(t, root(t, "exit 4"), "/repo/a")
	if got, err := Snapshot(t.Context(), clk, o); err == nil {
		t.Errorf("an unreadable setting resolved to %v", got)
	}
	if files, _ := filepath.Glob(filepath.Join(o.Dir, "*")); len(files) != 0 {
		t.Errorf("a failed lookup left %v", files)
	}
}

// Snapshots nobody reads any more are removed when a new one is written.
func TestOldSnapshotsArePruned(t *testing.T) {
	dir, _ := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/old")
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	clk.Advance(snapshotLifetimes*o.TTL + time.Minute)
	o.Scope = "/repo/new"
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if files, _ := filepath.Glob(filepath.Join(o.Dir, "*.tsv")); len(files) != 1 {
		t.Errorf("the directory holds %v, want the new snapshot alone", files)
	}
}

// A snapshot from the clock's future is never read, so after the clock is set
// back it is pruned rather than kept until the clock passes it.
func TestSnapshotsFromTheFutureArePruned(t *testing.T) {
	dir, _ := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/old")
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	clk.Advance(-snapshotLifetimes*o.TTL - time.Minute)
	o.Scope = "/repo/new"
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if files, _ := filepath.Glob(filepath.Join(o.Dir, "*.tsv")); len(files) != 1 {
		t.Errorf("the directory holds %v, want the new snapshot alone", files)
	}
}

// A session whose resolver round outlasts a peer's write still keeps the
// peer's snapshot, which is newer than its own now but no stale file.
func TestAPeersNewerSnapshotIsKept(t *testing.T) {
	dir, _ := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/peer")
	clk.Advance(3 * time.Second)
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	clk.Advance(-3 * time.Second)
	o.Scope = "/repo/slow"
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if files, _ := filepath.Glob(filepath.Join(o.Dir, "*.tsv")); len(files) != 2 {
		t.Errorf("the directory holds %v, want both snapshots", files)
	}
}

// A write a killed process left half done is removed once it is old; one
// another process may still be writing is kept.
func TestLeftoverSnapshotWritesArePruned(t *testing.T) {
	dir, _ := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/a")
	if err := os.MkdirAll(o.Dir, 0o700); err != nil {
		t.Fatal(err)
	}
	stale, live := filepath.Join(o.Dir, ".snapshot-stale"), filepath.Join(o.Dir, ".snapshot-live")
	for path, at := range map[string]time.Time{stale: clk.Now().Add(-snapshotLifetimes*o.TTL - time.Minute), live: clk.Now()} {
		if err := os.WriteFile(path, []byte("planwright-settings"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(stale); !os.IsNotExist(err) {
		t.Errorf("an old leftover write was kept: %v", err)
	}
	if _, err := os.Lstat(live); err != nil {
		t.Errorf("a write in progress was removed: %v", err)
	}
}

// A lifetime, a key set or a directory that makes no snapshot is refused.
func TestASnapshotNeedsALifetimeKeysAndAPlace(t *testing.T) {
	dir, _ := counting(t)
	clk := clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))
	for name, o := range map[string]SnapshotOptions{
		"no lifetime":          {Root: dir, Dir: t.TempDir(), Keys: snapshotKeys},
		"no keys":              {Root: dir, Dir: t.TempDir(), TTL: time.Hour},
		"a relative directory": {Root: dir, Dir: "settings", TTL: time.Hour, Keys: snapshotKeys},
	} {
		if got, err := Snapshot(t.Context(), clk, o); err == nil {
			t.Errorf("%s: read %v", name, got)
		}
	}
}

// A snapshot holds durations and counts only, and a value the resolver gives
// that is neither is refused before it is kept.
func TestASnapshotHoldsOnlyValuesOfItsTypes(t *testing.T) {
	for name, c := range map[string]struct {
		answer string
		keys   map[string]string
	}{
		"a type it does not hold":  {"echo 5s", map[string]string{"core_hook_time_limit": "enum"}},
		"a malformed setting name": {"echo 5s", map[string]string{"Core Limit": "duration"}},
		"no duration":              {"echo soon", map[string]string{"core_hook_time_limit": "duration"}},
		"no count":                 {"echo 0", map[string]string{"core_snapshot_keep": "posint"}},
	} {
		clk, o := snapshotAt(t, root(t, c.answer), "/repo/a")
		o.Keys = c.keys
		if got, err := Snapshot(t.Context(), clk, o); err == nil {
			t.Errorf("%s: read %v", name, got)
		}
		if files, _ := filepath.Glob(filepath.Join(o.Dir, "*")); len(files) != 0 {
			t.Errorf("%s: left %v", name, files)
		}
	}
}

// A snapshot that cannot be kept still answers: the next read pays the
// resolver again. A file in the directory that is no snapshot of this shape
// is never pruned.
func TestASnapshotThatCannotBeKeptStillAnswers(t *testing.T) {
	dir, calls := counting(t)
	clk, o := snapshotAt(t, dir, "/repo/a")
	blocked := filepath.Join(t.TempDir(), "file")
	if err := os.WriteFile(blocked, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	o.Dir = filepath.Join(blocked, "settings")
	for range 2 {
		if got, err := Snapshot(t.Context(), clk, o); err != nil || got["core_hook_time_limit"] != "5s" {
			t.Fatalf("read %v, %v", got, err)
		}
	}
	if n := lookups(t, calls); n != 2*len(snapshotKeys) {
		t.Errorf("two reads with nowhere to keep a snapshot ran the resolver %d times", n)
	}

	clk, o = snapshotAt(t, dir, "/repo/a")
	if err := os.MkdirAll(o.Dir, 0o700); err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(o.Dir, "notes.tsv")
	stale := filepath.Join(o.Dir, strings.Repeat("0", 32)+".tsv")
	for _, f := range []string{other, stale} {
		if err := os.WriteFile(f, []byte("no snapshot\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := Snapshot(t.Context(), clk, o); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(other); err != nil {
		t.Errorf("a file that is no snapshot was pruned: %v", err)
	}
	if _, err := os.Stat(stale); err == nil {
		t.Error("a snapshot file that says no time was kept")
	}
}

// A setting that rules the whole host is read from the core and adopter
// layers alone, and never from a snapshot a repository's layers made.
func TestABaseSnapshotReadsNoRepositoryLayer(t *testing.T) {
	dir := root(t, `echo "x${PLANWRIGHT_REPO_ROOT:+-}${PLANWRIGHT_REPO_ROOT:-}"`)
	clk, o := snapshotAt(t, dir, "")
	o.Keys = map[string]string{"mission_control_escalation_hub": "name"}
	for _, base := range []bool{false, true, false} {
		o.Base = base
		want := "x"
		if base {
			want = "x-none"
		}
		if got, err := Snapshot(t.Context(), clk, o); err != nil || got["mission_control_escalation_hub"] != want {
			t.Errorf("base %v read %v, %v, want %s", base, got, err, want)
		}
	}
}

// A setting naming a program holds one name.
func TestASnapshotsNameIsOneProgram(t *testing.T) {
	for answer, ok := range map[string]bool{"hub": true, "none": true, "two hubs": false, "": false, "hub*": false, "../hub": false, "Hub": false, "a-hub": true, "hub-": false, "a--hub": false, "1hub": false} {
		clk, o := snapshotAt(t, root(t, "case \"$*\" in *globlist*) echo '"+answer+"' ;; esac"), "/repo/a")
		o.Keys = map[string]string{"mission_control_escalation_hub": "name"}
		if got, err := Snapshot(t.Context(), clk, o); (err == nil) != ok {
			t.Errorf("%q read as %v, %v", answer, got, err)
		}
	}
}
