package sessions

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// REQ-B1.6: with the store gone, its work products come back from their
// exports and the log, its workers from the registry, and where each works
// from git and the forge.
func TestTheStoreIsRebuiltFromWhatIsOutsideIt(t *testing.T) {
	b, r, ctx := newBooth(t), newRepo(t), t.Context()
	b.turnOn()
	r.git(r.main, "remote", "set-url", "origin", "https://forge.example/acme/widgets.git")
	head := r.git(r.worktree, "rev-parse", "HEAD")
	state := filepath.Join(b.home, "streamjson", "w")
	if err := errors.Join(os.MkdirAll(state, 0o700), os.WriteFile(filepath.Join(state, "cwd"), []byte(r.worktree+"\n"), 0o600)); err != nil {
		t.Fatal(err)
	}
	s := start(t, t.TempDir(), "w", alone)
	b.want(0, "register", "w", "alpha:task-1", "--owner", "mission-control:alpha", "--backend", "stream-json", "--state-dir", state,
		"--death-handle", process(s.pids[0]))
	b.want(0, "register", "gone", "alpha:task-2", "--owner", "mission-control:alpha", "--backend", "stream-json")
	for _, err := range []error{
		b.st.PutRule(ctx, "r-1", "a rule"),
		b.st.LogDecision(ctx, store.DecisionEntry{Session: "w", Outcome: "allow", Tier: "policy", Digest: "sha256:1"}),
	} {
		if err != nil {
			t.Fatal(err)
		}
	}
	was := b.worker("w")

	fresh, err := store.Open(ctx, store.Options{Dir: filepath.Join(t.TempDir(), "store"), BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: clock.NewFake(epoch)})
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := fresh.Close(); err != nil {
			t.Error(err)
		}
	}()
	var asked []string
	rebuild := &Rebuild{
		Store: fresh, From: b.dir, Trees: r.trees(), Host: "forge.example",
		Sync: func(ctx context.Context, only ...string) ([]string, error) {
			return b.shim.Sync(ctx, fresh, false, only...)
		},
		Pulls: func(_ context.Context, repo, sha string) ([]forge.Pull, error) {
			asked = append(asked, repo+"@"+sha)
			return []forge.Pull{{Number: "6", Head: branch}, {Number: "7", Open: true, Head: "another"}, {Number: "8", Open: true, Head: branch}}, nil
		},
	}
	if err := rebuild.Run(ctx); err != nil {
		t.Fatal(err)
	}
	if want := "acme/widgets@" + head; strings.Join(asked, " ") != want {
		t.Errorf("the forge was asked for %v, want %s", asked, want)
	}
	w, err := fresh.Worker(ctx, "w")
	if err != nil || w == nil {
		t.Fatalf("the worker came back as %+v, %v", w, err)
	}
	if w.Worktree != r.worktree || w.Branch != branch || w.Repo != "acme/widgets" || w.PR != "8" {
		t.Errorf("it works in %q on %q of %q for %q", w.Worktree, w.Branch, w.Repo, w.PR)
	}
	if w.Registration != was.Registration || w.OwnerRole != was.OwnerRole || len(w.Processes) != 1 || w.Processes[0].ID != s.ids[0] {
		t.Errorf("rebuilt\n%+v\nwant\n%+v", w, was)
	}
	// The new store's switch is off, so nothing is granted by a rebuilt row.
	if w.State != store.ShadowState {
		t.Errorf("the row came back %s", w.State)
	}
	if o, err := fresh.Worker(ctx, "gone"); err != nil || o == nil || o.Scope != "alpha:task-2" || o.Worktree != "" {
		t.Errorf("a worker of no known worktree came back as %+v, %v", o, err)
	}
	if ds, err := fresh.Decisions(ctx, epoch.Add(-time.Hour), epoch.Add(time.Hour)); err != nil || len(ds) != 1 {
		t.Errorf("the log came back as %+v, %v", ds, err)
	}
	if err := rebuild.Run(ctx); err == nil {
		t.Error("a store that holds work products was rebuilt over")
	}
}

// A forge that does not answer leaves out the pull request alone, and is said.
func TestARebuildWithoutTheForgeSaysSo(t *testing.T) {
	r, st, state := newRepo(t), newBooth(t).st, t.TempDir()
	if err := os.WriteFile(filepath.Join(state, "cwd"), []byte(r.worktree+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	r.git(r.main, "remote", "set-url", "origin", "git@forge.example:acme/widgets.git")
	down := errors.New("no answer")
	at := store.Registration{Scope: "alpha", StateDir: state}
	rebuild := &Rebuild{
		Store: st, From: t.TempDir(), Trees: r.trees(), Host: "forge.example",
		Sync: func(ctx context.Context, _ ...string) ([]string, error) {
			return []string{"torn"}, st.Mirror(ctx, proc.System{}, store.Mirrored{ID: "w", OwnerRole: "alpha", Registration: at})
		},
		Pulls: func(context.Context, string, string) ([]forge.Pull, error) { return nil, down },
	}
	err := rebuild.Run(t.Context())
	if !errors.Is(err, down) || !strings.Contains(err.Error(), "torn") {
		t.Errorf("the rebuild said %v", err)
	}
	if w, err := st.Worker(t.Context(), "w"); err != nil || w.Branch != branch || w.Repo != "acme/widgets" || w.PR != "" {
		t.Errorf("the worker came back as %+v, %v", w, err)
	}
}
