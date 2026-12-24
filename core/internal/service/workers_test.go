package service

import (
	"context"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// failing is the reason a duty of the running daemon fails for, "" for none.
func (r *rig) failing(duty string) string { return r.d.Status().Failing[duty] }

// results are the texts the worker's turns ended with.
func (r *rig) results(worker, prefix string) []string {
	r.t.Helper()
	ls, err := r.s.Listing(r.t.Context(), r.routing(), "mc")
	if err != nil {
		r.t.Fatal(err)
	}
	var out []string
	for _, l := range ls {
		if l.Item.Source == worker && l.Item.Kind == store.KindResult && strings.HasPrefix(l.Item.Body, prefix) {
			out = append(out, l.Item.Body)
		}
	}
	return out
}

// over waits for the daemon to have dropped the worker.
func (r *rig) over(worker string) {
	r.t.Helper()
	r.until(func() bool { return !slices.Contains(r.d.Status().Workers, worker) })
}

// REQ-E1.14: a worker taken over across an update still has its items routed
// by the host's settings, the escalation hub among them.
func TestAWorkerTakenOverIsRoutedByTheSettings(t *testing.T) {
	r := newRig(t)
	r.start()
	w, err := r.d.Launch(t.Context(), Launch{Row: store.Session{Type: call.HeadlessWorker, Program: "orphan"},
		Env: append(os.Environ(), fixtureEnv+"=ask"), Prompt: "go"})
	if err != nil {
		t.Fatal(err)
	}
	r.asked(w)
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	given, err := r.d.Suspend(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	given[0].Queue = []string{"more"}
	d, err := New(r.o)
	if err != nil {
		t.Fatal(err)
	}
	if err := d.Adopt(t.Context(), given); err != nil {
		t.Fatal(err)
	}
	r.d = d
	// The turn the queued message opens ends before the daemon's first round.
	var owner string
	for owner == "" {
		if its := r.source(w, store.KindResult); len(its) > 0 {
			owner = its[0].Owner
		}
	}
	if owner != store.RoleOwner("hub") {
		t.Errorf("the result went to %s, want the hub's mission control", owner)
	}
	r.run()
}

// source reads the items a session raised, whoever owns them.
func (r *rig) source(session string, kind store.Kind) []store.Item {
	r.t.Helper()
	ls, err := r.s.Listing(r.t.Context(), store.Routing{}, session)
	if err != nil {
		r.t.Fatal(err)
	}
	var out []store.Item
	for _, l := range ls {
		if l.Item.Source == session && l.Item.Kind == kind {
			out = append(out, l.Item)
		}
	}
	return out
}

// REQ-E1.9: an answer whose worker has ended has no channel left, so its
// sender is told and nothing is stored.
func TestAnAnswerForAnEndedWorkerIsRefused(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	r.asked(w)
	if err := syscall.Kill(r.d.owned()[0].pid, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	r.over(w)
	_, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: "{}"})
	if !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), "not a session this daemon runs") {
		t.Errorf("the sender was told %v", err)
	}
	if it := r.item(w + ":req-1"); it.State != "delivered" {
		t.Errorf("the prompt is %s", it.State)
	}
}

type countedScope struct{ kills *atomic.Int32 }

func (countedScope) Wrap(name string, args []string) (string, []string) { return name, args }
func (s countedScope) Kill() error                                      { s.kills.Add(1); return nil }

// REQ-F1.2: what a worker started ends with it, also when the worker ends by
// itself.
func TestAWorkerThatEndsLeavesNothingInItsScope(t *testing.T) {
	r := newRig(t)
	var kills atomic.Int32
	r.o.Scope = func(string) supervisor.Scope { return countedScope{&kills} }
	r.start()
	r.over(r.launch("leave"))
	if n := kills.Load(); n != 1 {
		t.Errorf("the scope of a worker that ended was ended %d times, want once", n)
	}
}

// A worker whose row a handover of its role already retired ends with nothing
// left failing.
func TestAnEndedWorkerAlreadyRetiredIsNoFailure(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("tell")
	r.result(w, "told go")
	if err := r.s.Collect(t.Context(), w); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Kill(r.d.owned()[0].pid, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	r.over(w)
	r.step(bound)
	if why := r.failing("retiring " + w); why != "" {
		t.Errorf("the ended worker is still failing: %s", why)
	}
}

// REQ-E1.14: a push the notification seam sits on holds up no delivery.
func TestASlowPushHoldsUpNoDelivery(t *testing.T) {
	r := newRig(t)
	r.hub = ""
	held, asked := make(chan struct{}), make(chan struct{}, 8)
	r.o.Notify = func(ctx context.Context, _, _ string) error {
		asked <- struct{}{}
		select {
		case <-held:
		case <-ctx.Done():
		}
		return ctx.Err()
	}
	r.unsettled = true
	r.start()
	t.Cleanup(func() { close(held) })
	r.worker("w", "alpha", "mc")
	r.raise()
	r.step(bound)
	r.step(timer)
	// A turn starts no push pass while the last one still runs, so the push may
	// come at a later turn.
	r.until(func() bool {
		select {
		case <-asked:
			return true
		default:
			return false
		}
	})
	if _, err := r.s.Raise(t.Context(), r.routing(), "p2", store.KindPrompt, "w", "another"); err != nil {
		t.Fatal(err)
	}
	r.step(bound)
	if it := r.item("p2"); it.State != "delivered" {
		t.Errorf("with a push under way the next prompt is %s", it.State)
	}
}

// REQ-H1.5: with the switch off a daemon that still runs a worker carries that
// worker's items and answers, and acts for no other session.
func TestWithTheSwitchOffOnlyAnOwnedWorkerIsCarried(t *testing.T) {
	r := newRig(t)
	r.hub = ""
	r.start()
	w := r.launch("ask")
	r.asked(w)
	r.live.Store(false)
	r.worker("w", "alpha", "mc")
	r.raise()
	r.step(timer + bound)
	if it := r.item("p"); it.State != "queued" {
		t.Errorf("another session's prompt is %+v", it)
	}
	if got := r.pushed(); len(got) != 1 {
		t.Errorf("the pushes are %v, want the owned worker's alone", got)
	}
	if _, err := r.ask(Request{Op: OpRead, Hook: as("mc"), Item: "p"}); !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), "switch is off") {
		t.Errorf("another session's item was acknowledged: %v", err)
	}
	if _, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: "{}"}); err != nil {
		t.Fatal(err)
	}
	r.result(w, "answered {}")
}

// REQ-B1.4: withdrawing the yes stops the daemon at once, a check of a new
// install under way or not.
func TestAWithdrawnYesWaitsForNoCheck(t *testing.T) {
	r := newRig(t)
	checking := make(chan struct{}, 8)
	r.o.Verify = func(ctx context.Context, _ Install) error {
		checking <- struct{}{}
		<-ctx.Done()
		return ctx.Err()
	}
	r.start()
	r.unsettled = true
	r.mu.Lock()
	r.at = Install{Root: "/roots/2.0.0", Version: "2.0.0"}
	r.mu.Unlock()
	r.step(time.Minute)
	<-checking
	r.denied.Store(true)
	r.clk.Advance(bound)
	if e := <-r.ended; e.why != Disallowed || e.err != nil {
		t.Errorf("the daemon ended as %+v", e)
	}
}

// An item its own session owns is not written to that session: the turn it
// opened would end in another.
func TestASessionIsNotToldItsOwnItem(t *testing.T) {
	r := newRig(t)
	r.start()
	lead := r.launch("tell")
	r.result(lead, "told go")
	r.d.deliver(store.Delivery{Item: store.Item{ID: "mine", Kind: store.KindResult, Source: lead, Body: "mine"}, To: lead})
	r.d.deliver(store.Delivery{Item: store.Item{ID: "theirs", Kind: store.KindResult, Source: "w", Body: "theirs"}, To: lead})
	if got := r.result(lead, "told planwright inbox"); !strings.HasSuffix(got.Body, "theirs") {
		t.Errorf("the session was told %q", got.Body)
	}
}

// REQ-E1.9, REQ-F1.4: a worker reading nothing holds a move up, stays the
// daemon's, and reads the answer it was being written once.
func TestAHeldUpMoveWritesAnAnswerOnce(t *testing.T) {
	r := newRig(t)
	r.start()
	ready := filepath.Join(filepath.Dir(r.dir), "ready")
	if err := syscall.Mkfifo(ready, 0o600); err != nil {
		t.Fatal(err)
	}
	w := r.launch("stall", "FIXTURE_READY="+ready)
	r.asked(w)
	text := `"` + strings.Repeat("long ", 60<<10) + `"`
	if _, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: text}); err != nil {
		t.Fatal(err)
	}
	o := r.d.owned()[0]
	// A token still there is one more wake for a writer already in the write.
	for range patience {
		if len(o.answers) == 0 {
			break
		}
		if _, err := r.ask(Request{Op: OpStatus}); err != nil {
			t.Fatal(err)
		}
	}
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	held := make(chan error, 1)
	go func() {
		_, err := r.d.Suspend(context.WithoutCancel(t.Context()))
		held <- err
	}()
	for waiting := true; waiting; {
		select {
		case err := <-held:
			if err == nil || !strings.Contains(err.Error(), "part way through") {
				t.Fatalf("the move was not held up: %v", err)
			}
			waiting = false
		default:
			r.clk.Advance(r.o.Grace)
		}
	}
	r.mu.Lock()
	r.at = r.o.Install
	r.mu.Unlock()
	r.run()
	r.step(bound)
	if err := os.WriteFile(ready, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	r.result(w, "answered ")
	r.d.deliver(store.Delivery{Item: store.Item{ID: "last", Kind: store.KindResult, Source: "x", Body: "last"}, To: w})
	r.result(w, "told planwright inbox")
	if got := r.results(w, "answered "); len(got) != 1 || got[0] != "answered "+text {
		t.Errorf("the worker read %d answers", len(got))
	}
}

// flaky is a socket whose first call fails as one does on a host out of
// descriptors.
type flaky struct {
	net.Listener
	failed *atomic.Bool
}

func (f flaky) Accept() (net.Conn, error) {
	if f.failed.CompareAndSwap(false, true) {
		return nil, &net.OpError{Op: "accept", Err: syscall.EMFILE}
	}
	return f.Listener.Accept()
}

// A call the host could not take passes: the daemon and its workers go on.
func TestAFailedAcceptEndsNoDaemon(t *testing.T) {
	r := newRig(t)
	var failed atomic.Bool
	r.wrap = func(ln net.Listener) net.Listener { return flaky{ln, &failed} }
	r.start()
	select {
	case <-r.clk.backoff:
	case e := <-r.ended:
		t.Fatalf("the daemon ended as %+v", e)
	}
	for range 3 {
		r.step(bound)
	}
	if _, err := r.ask(Request{Op: OpStatus}); err != nil {
		t.Errorf("the daemon takes no calls: %v", err)
	}
}

// A caller that gives up before its answer is no failure of the daemon's.
func TestACallerThatHangsUpIsNoFailure(t *testing.T) {
	r := newRig(t)
	judging, left := make(chan struct{}), make(chan struct{})
	r.o.Judge = func(context.Context, []byte) (Decision, error) {
		close(judging)
		<-left
		return Decision{}, nil
	}
	r.start()
	c, err := dial(t.Context(), r.dir)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.Write([]byte(`{"op":"hook"}`)); err != nil {
		t.Fatal(err)
	}
	if err := c.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	<-judging
	c.Close()
	close(left)
	r.halt()
	if why := r.failing("socket"); why != "" {
		t.Errorf("the daemon counts it a failure: %s", why)
	}
}

// A changed setting reaches a daemon on trial as it does a live one.
func TestSettingsAreReadAgainWithTheSwitchOff(t *testing.T) {
	r := newRig(t)
	r.live.Store(false)
	var later atomic.Bool
	read := r.o.Settings
	r.o.Settings = func(ctx context.Context) (Settings, error) {
		set, err := read(ctx)
		if later.Load() {
			set.Update = 7 * time.Minute
		}
		return set, err
	}
	r.start()
	later.Store(true)
	r.step(time.Hour)
	if set, err := r.d.settings(t.Context()); err != nil || set.Update != 7*time.Minute {
		t.Errorf("the update interval is still %s, %v", set.Update, err)
	}
}

// Settings that cannot be read when the daemon goes on after a move it could
// not make leave the last ones in force: its workers live.
func TestADaemonGoesOnWithItsLastSettings(t *testing.T) {
	r := newRig(t)
	var broken atomic.Bool
	read := r.o.Settings
	r.o.Settings = func(ctx context.Context) (Settings, error) {
		if broken.Load() {
			return Settings{}, errors.New("the resolver is slow")
		}
		return read(ctx)
	}
	r.start()
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	r.mu.Lock()
	r.at = r.o.Install
	r.mu.Unlock()
	broken.Store(true)
	r.run()
	r.step(bound)
}

// What keeps the daemon from acting is in its status: a move not made, and a
// switch it cannot read.
func TestTheStatusSaysWhatKeepsTheDaemonBack(t *testing.T) {
	r := newRig(t)
	var unreadable atomic.Bool
	r.o.Live = func(context.Context) (bool, error) {
		if unreadable.Load() {
			return false, errors.New("the store is busy")
		}
		return r.live.Load(), nil
	}
	r.start()
	r.d.Stayed(errors.New("no exec here"))
	unreadable.Store(true)
	r.step(bound)
	if why := r.failing("move"); !strings.Contains(why, "staying on "+r.at.Root) || !strings.Contains(why, "no exec here") {
		t.Errorf("a move not made reads as %q", why)
	}
	if why := r.failing("live-switch"); !strings.Contains(why, "the store is busy") {
		t.Errorf("an unreadable switch reads as %q", why)
	}
	unreadable.Store(false)
	r.step(time.Minute)
	if len(r.d.Status().Failing) != 0 {
		t.Errorf("still failing: %v", r.d.Status().Failing)
	}
}

// A daemon giving its workers up starts none: one launched then would be in
// no one's hands.
func TestNoWorkerStartsWhileTheDaemonMoves(t *testing.T) {
	r := newRig(t)
	r.start()
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	given, err := r.d.Suspend(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	l := Launch{Row: store.Session{Type: call.HeadlessWorker, Program: "alpha"}, Launcher: "mc", Env: append(os.Environ(), fixtureEnv+"=tell")}
	if _, err := r.d.Launch(t.Context(), l); err == nil {
		t.Error("a worker was launched into a move")
	}
	if err := r.d.Adopt(t.Context(), given); err != nil {
		t.Fatal(err)
	}
	if _, err := r.d.Launch(t.Context(), l); err != nil {
		t.Errorf("after a move not made: %v", err)
	}
}

// REQ-B1.9: the operator is no session, so no worker is launched as one.
func TestNoWorkerIsTheOperator(t *testing.T) {
	r := newRig(t)
	r.start()
	l := Launch{Row: store.Session{ID: store.Operator, Type: call.HeadlessWorker, Program: "alpha"}, Launcher: "mc", Env: append(os.Environ(), fixtureEnv+"=tell")}
	if _, err := r.d.Launch(t.Context(), l); err == nil || !strings.Contains(err.Error(), "not a session id") {
		t.Errorf("a worker launched as the operator: %v", err)
	}
	if run := r.d.Status().Workers; len(run) != 0 {
		t.Errorf("the daemon runs %q, want no worker", run)
	}
	// The name is still free: the refused launch recorded no row for it.
	r.worker(store.Operator, "alpha", "mc")
}

// An item that cannot be stored is told, not dropped in silence.
func TestAnItemNotStoredIsAFailure(t *testing.T) {
	r := newRig(t)
	r.start()
	if _, err := r.d.supervised("nobody").Items.Raise(t.Context(), store.Routing{}, "nobody:1", store.KindPrompt, "nobody", "may I?"); err == nil {
		t.Fatal("an item of a session with no row was stored")
	}
	if why := r.failing("items of nobody"); why == "" {
		t.Error("the lost item is in no one's status")
	}
}

// kill ends a running worker as a crash does.
func (r *rig) kill(worker string) {
	r.t.Helper()
	for _, o := range r.d.owned() {
		if o.session == worker {
			if err := syscall.Kill(o.pid, syscall.SIGKILL); err != nil {
				r.t.Fatal(err)
			}
			return
		}
	}
	r.t.Fatalf("the daemon does not run %s", worker)
}

// REQ-E1.15: with the switch off no one else carries the items of a worker the
// daemon ran, so its end does not leave them waiting.
func TestAnEndedWorkersItemsAreStillCarried(t *testing.T) {
	r := newRig(t)
	r.hub = ""
	r.start()
	w := r.launch("ask")
	r.asked(w)
	r.live.Store(false)
	r.step(bound)
	r.kill(w)
	r.over(w)
	r.step(timer + bound)
	r.step(timer + bound)
	if got := r.pushed(); len(got) != 2 {
		t.Errorf("the pushes are %v, want its open prompt's and its last result's", got)
	}
	if _, err := r.ask(Request{Op: OpRead, Hook: as("mc"), Item: w + ":req-1"}); err != nil {
		t.Errorf("the item cannot be acknowledged: %v", err)
	}
}

type slowScope struct{ asked, held chan struct{} }

func (slowScope) Wrap(name string, args []string) (string, []string) { return name, args }
func (s slowScope) Kill() error                                      { close(s.asked); <-s.held; return nil }

// REQ-E1.9: a worker whose process is gone reads no answer, however long its
// scope takes to end.
func TestAnAnswerIsRefusedWhileAWorkerIsCleanedUp(t *testing.T) {
	r := newRig(t)
	scope := slowScope{make(chan struct{}), make(chan struct{})}
	r.o.Scope = func(string) supervisor.Scope { return scope }
	r.start()
	w := r.launch("ask")
	r.asked(w)
	r.kill(w)
	<-scope.asked
	_, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: "{}"})
	close(scope.held)
	if !errors.Is(err, ErrRefused) {
		t.Errorf("the sender was told %v", err)
	}
	r.over(w)
}

// Workers that end together are each retired once, with none left failing.
func TestWorkersEndingTogetherAreRetiredOnce(t *testing.T) {
	r := newRig(t)
	r.start()
	var all []string
	for range 6 {
		w := r.launch("tell")
		r.result(w, "told go")
		all = append(all, w)
	}
	for _, w := range all {
		r.kill(w)
	}
	for _, w := range all {
		r.over(w)
	}
	r.step(bound)
	for _, w := range all {
		if why := r.failing("retiring " + w); why != "" {
			t.Errorf("%s is still failing: %s", w, why)
		}
	}
}

// A stop cuts short the turn that was retiring an ended worker, so stopping
// the workers retires what that turn put back.
func TestAStopRetiresWhatACutShortTurnDidNot(t *testing.T) {
	r := newRig(t)
	r.start()
	r.worker("w", "alpha", "mc")
	r.halt()
	r.d.mu.Lock()
	r.d.unretired["w"] = true
	r.d.mu.Unlock()
	cut, cancel := context.WithCancel(t.Context())
	cancel()
	r.d.retire(cut)
	if r.failing("retiring w") == "" {
		t.Fatal("the turn cut short retired the worker")
	}
	if err := r.d.StopWorkers(cut); err != nil {
		t.Fatal(err)
	}
	if at, err := r.s.Place(t.Context(), "w"); err != nil || at != "" {
		t.Errorf("the ended worker's row is still live: %q, %v", at, err)
	}
	if why := r.failing("retiring w"); why != "" {
		t.Errorf("the ended worker is still failing: %s", why)
	}
}

// REQ-E1.14: the store's upkeep, however slow, holds up no delivery.
func TestSlowUpkeepHoldsUpNoDelivery(t *testing.T) {
	r := newRig(t)
	turning := make(chan struct{}, 8)
	// The daemon reads its settings once at its start, and its upkeep reads
	// them again before anything else.
	set, started := r.o.Settings, false
	r.o.Settings = func(ctx context.Context) (Settings, error) {
		if !started {
			started = true
			return set(ctx)
		}
		turning <- struct{}{}
		<-ctx.Done()
		return Settings{}, ctx.Err()
	}
	r.unsettled = true
	r.start()
	<-turning
	r.worker("w", "alpha", "mc")
	r.raise()
	r.step(bound)
	if it := r.item("p"); it.State != "delivered" {
		t.Errorf("with the upkeep under way the prompt is %s", it.State)
	}
}

// REQ-E1.9, REQ-F1.4: an answer written before a move, and not yet marked so,
// is not written again after it.
func TestAnAnswerWrittenBeforeAMoveIsNotWrittenAgain(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	r.asked(w)
	r.moves(Install{Root: "/roots/2.0.0", Version: "2.0.0"})
	given, err := r.d.Suspend(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	id := w + ":req-1"
	if err := r.s.Answer(t.Context(), id, "mc", "{}", MaxAnswer); err != nil {
		t.Fatal(err)
	}
	given[0].Sent = []string{id}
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
	r.until(func() bool {
		left, err := r.s.Answers(t.Context(), w)
		return err == nil && len(left) == 0
	})
	r.d.deliver(store.Delivery{Item: store.Item{ID: "last", Kind: store.KindResult, Source: "x", Body: "last"}, To: w})
	r.result(w, "told planwright inbox")
	if got := r.results(w, "answered "); len(got) != 0 {
		t.Errorf("the worker was written the answer again: %v", got)
	}
}

// REQ-F1.4: a session is stale beside an installed version, never beside the
// checkout a daemon was started from.
func TestADaemonOfACheckoutFindsNoSessionStale(t *testing.T) {
	for _, checkout := range []bool{false, true} {
		r := newRig(t)
		r.at = Install{Root: "/src/planwright", Version: "dev"}
		r.o.Install, r.o.Checkout = r.at, checkout
		r.start()
		r.step(bound)
		ls, err := r.s.Listing(t.Context(), r.routing(), "mc")
		if err != nil {
			t.Fatal(err)
		}
		if raised := slices.ContainsFunc(ls, func(l store.Listed) bool { return strings.HasPrefix(l.Item.ID, "stale-root:") }); raised == checkout {
			t.Errorf("run from a checkout %v, sessions raised as stale: %v", checkout, raised)
		}
	}
}

// A worker handed over that cannot be taken is ended, not left running with no
// one reading it.
func TestAWorkerThatCannotBeAdoptedIsEnded(t *testing.T) {
	r := newRig(t)
	r.start()
	worker := exec.CommandContext(t.Context(), "/bin/sh", "-c", "read -r line")
	worker.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	in, err := worker.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	if err := worker.Start(); err != nil {
		t.Fatal(err)
	}
	var given Handover
	given.Session, given.PID, given.In, given.Out = "gone", worker.Process.Pid, -1, -1
	if err := r.d.Adopt(t.Context(), []Handover{given}); err == nil {
		t.Error("a worker with no pipes was taken over")
	}
	if err := syscall.Kill(worker.Process.Pid, 0); !errors.Is(err, syscall.ESRCH) {
		t.Errorf("the worker still runs: %v", err)
		_ = worker.Process.Kill()
	}
}

// dead is a socket that fails every call until it is closed.
type dead struct {
	net.Listener
	closed atomic.Bool
}

func (d *dead) Accept() (net.Conn, error) {
	if d.closed.Load() {
		return nil, net.ErrClosed
	}
	return nil, &net.OpError{Op: "accept", Err: syscall.EMFILE}
}

func (d *dead) Close() error {
	d.closed.Store(true)
	return d.Listener.Close()
}

// A socket that never takes a call again ends the daemon, for its service
// manager to start afresh.
func TestASocketThatStaysRefusedEndsTheDaemon(t *testing.T) {
	r := newRig(t)
	r.wrap = func(ln net.Listener) net.Listener { return &dead{Listener: ln} }
	r.start()
	for range 10 * maxRefusals {
		select {
		case e := <-r.ended:
			if !errors.Is(e.err, syscall.EMFILE) {
				t.Errorf("the daemon ended as %+v", e)
			}
			return
		case <-r.clk.waiting:
			r.clk.Advance(bound / 2)
		case <-r.clk.backoff:
			r.clk.Advance(acceptWait)
		}
	}
	t.Error("the daemon goes on with a dead socket")
}
