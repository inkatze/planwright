package service

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
)

// waiter answers for the store's waits with what a test says of each.
type waiter struct {
	s       *store.Store
	mu      sync.Mutex
	ended   bool
	over    string
	off     bool
	refused error
	given   []string
}

func (w *waiter) set(f func(w *waiter)) {
	w.mu.Lock()
	defer w.mu.Unlock()
	f(w)
}

func (w *waiter) Waiting(ctx context.Context) ([]store.Wait, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	ws, err := w.s.Waits(ctx)
	if w.off {
		return nil, err
	}
	for i := range ws {
		ws[i].TurnEnded, ws[i].Over = w.ended, w.over
	}
	return ws, err
}

func (w *waiter) Brief(_ context.Context, wait store.Wait) (string, []string, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	return "after " + wait.Session, w.given, w.refused
}

// waits gives a rig's daemon the waits of its store.
func (r *rig) waits() *waiter {
	w := &waiter{s: r.s}
	r.o.Waits = NewWaits(w)
	return w
}

func (r *rig) begin(worker string) {
	r.t.Helper()
	if err := r.s.BeginWait(r.t.Context(), store.Wait{Session: worker, Event: "ci-done", Reason: "the checks run"}); err != nil {
		r.t.Fatal(err)
	}
}

func (r *rig) place(session string) string {
	r.t.Helper()
	at, err := r.s.Place(r.t.Context(), session)
	if err != nil {
		r.t.Fatal(err)
	}
	return at
}

// next is the one worker that runs.
func (r *rig) next() string {
	r.t.Helper()
	var ws []string
	r.until(func() bool { ws = r.d.Status().Workers; return len(ws) == 1 })
	return ws[0]
}

// lost are the failures raised about a wait nobody is started again for.
func (r *rig) lost() []string {
	r.t.Helper()
	ls, err := r.s.Listing(r.t.Context(), r.routing(), "mc")
	if err != nil {
		r.t.Fatal(err)
	}
	var out []string
	for _, l := range ls {
		if strings.HasPrefix(l.Item.ID, "wait-lost:") {
			out = append(out, l.Item.Owner+" "+l.Item.Body)
		}
	}
	return out
}

func (r *rig) noWait() bool {
	r.t.Helper()
	ws, err := r.s.Waits(r.t.Context())
	if err != nil {
		r.t.Fatal(err)
	}
	return len(ws) == 0
}

// REQ-G1.7: a worker that waits ends once its turn is over, keeps its row
// while it waits, and is started again from its brief when the wait ends.
func TestAWaitingWorkerEndsAndIsStartedAgain(t *testing.T) {
	r := newRig(t)
	w := r.waits()
	r.start()
	first := r.launch("tell")
	r.result(first, "told go")
	r.begin(first)
	r.step(bound)
	if !slices.Contains(r.d.Status().Workers, first) {
		t.Fatal("the worker was ended in the turn it began the wait in")
	}
	w.set(func(w *waiter) { w.ended = true })
	r.over(first)
	r.step(bound)
	if r.place(first) == "" || len(r.lost()) != 0 {
		t.Fatalf("a waiting worker's row went: %v", r.lost())
	}
	w.set(func(w *waiter) { w.over, w.refused = "ci-done", errors.New("no brief") })
	r.step(bound)
	if len(r.d.Status().Workers) != 0 || r.failing("waits") == "" {
		t.Error("a worker started with no brief")
	}
	w.set(func(w *waiter) { w.refused = nil })
	second := r.next()
	if got := r.result(second, "told after "+first); got.Program != "alpha" {
		t.Errorf("the next worker's program is %q", got.Program)
	}
	if r.place(first) != "" || !r.noWait() {
		t.Error("the worker that waited still has its row or its wait")
	}
	w.set(func(w *waiter) { w.over = "" })
	r.begin(second)
	r.over(second)
	w.set(func(w *waiter) { w.over = "ci-done" })
	r.result(r.next(), "told after "+second)
}

// REQ-G1.7: a wait outlives the daemon's move onto a new install.
func TestAWaitOutlivesAMove(t *testing.T) {
	r := newRig(t)
	w := r.waits()
	r.start()
	waited := r.launch("tell")
	r.result(waited, "told go")
	r.begin(waited)
	w.set(func(w *waiter) { w.ended = true })
	r.over(waited)
	running := r.launch("tell")
	r.result(running, "told go")
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	given, err := r.d.Suspend(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	b, err := json.Marshal(given)
	if err != nil {
		t.Fatal(err)
	}
	given = nil
	if err := json.Unmarshal(b, &given); err != nil {
		t.Fatal(err)
	}
	r.o.Waits = NewWaits(w)
	if r.d, err = New(r.o); err != nil {
		t.Fatal(err)
	}
	if err := r.d.Adopt(t.Context(), given); err != nil {
		t.Fatal(err)
	}
	r.mu.Lock()
	r.at = r.o.Install
	r.mu.Unlock()
	r.run()
	r.begin(running)
	r.over(running)
	if len(r.lost()) != 0 {
		t.Fatalf("lost across the move: %v", r.lost())
	}
	w.set(func(w *waiter) { w.over = "ci-done" })
	r.until(func() bool { return len(r.d.Status().Workers) == 2 })
	if r.place(waited) != "" || r.place(running) != "" {
		t.Error("a worker that waited kept its row")
	}
	if err := Abandon([]Handover{{Waiting: true}}, time.Minute, r.clk, nil); err != nil {
		t.Errorf("a waiting worker has no process to end: %v", err)
	}
}

// A wait the daemon cannot end with a new worker is told to the worker's
// owner, not left standing.
func TestAWaitNobodyIsStartedForIsRaised(t *testing.T) {
	for name, gone := range map[string]func(r *rig, w *waiter){
		"the ledger goes off":  func(_ *rig, w *waiter) { w.set(func(w *waiter) { w.off = true }) },
		"the service goes off": func(r *rig, _ *waiter) { r.live.Store(false) },
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			w := r.waits()
			r.start()
			id := r.launch("tell")
			r.result(id, "told go")
			r.begin(id)
			w.set(func(w *waiter) { w.ended = true })
			r.over(id)
			gone(r, w)
			r.step(bound)
			if got := r.lost(); len(got) != 1 || !strings.Contains(got[0], "the checks run") || !strings.HasPrefix(got[0], store.RoleOwner("alpha")) {
				t.Errorf("raised %q", got)
			}
			if r.place(id) != "" || !r.noWait() {
				t.Error("the row or the wait still stands")
			}
		})
	}
	t.Run("another's worker", func(t *testing.T) {
		r := newRig(t)
		w := r.waits()
		r.start()
		r.worker("w", "alpha", "mc")
		r.begin("w")
		r.step(bound)
		if len(r.lost()) != 0 {
			t.Fatal("raised before the turn was over")
		}
		w.set(func(w *waiter) { w.ended = true })
		r.step(bound)
		r.step(bound)
		if got := r.lost(); len(got) != 1 || !r.noWait() {
			t.Errorf("raised %q", got)
		}
		if r.place("w") == "" {
			t.Error("a worker the daemon does not run was retired")
		}
	})
	t.Run("the daemon stops", func(t *testing.T) {
		r := newRig(t)
		w := r.waits()
		r.start()
		id := r.launch("tell")
		r.result(id, "told go")
		r.begin(id)
		w.set(func(w *waiter) { w.ended = true })
		r.over(id)
		r.halt()
		if err := r.d.StopWorkers(t.Context()); err != nil {
			t.Fatal(err)
		}
		if got := r.lost(); len(got) != 1 || r.place(id) != "" || !r.noWait() {
			t.Errorf("raised %q", got)
		}
	})
}

// REQ-G1.7: what a brief gave a worker that then did not start was read by
// nobody.
func TestABriefNobodyReadLeavesItsItems(t *testing.T) {
	r := newRig(t)
	w := r.waits()
	r.start()
	dir := filepath.Join(t.TempDir(), "worktree")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	id, err := r.d.Launch(t.Context(), Launch{Row: store.Session{Type: call.HeadlessWorker, Program: "alpha"}, Launcher: "mc", Dir: dir,
		Env: append(os.Environ(), fixtureEnv+"=tell"), Prompt: "go"})
	if err != nil {
		t.Fatal(err)
	}
	r.result(id, "told go")
	r.begin(id)
	w.set(func(w *waiter) { w.ended, w.given = true, []string{"m-1"} })
	r.over(id)
	r.step(bound)
	if _, err := r.s.Send(t.Context(), "m-1", "mc", store.SessionOwner(id), "Use blue."); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	w.set(func(w *waiter) { w.over = "ci-done" })
	r.until(func() bool { return len(r.lost()) == 1 })
	if it, err := r.s.Item(t.Context(), "m-1"); err != nil || it.State == "read" {
		t.Errorf("the message is %q, %v", it.State, err)
	}
}
