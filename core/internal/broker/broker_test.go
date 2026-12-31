package broker

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// scope is a session's worktree and scratch under one temporary directory,
// and a credential file in its home.
func scope(t *testing.T) Scope {
	t.Helper()
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	sc := Scope{Worktree: filepath.Join(tmp, "wt"), Scratch: filepath.Join(tmp, "scratch")}
	for _, d := range []string{sc.Worktree, sc.Scratch, filepath.Join(home(sc), ".config", "gh")} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	put(t, filepath.Join(home(sc), ".config", "gh", "hosts.yml"), "oauth_token: secret")
	put(t, filepath.Join(sc.Worktree, "out.txt"), "test output")
	return sc
}

// home is the session's home directory beside its worktree and scratch.
func home(sc Scope) string { return filepath.Join(filepath.Dir(sc.Worktree), "home") }

func put(t *testing.T, path, body string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

// pending is a list request from sc's worktree whose call still waits.
func pending(t *testing.T, sc Scope) string {
	t.Helper()
	b, err := json.Marshal(Request{Args: []string{"list"}, Cwd: sc.Worktree, Deadline: start.Add(time.Hour)})
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// request leaves body in dir as request id whole, as Send does, so a broker
// polling the directory never reads it half-written.
func request(t *testing.T, dir, id, body string) {
	t.Helper()
	put(t, filepath.Join(dir, id+".tmp"), body)
	if err := os.Rename(filepath.Join(dir, id+".tmp"), filepath.Join(dir, id+".req")); err != nil {
		t.Fatal(err)
	}
}

// answered waits for an answer at res; the test's own time limit ends a
// wait for one that never comes.
func answered(t *testing.T, res string) {
	t.Helper()
	for {
		if _, err := os.Lstat(res); err == nil {
			return
		}
		runtime.Gosched()
	}
}

// serving serves spool with run until the test ends. The test's folders are
// removed only once Serve has returned, since it may still leave an answer
// after the context ends.
func serving(t *testing.T, spool string, sc Scope, sv Serving, run func(context.Context, Call) Response) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	tmp := t.TempDir()
	served := make(chan struct{})
	go func() {
		defer close(served)
		_ = Serve(ctx, spool, sc, tmp, sv, run)
	}()
	t.Cleanup(func() {
		cancel()
		<-served
	})
}

var start = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

// turning is a clock that stays at start and ends every wait at once, so a
// polling loop under test turns as fast as the scheduler lets it and no
// deadline after start ever passes.
type turning struct{}

func (turning) Now() time.Time { return start }

func (turning) After(time.Duration) <-chan time.Time {
	runtime.Gosched()
	c := make(chan time.Time, 1)
	c <- start
	return c
}

// stepping is a clock that ends every wait at once and moves by it, so time
// passes for a polling loop only as it waits.
type stepping struct{ f *clock.Fake }

func newStepping() stepping { return stepping{clock.NewFake(start)} }

func (s stepping) Now() time.Time { return s.f.Now() }

func (s stepping) After(d time.Duration) <-chan time.Time {
	runtime.Gosched()
	s.f.Advance(d)
	return s.f.After(0)
}

func accept(t *testing.T, r Request, sc Scope) (Call, error) {
	t.Helper()
	return Accept(r, sc, t.TempDir())
}

// A record write is run in the session's worktree with its step context
// and nothing else of what the session sent.
func TestARecordWriteIsAccepted(t *testing.T) {
	sc := scope(t)
	c, err := accept(t, Request{
		Args: []string{"write", "--run", "000001", "--point", "pre-pr", "--step", "lint", "--outcome", "passed"},
		Env:  map[string]string{"PLANWRIGHT_STEP_UNIT_KIND": "flight", "PLANWRIGHT_STEP_WORKTREE": sc.Worktree},
		Cwd:  sc.Worktree,
	}, sc)
	if err != nil {
		t.Fatal(err)
	}
	if c.Dir != sc.Worktree || c.Args[2] != "write" || !slices.Contains(c.Env, "PLANWRIGHT_STEP_UNIT_KIND=flight") {
		t.Errorf("accepted %+v", c)
	}
}

// A call from below the worktree, or naming it through a link, runs on the
// worktree as the broker resolved it, so a link swapped in after the check
// cannot send the records elsewhere.
func TestACallRunsOnTheResolvedWorktree(t *testing.T) {
	sc := scope(t)
	sub := filepath.Join(sc.Worktree, "sub")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(sc.Scratch, "alias")
	if err := os.Symlink(sc.Worktree, alias); err != nil {
		t.Fatal(err)
	}
	for _, r := range []Request{
		{Args: []string{"list"}, Cwd: sub},
		{Args: []string{"--worktree", alias, "list"}, Cwd: sc.Worktree},
		{Args: []string{"list"}, Cwd: sc.Worktree, Env: map[string]string{"PLANWRIGHT_STEP_WORKTREE": alias}},
	} {
		c, err := accept(t, r, sc)
		if err != nil {
			t.Fatalf("%+v: %v", r, err)
		}
		if c.Dir != sc.Worktree || !slices.Equal(c.Args, []string{"--worktree", sc.Worktree, "list"}) {
			t.Errorf("%+v ran as %+v", r, c)
		}
		for _, e := range c.Env {
			if strings.HasPrefix(e, "PLANWRIGHT_STEP_WORKTREE=") && e != "PLANWRIGHT_STEP_WORKTREE="+sc.Worktree {
				t.Errorf("%+v passed %s", r, e)
			}
		}
	}
}

// What the broker refuses: a verb that reaches the forge, an unknown verb,
// another worktree, a directory outside the session's, a variable outside
// the step context, and bytes no argument may hold.
func TestWhatTheBrokerRefuses(t *testing.T) {
	sc := scope(t)
	for name, r := range map[string]Request{
		"the forge status verb":    {Args: []string{"status", "--point", "pre-ready-flip", "--repo", "o/r"}, Cwd: sc.Worktree},
		"an unknown verb":          {Args: []string{"rm", "-rf"}, Cwd: sc.Worktree},
		"no verb":                  {Cwd: sc.Worktree},
		"another worktree":         {Args: []string{"--worktree", sc.Scratch, "list"}, Cwd: sc.Worktree},
		"a directory outside":      {Args: []string{"list"}, Cwd: home(sc)},
		"a variable outside":       {Args: []string{"list"}, Cwd: sc.Worktree, Env: map[string]string{"PLANWRIGHT_SECRET_SCREEN_TOOL": "/tmp/x"}},
		"a path variable":          {Args: []string{"list"}, Cwd: sc.Worktree, Env: map[string]string{"PATH": "/tmp"}},
		"another worktree's steps": {Args: []string{"list"}, Cwd: sc.Worktree, Env: map[string]string{"PLANWRIGHT_STEP_WORKTREE": sc.Scratch}},
		"a NUL in an argument":     {Args: []string{"list", "--run", "0\x001"}, Cwd: sc.Worktree},
		"excerpt with a worktree":  {Args: []string{"--worktree", sc.Worktree, "excerpt", "out.txt"}, Cwd: sc.Worktree},
		"a newline in a variable":  {Args: []string{"list"}, Cwd: sc.Worktree, Env: map[string]string{"PLANWRIGHT_STEP_BRANCH": "a\nb"}},
	} {
		if _, err := accept(t, r, sc); !errors.Is(err, ErrRefused) {
			t.Errorf("%s: accepted (%v)", name, err)
		}
	}
}

// An excerpt file longer than the broker keeps is refused whole, never cut
// to a part the session did not name.
func TestAnOversizedExcerptFileIsRefused(t *testing.T) {
	sc := scope(t)
	put(t, filepath.Join(sc.Worktree, "big.txt"), strings.Repeat("x", MaxOutput+1))
	tmp := t.TempDir()
	if _, err := Accept(Request{Args: []string{"excerpt", "big.txt"}, Cwd: sc.Worktree}, sc, tmp); !errors.Is(err, ErrRefused) {
		t.Errorf("an oversized excerpt file was accepted (%v)", err)
	}
	if left, _ := os.ReadDir(tmp); len(left) != 0 {
		t.Errorf("the refused copy was left behind: %v", left)
	}
	put(t, filepath.Join(sc.Worktree, "fits.txt"), strings.Repeat("x", MaxOutput))
	if _, err := Accept(Request{Args: []string{"excerpt", "fits.txt"}, Cwd: sc.Worktree}, sc, tmp); err != nil {
		t.Errorf("an excerpt file at the limit was refused: %v", err)
	}
}

// A FIFO the session plants where the broker reads is refused at once,
// never waited on for a writer that does not come.
func TestAPlantedFIFOIsRefusedNotWaitedOn(t *testing.T) {
	sc := scope(t)
	if err := syscall.Mkfifo(filepath.Join(sc.Worktree, "pipe"), 0o600); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() {
		_, err := Accept(Request{Args: []string{"write", "--excerpt-file", "pipe"}, Cwd: sc.Worktree}, sc, t.TempDir())
		done <- err
	}()
	// A broker that waited on the FIFO runs into the test's own time limit.
	if err := <-done; !errors.Is(err, ErrRefused) {
		t.Errorf("a FIFO excerpt file was accepted (%v)", err)
	}
}

// The broker reads with the user's own access, so a file the session names
// for it to read is read only inside the session's worktree or scratch, and
// through a copy the session cannot swap after the check.
func TestAnExcerptFileIsCopiedFromInsideTheSession(t *testing.T) {
	sc := scope(t)
	for _, link := range []string{"link.txt", "-x"} {
		if err := os.Symlink(filepath.Join(home(sc), ".config", "gh", "hosts.yml"), filepath.Join(sc.Worktree, link)); err != nil {
			t.Fatal(err)
		}
	}
	for _, args := range [][]string{
		{"excerpt", "-x"},
		{"write", "--excerpt-file", filepath.Join(home(sc), ".config", "gh", "hosts.yml")},
		{"write", "--excerpt-file", "link.txt"},
		{"write", "--excerpt-file", "../home/.config/gh/hosts.yml"},
		{"excerpt", filepath.Join(home(sc), ".config", "gh", "hosts.yml")},
	} {
		_, err := accept(t, Request{Args: args, Cwd: sc.Worktree}, sc)
		if !errors.Is(err, ErrRefused) {
			t.Errorf("%q: accepted (%v)", args, err)
		} else if !strings.Contains(err.Error(), "the file "+args[len(args)-1]+":") {
			t.Errorf("%q: the refusal does not name the file: %v", args, err)
		}
	}
	tmp := t.TempDir()
	c, err := Accept(Request{Args: []string{"write", "--excerpt-file", "out.txt"}, Cwd: sc.Worktree}, sc, tmp)
	if err != nil {
		t.Fatal(err)
	}
	copied := c.Args[4]
	if !strings.HasPrefix(copied, tmp) {
		t.Fatalf("the excerpt file was passed as %s, not a copy", copied)
	}
	if b, err := os.ReadFile(copied); err != nil || string(b) != "test output" {
		t.Errorf("the copy holds %q (%v)", b, err)
	}
	c, err = Accept(Request{Args: []string{"excerpt", filepath.Join(sc.Worktree, "out.txt")}, Cwd: sc.Worktree}, sc, t.TempDir())
	if err != nil || strings.HasPrefix(c.Args[1], sc.Worktree) {
		t.Errorf("excerpt's operand was passed as %v (%v)", c.Args, err)
	}
}

// One request through the spool and back.
func TestARequestRoundTrips(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	var seen []Call
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}}, func(_ context.Context, c Call) Response {
			seen = append(seen, c)
			return Response{Stdout: []byte("000002\n"), Stderr: []byte("note\n"), Code: 0}
		})
	}()
	res, err := Send(t.Context(), turning{}, spool, Request{Args: []string{"new-run"}, Cwd: sc.Worktree}, time.Millisecond, 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if string(res.Stdout) != "000002\n" || string(res.Stderr) != "note\n" || res.Code != 0 {
		t.Errorf("the response %+v", res)
	}
	res, err = Send(t.Context(), turning{}, spool, Request{Args: []string{"status"}, Cwd: sc.Worktree}, time.Millisecond, 5*time.Second)
	if err != nil || res.Code != ExitRefused || !strings.Contains(string(res.Stderr), "refused") {
		t.Errorf("a refused request came back %+v (%v)", res, err)
	}
	cancel()
	if err := <-served; err != nil && !errors.Is(err, context.Canceled) {
		t.Errorf("Serve: %v", err)
	}
	if len(seen) != 1 {
		t.Errorf("ran %d calls, want the accepted one", len(seen))
	}
	if left, _ := os.ReadDir(spool); len(left) != 0 {
		t.Errorf("the spool holds %v after both answers were read", left)
	}
}

// An answer the broker cannot leave costs that request alone: it is
// reported, and the broker goes on serving the next.
func TestAFailedAnswerDoesNotStopTheBroker(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	stuck := strings.Repeat("e", 32)
	if err := os.MkdirAll(filepath.Join(spool, stuck+".res", "held"), 0o700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	warned := make(chan error, 1)
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Warn: func(err error) {
			select {
			case warned <- err:
			default:
			}
		}}, func(context.Context, Call) Response { return Response{} })
	}()
	valid := pending(t, sc)
	request(t, spool, stuck, valid)
	request(t, spool, strings.Repeat("f", 32), valid)
	answered(t, filepath.Join(spool, strings.Repeat("f", 32)+".res"))
	cancel()
	if err := <-served; !errors.Is(err, context.Canceled) {
		t.Errorf("Serve ended with %v, want only the cancel", err)
	}
	select {
	case err := <-warned:
		if !strings.Contains(err.Error(), stuck) {
			t.Errorf("the warning does not name the request: %v", err)
		}
	default:
		t.Error("the failed answer was not reported")
	}
}

// A request whose call stopped waiting, or that names no deadline, is not
// run: the call may already have been made again.
func TestARequestPastItsDeadlineIsNotRun(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	ran := make(chan Call, 3)
	serving(t, spool, sc, Serving{Poll: time.Millisecond, Clock: turning{}}, func(_ context.Context, c Call) Response {
		ran <- c
		return Response{}
	})
	past, err := json.Marshal(Request{Args: []string{"new-run"}, Cwd: sc.Worktree, Deadline: start.Add(-time.Second)})
	if err != nil {
		t.Fatal(err)
	}
	for id, body := range map[string]string{
		strings.Repeat("1", 32): string(past),
		strings.Repeat("2", 32): `{"args":["new-run"],"cwd":"` + sc.Worktree + `"}`,
	} {
		request(t, spool, id, body)
		answered(t, filepath.Join(spool, id+".res"))
		b, err := os.ReadFile(filepath.Join(spool, id+".res"))
		var res Response
		if err == nil {
			err = json.Unmarshal(b, &res)
		}
		if err != nil || res.Code != ExitRefused {
			t.Errorf("request %s came back %+v (%v)", id, res, err)
		}
	}
	select {
	case c := <-ran:
		t.Errorf("ran %+v", c)
	default:
	}
}

// With no broker serving the spool a request fails at its limit.
func TestARequestNobodyServesFails(t *testing.T) {
	spool := t.TempDir()
	_, err := Send(t.Context(), newStepping(), spool, Request{Args: []string{"list"}}, time.Millisecond, 20*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "no record broker answered") {
		t.Errorf("err = %v", err)
	}
}

// The broker holds the spool it opened: a request that is a link is not
// read, and a spool swapped for a link after the start leads nowhere else.
func TestTheSpoolIsHeldAgainstLinks(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	outside := filepath.Join(home(sc), "outside")
	for _, d := range []string{spool, outside} {
		if err := os.Mkdir(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	id := strings.Repeat("a", 32)
	if err := os.Symlink(filepath.Join(home(sc), ".config", "gh", "hosts.yml"), filepath.Join(spool, id+".req")); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	served := make(chan error, 1)
	ran := 0
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}}, func(context.Context, Call) Response {
			ran++
			return Response{}
		})
	}()
	// A plain request beside the link is answered, so the broker has scanned
	// the spool by the time the link is checked.
	valid := pending(t, sc)
	request(t, spool, strings.Repeat("c", 32), valid)
	answered(t, filepath.Join(spool, strings.Repeat("c", 32)+".res"))
	if _, err := os.Lstat(filepath.Join(spool, id+".res")); err == nil {
		t.Error("a linked request was answered")
	}
	// The session swaps the spool for a link to a directory outside it.
	if err := os.Rename(spool, spool+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, spool); err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(outside, strings.Repeat("b", 32)+".req"), valid)
	// The held spool still answers, so a scan ran after the swap.
	request(t, spool+".old", strings.Repeat("d", 32), valid)
	answered(t, filepath.Join(spool+".old", strings.Repeat("d", 32)+".res"))
	cancel()
	if err := <-served; err != nil && !errors.Is(err, context.Canceled) {
		t.Errorf("Serve: %v", err)
	}
	if ran != 2 {
		t.Errorf("ran %d requests, want the two in the held spool", ran)
	}
	if left, _ := os.ReadDir(outside); len(left) != 1 {
		t.Errorf("the directory outside holds %v", left)
	}
}

// An idle broker looks for requests less and less often, up to its idle
// wait, and at once again after it finds one.
func TestAnIdleBrokerBacksOff(t *testing.T) {
	sv := Serving{Poll: 20 * time.Millisecond, Idle: time.Second}
	wait := sv.Poll
	var seen []time.Duration
	for range 8 {
		wait = sv.next(wait, false)
		seen = append(seen, wait)
	}
	ms := time.Millisecond
	want := []time.Duration{40 * ms, 80 * ms, 160 * ms, 320 * ms, 640 * ms, time.Second, time.Second, time.Second}
	if !slices.Equal(seen, want) {
		t.Fatalf("idle waits %v, want %v", seen, want)
	}
	if got := sv.next(wait, true); got != sv.Poll {
		t.Errorf("after a request the wait is %v, want %v", got, sv.Poll)
	}
	if got := (Serving{Poll: time.Millisecond, Clock: turning{}}).next(time.Millisecond, false); got != time.Millisecond {
		t.Errorf("with no idle wait the wait grew to %v", got)
	}
}

// A call that stops waiting leaves no request behind for the broker to run
// after a retry.
func TestACancelledCallTakesItsRequestBack(t *testing.T) {
	spool := t.TempDir()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := Send(ctx, turning{}, spool, Request{Args: []string{"list"}}, time.Millisecond, time.Hour); !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v", err)
	}
	if left, _ := os.ReadDir(spool); len(left) != 0 {
		t.Errorf("the spool holds %v after the call stopped waiting", left)
	}
}

// Each call runs under its request's deadline, so a stalled body holds the
// broker no longer than its caller waits.
func TestACallRunsUnderItsRequestsDeadline(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	clk := clock.NewFake(start)
	b, err := json.Marshal(Request{Args: []string{"list"}, Cwd: sc.Worktree, Deadline: start.Add(time.Hour)})
	if err != nil {
		t.Fatal(err)
	}
	// The request is in place before the broker's first scan, which runs
	// before any wait on the fake clock.
	request(t, spool, strings.Repeat("9", 32), string(b))
	started, ended := make(chan struct{}), make(chan struct{})
	serving(t, spool, sc, Serving{Poll: time.Millisecond, Clock: clk}, func(c context.Context, _ Call) Response {
		close(started)
		<-c.Done()
		close(ended)
		return Response{}
	})
	<-started
	clk.Advance(time.Hour - time.Minute)
	for range 1000 {
		runtime.Gosched()
	}
	select {
	case <-ended:
		t.Fatal("the call ended before its request's deadline")
	default:
	}
	clk.Advance(2 * time.Minute)
	<-ended
}

// The ready mark is made new in the held spool: a link the session planted
// under its name fails the start and is never followed.
func TestTheReadyMarkFollowsNoLink(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	// The held spool already refuses a link out of it; one that stays inside
	// is followed unless the mark refuses links itself.
	target := filepath.Join(spool, "planted")
	if err := os.Symlink("planted", filepath.Join(spool, ".ready")); err != nil {
		t.Fatal(err)
	}
	none := func(context.Context, Call) Response { return Response{} }
	if err := Serve(t.Context(), spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Ready: ".ready"}, none); err == nil {
		t.Error("a broker started over a planted ready link")
	}
	if _, err := os.Lstat(target); err == nil {
		t.Error("the ready mark was written through the planted link")
	}
	if err := os.Remove(filepath.Join(spool, ".ready")); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Ready: ".ready"}, none)
	}()
	for {
		if fi, err := os.Lstat(filepath.Join(spool, ".ready")); err == nil {
			if !fi.Mode().IsRegular() {
				t.Errorf("the ready mark is %v, not a regular file", fi.Mode())
			}
			break
		}
		runtime.Gosched()
	}
	cancel()
	if err := <-served; !errors.Is(err, context.Canceled) {
		t.Errorf("Serve ended with %v, want only the cancel", err)
	}
}

// A request's deadline is the session's to write, so a far-future one holds
// the broker no longer than its own limit.
func TestAFarFutureDeadlineIsHeldToTheBrokersLimit(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	clk := clock.NewFake(start)
	b, err := json.Marshal(Request{Args: []string{"list"}, Cwd: sc.Worktree, Deadline: start.AddDate(100, 0, 0)})
	if err != nil {
		t.Fatal(err)
	}
	request(t, spool, strings.Repeat("6", 32), string(b))
	started, ended := make(chan struct{}), make(chan struct{})
	serving(t, spool, sc, Serving{Poll: time.Millisecond, Clock: clk, Limit: time.Hour}, func(c context.Context, _ Call) Response {
		close(started)
		<-c.Done()
		close(ended)
		return Response{}
	})
	<-started
	clk.Advance(time.Hour - time.Minute)
	for range 1000 {
		runtime.Gosched()
	}
	select {
	case <-ended:
		t.Fatal("the call ended before the broker's limit")
	default:
	}
	clk.Advance(2 * time.Minute)
	<-ended
}

// A spool the session makes unreadable is reported and looked at again, so
// the session cannot end its own broker that way.
func TestAnUnreadableSpoolDoesNotStopTheBroker(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	var mu sync.Mutex
	var warnings []string
	said := func() []string {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(warnings)
	}
	// until waits for the warnings to number n.
	until := func(n int) {
		for len(said()) < n {
			runtime.Gosched()
		}
	}
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Warn: func(err error) {
			mu.Lock()
			defer mu.Unlock()
			warnings = append(warnings, err.Error())
		}}, func(context.Context, Call) Response { return Response{} })
	}()
	request(t, spool, strings.Repeat("7", 32), pending(t, sc))
	answered(t, filepath.Join(spool, strings.Repeat("7", 32)+".res"))
	if err := os.Chmod(spool, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(spool, 0o700) })
	until(1)
	// The broker keeps scanning the unreadable spool; the same failure is
	// said once.
	for range 10000 {
		runtime.Gosched()
	}
	select {
	case err := <-served:
		t.Fatalf("Serve ended with %v", err)
	default:
	}
	if got := said(); len(got) != 1 || !strings.Contains(got[0], "spool cannot be read") {
		t.Errorf("the unreadable spool was reported as %q, want one warning", got)
	}
	if err := os.Chmod(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	request(t, spool, strings.Repeat("8", 32), pending(t, sc))
	answered(t, filepath.Join(spool, strings.Repeat("8", 32)+".res"))
	until(2)
	if got := said(); len(got) != 2 || got[1] != "the spool can be read again" {
		t.Errorf("the recovery was reported as %q", got)
	}
	cancel()
	if err := <-served; !errors.Is(err, context.Canceled) {
		t.Errorf("Serve ended with %v, want only the cancel", err)
	}
}

// A spool the session can list but the broker cannot write leaves its
// request untaken: it is not run until it can be taken, then run once, and
// the trouble is said once.
func TestARequestThatCannotBeTakenRunsOnceItCan(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	id := strings.Repeat("9", 32)
	request(t, spool, id, pending(t, sc))
	if err := os.Chmod(spool, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(spool, 0o700) })
	ctx, cancel := context.WithCancel(t.Context())
	var mu sync.Mutex
	var warnings []string
	runs := 0
	said := func() ([]string, int) {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(warnings), runs
	}
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Warn: func(err error) {
			mu.Lock()
			defer mu.Unlock()
			warnings = append(warnings, err.Error())
		}}, func(context.Context, Call) Response {
			mu.Lock()
			defer mu.Unlock()
			runs++
			return Response{}
		})
	}()
	for got, _ := said(); len(got) < 1; got, _ = said() {
		runtime.Gosched()
	}
	for range 10000 {
		runtime.Gosched()
	}
	if got, n := said(); len(got) != 1 || !strings.Contains(got[0], "cannot be taken") || n != 0 {
		t.Errorf("an untakeable request ran %d times and was reported as %q, want no run and one warning", n, got)
	}
	if err := os.Chmod(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	answered(t, filepath.Join(spool, id+".res"))
	for got, _ := said(); len(got) < 2; got, _ = said() {
		runtime.Gosched()
	}
	if got, n := said(); len(got) != 2 || got[1] != "requests can be taken and answered again" || n != 1 {
		t.Errorf("once takeable the request ran %d times and was reported as %q, want one run and the recovery", n, got)
	}
	cancel()
	if err := <-served; !errors.Is(err, context.Canceled) {
		t.Errorf("Serve ended with %v, want only the cancel", err)
	}
}

// warned serves spool with run until the test ends and returns what the
// broker has warned so far.
func warned(t *testing.T, spool string, sc Scope, run func(context.Context, Call) Response) func() []string {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	var mu sync.Mutex
	var warnings []string
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, spool, sc, t.TempDir(), Serving{Poll: time.Millisecond, Clock: turning{}, Warn: func(err error) {
			mu.Lock()
			defer mu.Unlock()
			warnings = append(warnings, err.Error())
		}}, run)
	}()
	t.Cleanup(func() {
		cancel()
		if err := <-served; !errors.Is(err, context.Canceled) {
			t.Errorf("Serve ended with %v, want only the cancel", err)
		}
	})
	return func() []string {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(warnings)
	}
}

// An answer the broker could not leave is said once, and the empty scans
// after it do not say the trouble has ended: only an answer left does.
func TestAFailedAnswerIsNotFollowedByAFalseRecovery(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	stuckID, nextID := strings.Repeat("a", 32), strings.Repeat("b", 32)
	// A full directory where the answer goes cannot be replaced by it.
	if err := os.Mkdir(filepath.Join(spool, stuckID+".res"), 0o700); err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(spool, stuckID+".res", "held"), "")
	request(t, spool, stuckID, pending(t, sc))
	said := warned(t, spool, sc, func(context.Context, Call) Response { return Response{} })
	for len(said()) < 1 {
		runtime.Gosched()
	}
	for range 10000 {
		runtime.Gosched()
	}
	if got := said(); len(got) != 1 || !strings.Contains(got[0], "cannot be taken or answered") {
		t.Errorf("the lost answer was reported as %q, want one warning and no recovery", got)
	}
	request(t, spool, nextID, pending(t, sc))
	answered(t, filepath.Join(spool, nextID+".res"))
	for len(said()) < 2 {
		runtime.Gosched()
	}
	if got := said(); len(got) != 2 || got[1] != "requests can be taken and answered again" {
		t.Errorf("an answer left was reported as %q, want the recovery", got)
	}
}

// A request taken and run whose answer has nowhere to go is said, even
// though the error names a missing file, as a withdrawn request's does.
func TestAnAnswerLostToARemovedSpoolIsSaid(t *testing.T) {
	sc := scope(t)
	spool := filepath.Join(sc.Scratch, "records")
	if err := os.Mkdir(spool, 0o700); err != nil {
		t.Fatal(err)
	}
	request(t, spool, strings.Repeat("c", 32), pending(t, sc))
	said := warned(t, spool, sc, func(context.Context, Call) Response {
		if err := os.RemoveAll(spool); err != nil {
			t.Error(err)
		}
		return Response{}
	})
	for len(said()) < 1 {
		runtime.Gosched()
	}
	if got := said(); !strings.Contains(got[0], "cannot be taken or answered") {
		t.Errorf("the lost answer was reported as %q", got)
	}
}
