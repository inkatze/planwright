package panel

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

var epoch = time.Date(2026, 12, 25, 14, 5, 0, 0, time.UTC)

const head = "@c000000000000000000000000000000000000000"

// TestMain keeps the caller's homes out of the tests: a non-release build
// refuses a store under any of them.
func TestMain(m *testing.M) {
	home, err := os.MkdirTemp("", "panel-home-")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Setenv("HOME", home)
	for _, v := range []string{"CLAUDE_CONFIG_DIR", "CLAUDE_DIR", "CLAUDE_PLUGIN_DATA", "PLANWRIGHT_CORE_HOME"} {
		os.Unsetenv(v)
	}
	code := m.Run()
	os.RemoveAll(home)
	os.Exit(code)
}

// unjoined stands in for the records ReadPanel does not read.
type unjoined struct {
	titles    map[string]string
	readyLost bool
	err       error
}

func (u unjoined) Titles(context.Context, string) (map[string]string, error) { return u.titles, u.err }
func (u unjoined) ReadyKept() bool                                           { return !u.readyLost }

// host is a process table of pids by start time.
type host map[int]string

func (h host) Read(pid int) (proc.Info, error) {
	start, runs := h[pid]
	if !runs {
		return proc.Info{}, proc.ErrGone
	}
	return proc.Info{PID: pid, Start: start}, nil
}

type fixture struct {
	*store.Store
	t    *testing.T
	clk  *clock.Fake
	dir  string
	host host
}

func (f *fixture) turn(slice, version, state string) {
	f.t.Helper()
	f.must(f.UpdateSwitch(f.t.Context(), slice, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: state, Version: version}, nil
	}))
}

// newFixture is a store whose session path, question records and step machine
// decide.
func newFixture(t *testing.T) *fixture {
	t.Helper()
	f := &fixture{t: t, clk: clock.NewFake(epoch), dir: filepath.Join(t.TempDir(), "core"), host: host{}}
	s, err := store.Open(t.Context(), store.Options{Dir: f.dir, BusyTimeout: time.Second, Snapshots: 1, Clock: f.clk})
	if err != nil {
		t.Fatal(err)
	}
	f.Store = s
	t.Cleanup(func() { s.Close() })
	f.turn(sessions.Slice.Name, "code "+sessions.Code, store.SwitchOn)
	f.turn(records.Slice.Name, "code "+records.Code, store.SwitchOn)
	f.turn(steps.Slice.Name, "code "+steps.Code, store.SwitchOn)
	return f
}

func (f *fixture) must(err error) {
	f.t.Helper()
	if err != nil {
		f.t.Fatal(err)
	}
}

// worker is a launched worker whose process runs.
func (f *fixture) worker(id, unit string) {
	f.t.Helper()
	f.register(store.Session{ID: id, Program: "alpha", Unit: unit, Branch: "planwright/flight/" + id, Worktree: "/work/" + id}, "")
}

func (f *fixture) register(s store.Session, scope string) {
	f.t.Helper()
	f.clk.Advance(time.Second)
	s.Type = call.HeadlessWorker
	pid := 100 + len(f.host)
	f.host[pid] = "start"
	f.must(f.Register(f.t.Context(), s, store.Launch{}, store.Registration{Scope: scope},
		&store.Process{PID: pid, Start: "start", PGID: pid, Root: "/plugin/1"}))
}

// dies ends a worker's process, its row left as it is.
func (f *fixture) dies(id string) {
	f.t.Helper()
	ps, err := f.Processes(f.t.Context(), store.ProcessQuery{Session: id})
	f.must(err)
	for _, p := range ps {
		f.host[p.PID] = "another"
	}
}

// runs records a running process for a session.
func (f *fixture) runs(id string) {
	f.t.Helper()
	pid := 100 + len(f.host)
	f.host[pid] = "start"
	_, err := f.RecordProcess(f.t.Context(), store.Process{Session: id, Kind: store.ProcessSession, PID: pid, Start: "start", PGID: pid, Root: "/plugin/1"})
	f.must(err)
}

func (f *fixture) at(id, point string, run ...store.StepState) {
	f.t.Helper()
	f.clk.Advance(time.Minute)
	f.must(f.OpenStepRun(f.t.Context(), store.StepUnit{Worktree: "/work/" + id, Branch: "planwright/flight/" + id, Kind: "flight"}, "run", store.StepLive))
	f.must(f.UpdateStepRun(f.t.Context(), "/work/"+id, "run", func(r *store.StepRun) error {
		r.Points = []store.StepPoint{{Point: point, State: "resolved", Resolved: f.clk.Now(), Steps: run}}
		return nil
	}))
}

func step(id, state string) store.StepState {
	return store.StepState{Step: id, Kind: "skill", Posture: "halt", State: state}
}

func (f *fixture) record(id string, kind store.Kind, owner, body, refers string) {
	f.t.Helper()
	f.clk.Advance(time.Second)
	_, err := f.Record(f.t.Context(), id, kind, owner, "", "alpha", body, refers)
	f.must(err)
}

func (f *fixture) raise(id string, kind store.Kind, source, body string) {
	f.t.Helper()
	f.clk.Advance(time.Second)
	_, err := f.Raise(f.t.Context(), store.Routing{}, id, kind, source, body)
	f.must(err)
}

func (f *fixture) lines(u Unjoined) []string {
	f.t.Helper()
	f.clk.Set(epoch)
	rows, err := (&Lines{Dir: f.dir, Wait: time.Second, Clock: f.clk, Zone: time.UTC, Host: f.host, Unjoined: u}).Read(f.t.Context(), "alpha")
	f.must(err)
	var out []string
	for _, r := range rows {
		text, found := strings.CutSuffix(r.Text, " · read 25 Dec 14:05")
		if !found {
			f.t.Errorf("a line has no time it was read: %q", r.Text)
		}
		kind := string(r.Kind)
		if r.Of != "" {
			kind += " " + string(r.Of)
		}
		out = append(out, kind+"|"+text+"|"+r.Ref)
	}
	return out
}

func equal(t *testing.T, got []string, want ...string) {
	t.Helper()
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("got\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func grouped(h host, workers []store.PanelWorker, titles map[string]string) []*unit {
	return speaker{}.units(h, unitKeys(workers, nil), workers, titles)
}

func TestOneLinePerOpenUnitSaysItsTitleAndStep(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:13.3")
	f.at("one", "convergence", step("self-review", "ended"), step("deep-review", "begun"), step("polish", "resolved"))
	f.worker("one-reviewer", "alpha:13.3")
	f.worker("two", "beta-spec:2")
	f.at("two", "pre-pr", step("polish", "ended"), step("write-body", "resolved"))
	equal(t, f.lines(unjoined{titles: map[string]string{"one": "Show the panel's lines"}}),
		"unit|Show the panel's lines: reviewing the work, at the step deep review|",
		"unit|A task of the beta-spec spec: getting the pull request ready, next the step write body|")
}

func TestAUnitWithNoRecordIsUnknownAndNeverIdle(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "")
	got := f.lines(unjoined{titles: map[string]string{"one": "Add the widget"}})
	equal(t, got, "unit|Add the widget: what it is doing is unknown|")
	if strings.Contains(strings.ToLower(strings.Join(got, "")), "idle") {
		t.Error("a unit with no record reads as idle")
	}
}

func TestWhatIsNotRecordedIsSaidToBeUnknown(t *testing.T) {
	t.Parallel()
	all := []string{"unknown waiting|" + promptsUnkept + "|", "unknown waiting|" + questionsUnkept + "|", "unknown ready|" + readyUnkept + "|", "unknown unit|" + sessionsUnkept + "|"}
	for name, c := range map[string]struct {
		change func(*fixture)
		u      Unjoined
		want   []string
	}{
		"everything kept": {func(*fixture) {}, unjoined{}, nil},
		"nothing kept": {func(f *fixture) {
			f.turn(sessions.Slice.Name, "", store.SwitchOff)
			f.turn(records.Slice.Name, "", store.SwitchOff)
		}, None{}, all},
		"for one program": {func(f *fixture) { f.turn(sessions.Slice.Name, "code "+sessions.Code, store.SwitchProgram) }, unjoined{}, []string{all[0], all[3]}},
		"sessions, once":  {func(f *fixture) { f.turn(sessions.Slice.Name, "code another", store.SwitchOn) }, unjoined{}, []string{all[0], all[3]}},
		"questions, once": {func(f *fixture) { f.turn(records.Slice.Name, "code another", store.SwitchOn) }, unjoined{}, all[1:2]},
		"no readiness":    {func(*fixture) {}, unjoined{readyLost: true}, all[2:3]},
		"a worker in a trial": {func(f *fixture) {
			f.turn(sessions.Slice.Name, "", store.SwitchOff)
			f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "alpha"}))
		}, unjoined{}, []string{all[0], all[3]}},
		"a worker from a trial": {func(f *fixture) {
			f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "alpha"}))
		}, unjoined{}, []string{all[0], all[3]}},
		"a trial of no known program": {func(f *fixture) {
			f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w"}))
		}, unjoined{}, []string{all[0], all[3]}},
		"another program's trial": {func(f *fixture) {
			f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "beta"}))
		}, unjoined{}, nil},
		"a worker the scripts run": {func(f *fixture) {
			f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "alpha", Live: true}))
		}, unjoined{},
			[]string{all[0], "unit|A piece of work: what it is doing is unknown|"}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newFixture(t)
			c.change(f)
			equal(t, f.lines(c.u), c.want...)
		})
	}
}

func TestAWorkerOfNoKnownProgramIsShown(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.register(store.Session{ID: "w"}, "flight:docs")
	equal(t, f.lines(unjoined{}), "unit|A one-off change (its program is unknown): what it is doing is unknown|")
	equal(t, f.lines(unjoined{titles: map[string]string{"w": "Move the docs"}}), "unit|Move the docs (its program is unknown): what it is doing is unknown|")
	f.register(store.Session{ID: "placed", Program: "alpha"}, "flight:docs")
	f.register(store.Session{ID: "late"}, "flight:docs")
	equal(t, f.lines(unjoined{}), "unit|A one-off change: what it is doing is unknown|")
}

func TestAnEndedWorkerIsNotAtItsLastStep(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.dies("one")
	ended := "unit|A task of the alpha spec: it has ended, and is not marked as done|"
	equal(t, f.lines(unjoined{}), ended)
	f.worker("next", "alpha:1")
	equal(t, f.lines(unjoined{}), "unit|A task of the alpha spec: what it is doing is unknown|")
	f.at("next", "pre-pr")
	equal(t, f.lines(unjoined{}), "unit|A task of the alpha spec: getting the pull request ready|")
	f.dies("next")
	equal(t, f.lines(unjoined{}), ended)
}

func TestAPointAStepOfWhichStoppedItIsNotSaidToGoOn(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "ended"), step("more", "resolved"))
	ends := func(outcome, posture string) {
		t.Helper()
		f.must(f.UpdateStepRun(t.Context(), "/work/one", "run", func(r *store.StepRun) error {
			r.Points[0].Steps[0].Posture = posture
			n := len(r.Records) + 1
			r.Records = append(r.Records, store.StepRecord{Seq: n, Name: strconv.Itoa(n), Point: "convergence", Step: "polish", Outcome: outcome, Body: []byte("x")})
			return nil
		}))
	}
	start := "unit|A task of the alpha spec: "
	for _, c := range []struct{ outcome, posture, want string }{
		{steps.OutcomeFailed, steps.PostureHalt, "stopped while reviewing the work, at the step polish|"},
		{steps.OutcomeFailed, "continue", "reviewing the work, next the step more|"},
		{steps.OutcomeHalted, steps.PostureHalt, "stopped while reviewing the work, at the step polish|"},
		{steps.OutcomePassed, steps.PostureHalt, "reviewing the work, next the step more|"},
	} {
		ends(c.outcome, c.posture)
		equal(t, f.lines(unjoined{}), start+c.want)
	}
}

func TestARunFromBeforeARegistrationIsNotTheSessionsOwn(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	mirror := func(scope string) {
		t.Helper()
		f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "one", OwnerRole: "alpha", Live: true, Scope: scope}))
	}
	mirror("alpha:1")
	f.must(f.PlaceWorker(t.Context(), "one", store.Place{Worktree: "/work/one", Branch: "planwright/flight/one"}))
	f.at("one", "convergence", step("polish", "begun"))
	last := func() string { rows := f.lines(unjoined{}); return rows[len(rows)-1] }
	equal(t, []string{last()}, "unit|A task of the alpha spec: reviewing the work, at the step polish; whether it still runs is unknown|")
	f.clk.Set(epoch.Add(time.Hour))
	mirror("alpha:2")
	equal(t, []string{last()}, "unit|A task of the alpha spec: what it is doing is unknown|")
}

func TestARunTwoSessionsCouldHaveOpenedIsAsSureAsBoth(t *testing.T) {
	t.Parallel()
	in := func(f *fixture, id, scope string) {
		f.register(store.Session{ID: id, Program: "alpha", Branch: "planwright/flight/one", Worktree: "/work/one"}, scope)
	}
	const (
		first   = "unit|A task of the alpha spec: "
		second  = "unit|A task of the beta spec: "
		at      = "reviewing the work, at the step polish"
		unknown = "what it is doing is unknown|"
	)
	for name, c := range map[string]struct {
		do   func(*fixture)
		want []string
	}{
		"of two units": {func(f *fixture) {
			in(f, "one", "alpha:1")
			in(f, "two", "beta:1")
			f.at("one", "convergence", step("polish", "begun"))
		},
			[]string{first + unknown, second + unknown}},
		"the other came later": {func(f *fixture) {
			in(f, "one", "alpha:1")
			f.at("one", "convergence", step("polish", "begun"))
			in(f, "two", "beta:1")
		},
			[]string{first + at + "|", second + unknown}},
		"the other had ended": {func(f *fixture) {
			in(f, "two", "beta:1")
			in(f, "one", "alpha:1")
			f.must(f.Retire(t.Context(), "two"))
			f.at("one", "convergence", step("polish", "begun"))
		}, []string{first + at + "|"}},
		"the other ended since": {func(f *fixture) {
			in(f, "one", "alpha:1")
			in(f, "two", "beta:1")
			f.at("one", "convergence", step("polish", "begun"))
			f.clk.Advance(time.Minute)
			f.must(f.Retire(t.Context(), "two"))
		}, []string{first + unknown}},
		"of one unit": {func(f *fixture) {
			in(f, "one", "alpha:1")
			in(f, "two", "alpha:1")
			f.at("one", "convergence", step("polish", "begun"))
		},
			[]string{first + at + "|"}},
		"of one unit, one ended": {func(f *fixture) {
			in(f, "one", "alpha:1")
			in(f, "two", "alpha:1")
			f.at("one", "convergence", step("polish", "begun"))
			f.dies("one")
		}, []string{first + at + "; whether it still runs is unknown|"}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newFixture(t)
			c.do(f)
			equal(t, f.lines(unjoined{}), c.want...)
		})
	}
}

func TestAWorkerMarkedDoneIsShownWhileItsRunGoesOn(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.worker("idle", "beta:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.must(f.Complete(t.Context(), "one"))
	f.must(f.Complete(t.Context(), "idle"))
	going := "unit|A task of the alpha spec: marked as done, yet its last record says reviewing the work, at the step polish|"
	equal(t, f.lines(unjoined{}), going)
	f.must(f.UpdateStepRun(t.Context(), "/work/one", "run", func(r *store.StepRun) error {
		r.Points[0].State, r.Points[0].Steps[0].State = "completed", "ended"
		return nil
	}))
	equal(t, f.lines(unjoined{}))
}

func TestAWorkerMarkedDoneThatEndedHasNoLine(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.must(f.Complete(t.Context(), "one"))
	f.dies("one")
	equal(t, f.lines(unjoined{}))
}

func TestAStepIsShownOnlyWhileTheStepMachineDecides(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.turn(steps.Slice.Name, "", store.SwitchOff)
	equal(t, f.lines(unjoined{}), "unit|A task of the alpha spec: what it is doing is unknown|")
}

func TestAStepIsAsSureAsTheSessionItIsFrom(t *testing.T) {
	t.Parallel()
	points := []store.StepPoint{{Point: "convergence", State: "resolved"}}
	alive := []store.Process{{PID: 7, Start: "now", Kind: store.ProcessSession, State: store.ProcessRunning}}
	u := grouped(host{7: "now"}, []store.PanelWorker{
		{ID: "a", Unit: "alpha:1", Points: points},
		{ID: "b", Unit: "alpha:1", Processes: alive},
	}, nil)
	if len(u) != 1 || u[0].doing() != "reviewing the work; whether it still runs is unknown" {
		t.Errorf("a step of a session not known to run reads %+v", u)
	}
}

func TestWhetherAWorkersProcessRuns(t *testing.T) {
	t.Parallel()
	at := func(pid int, start, state string, when int64) store.Process {
		return store.Process{PID: pid, Start: start, Kind: store.ProcessSession, State: state, At: time.Unix(when, 0)}
	}
	h := host{7: "now"}
	for name, c := range map[string]struct {
		w    store.Worker
		want proc.State
	}{
		"none recorded":        {store.Worker{}, proc.Unclear},
		"runs":                 {store.Worker{Processes: []store.Process{at(7, "now", store.ProcessRunning, 1)}}, proc.Alive},
		"its pid reused":       {store.Worker{Processes: []store.Process{at(7, "before", store.ProcessRunning, 1)}}, proc.Exited},
		"recorded as ended":    {store.Worker{Processes: []store.Process{at(7, "now", store.ProcessEnded, 1)}}, proc.Exited},
		"relaunched":           {store.Worker{Processes: []store.Process{at(6, "x", store.ProcessEnded, 1), at(7, "now", store.ProcessRunning, 2)}}, proc.Alive},
		"registered later":     {store.Worker{Registered: time.Unix(5, 0), Processes: []store.Process{at(6, "x", store.ProcessEnded, 1)}}, proc.Unclear},
		"another pid named":    {store.Worker{Death: "process 9", Processes: []store.Process{at(6, "x", store.ProcessEnded, 1)}}, proc.Unclear},
		"only a loop recorded": {store.Worker{Processes: []store.Process{{PID: 7, Start: "now", Kind: store.ProcessLoop}}}, proc.Unclear},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if got := running(h, c.w); got != c.want {
				t.Errorf("got %s, want %s", got, c.want)
			}
		})
	}
}

func TestEachStateOfAPointIsSaidInPlainWords(t *testing.T) {
	t.Parallel()
	for _, c := range []struct {
		name   string
		points []store.StepPoint
		want   string
	}{
		{"begun", []store.StepPoint{{Point: "pre-ci", State: "resolved", Steps: []store.StepState{step("lint", "begun")}}}, "checking before the full tests, at the step lint"},
		{"all ended", []store.StepPoint{{Point: "pre-ci", State: "resolved", Steps: []store.StepState{step("lint", "ended")}}}, "checking before the full tests"},
		{"no steps", []store.StepPoint{{Point: "post-pr", State: "resolved"}}, "checking the open pull request"},
		{"completed", []store.StepPoint{{Point: "pre-implementation", State: "completed", Steps: []store.StepState{step("lint", "ended")}}}, "done getting ready to start"},
		{"halted", []store.StepPoint{{Point: "convergence", State: "halted", Steps: []store.StepState{step("polish", "ended"), step("more", "resolved")}}}, "stopped while reviewing the work"},
		{"the newest", []store.StepPoint{{Point: "pre-ci", State: "completed", Resolved: epoch}, {Point: "pre-pr", State: "resolved", Resolved: epoch.Add(time.Minute)}}, "getting the pull request ready"},
		{"a point of a later vocabulary", []store.StepPoint{{Point: "pre-moon", State: "resolved"}}, "what it is doing is unknown"},
		{"that point completed", []store.StepPoint{{Point: "pre-moon", State: "completed"}}, "what it is doing is unknown"},
		{"a step of that point", []store.StepPoint{{Point: "pre-moon", State: "resolved", Steps: []store.StepState{step("lint", "begun")}}}, "working, at the step lint"},
		{"resolved together, one begun", []store.StepPoint{{Point: "convergence", State: "resolved"}, {Point: "pre-ci", State: "resolved", Steps: []store.StepState{step("lint", "begun")}}, {Point: "pre-pr", State: "resolved"}},
			"checking before the full tests, at the step lint"},
		{"resolved together, one completed", []store.StepPoint{{Point: "convergence", State: "resolved", Steps: []store.StepState{step("polish", "resolved")}}, {Point: "pre-ci", State: "completed"}, {Point: "pre-pr", State: "resolved"}},
			"done checking before the full tests"},
		{"resolved together, one under way", []store.StepPoint{{Point: "convergence", State: "resolved", Steps: []store.StepState{step("polish", "ended"), step("more", "resolved")}}, {Point: "pre-ci", State: "completed"}},
			"reviewing the work, next the step more"},
		{"resolved together, none begun", []store.StepPoint{{Point: "convergence", State: "resolved"}, {Point: "pre-ci", State: "resolved"}}, "checking before the full tests"},
		{"an older one left begun", []store.StepPoint{{Point: "pre-ci", State: "resolved", Resolved: epoch, Steps: []store.StepState{step("lint", "begun")}}, {Point: "convergence", State: "resolved", Resolved: epoch.Add(time.Minute)}},
			"reviewing the work"},
		{"resolved together, one halted", []store.StepPoint{{Point: "convergence", State: "halted"}, {Point: "pre-ci", State: "completed"}, {Point: "pre-pr", State: "resolved"}}, "stopped while reviewing the work"},
		{"resolved together, all completed", []store.StepPoint{{Point: "post-pr", State: "completed"}, {Point: "pre-ci", State: "completed"}}, "done checking the open pull request"},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			if got := (&unit{state: proc.Alive, at: proc.Alive, points: c.points}).doing(); got != c.want {
				t.Errorf("got %q, want %q", got, c.want)
			}
			if got := (&unit{state: proc.Unclear, at: proc.Unclear, points: c.points}).doing(); got != c.want+"; whether it still runs is unknown" {
				t.Errorf("with its process unknown it reads %q", got)
			}
		})
	}
}

func TestEveryItemWaitingOnTheOperatorHasALine(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "")
	f.record("q", store.KindQuestion, store.Operator, "May the docs move?", "")
	f.record("f", store.KindFailure, store.Operator, "session 11111111-2222 died in /private/x", "")
	f.must(f.LaunchSession(t.Context(), store.Session{ID: "mc", Type: call.MissionControl, Program: "beta"}, store.Launch{}))
	f.runs("mc")
	f.record("r", store.KindQuestion, store.RoleOwner("beta"), "not the operator's", "")
	f.raise("ask", store.KindPrompt, "one", `{"request":{"tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which color?"},{"question":"Which size?"}]}}}`)
	f.raise("empty", store.KindPrompt, "one", `{"request":{"tool_name":"AskUserQuestion","input":{}}}`)
	f.raise("bash", store.KindPrompt, "one", `{"request":{"tool_name":"Bash","input":{"command":"rm -rf x","description":"Clear the old build"}}}`)
	f.raise("bare", store.KindPrompt, "one", `{"request":{"tool_name":"Bash","input":{"command":"rm -rf x"}}}`)
	f.raise("edit", store.KindPrompt, "one", `{"request":{"tool_name":"Edit","input":{}}}`)
	f.raise("other", store.KindPrompt, "one", `{"request":{"tool_name":"WebFetch","input":{}}}`)
	f.raise("odd", store.KindPrompt, "one", `not json`)
	f.clk.Advance(time.Second)
	_, err := f.Record(t.Context(), "broke", store.KindFailure, store.Operator, "one", "alpha", "died in /private/x", "")
	f.must(err)
	f.raise("done", store.KindResult, "one", "raw text")
	f.raise("died", store.KindResult, "one", "the worker's process ended (exit status 3) before its turn ended, with no result")
	f.raise("refused", store.KindResult, "one", "the turn ended with an error (error_during_execution): refused")
	got := f.lines(unjoined{titles: map[string]string{"one": "Add the widget"}})
	equal(t, got[:len(got)-1],
		"waiting|A question for you, from Add the widget: Which color?|",
		"waiting|A question for you, from Add the widget: Which size?|",
		"waiting|A question for you: May the docs move?|",
		"waiting|Something failed and needs a look|",
		"waiting|A question for you, from Add the widget, with no text that can be shown|",
		"waiting|Your yes is needed, for Add the widget to run a command: Clear the old build|",
		"waiting|Your yes is needed, for Add the widget to run a command|",
		"waiting|Your yes is needed, for Add the widget to change a file|",
		"waiting|Your yes is needed, for Add the widget to go on|",
		"waiting|Your yes is needed, for Add the widget to go on|",
		"waiting|Something failed and needs a look: Add the widget|",
		"waiting|A report for you to read, from Add the widget|",
		"waiting|Something stopped before it was done, and needs a look: Add the widget|",
		"waiting|Something stopped before it was done, and needs a look: Add the widget|")
}

// neverTheOperators are the kinds of inbox item that do not wait on the
// operator, and why. Every other kind has a line.
var neverTheOperators = map[store.Kind]string{
	store.KindMessage:    "a session's message reaches the operator only when they ask for it",
	store.KindAnswer:     "an answer is for the session that asked",
	store.KindEscalation: "the escalation hub's; the item it raises is pushed to the operator itself",
	store.KindThread:     "a copy for a session at work on the request; one the operator owns is pushed to them",
}

// kindsOf are the kinds of inbox item package store declares, read from its
// source so that one added there is held to a line too.
func kindsOf(t *testing.T) []store.Kind {
	t.Helper()
	files, err := filepath.Glob("../store/*.go")
	if err != nil {
		t.Fatal(err)
	}
	var kinds []store.Kind
	for _, file := range files {
		if strings.HasSuffix(file, "_test.go") {
			continue
		}
		parsed, err := parser.ParseFile(token.NewFileSet(), file, nil, parser.SkipObjectResolution)
		if err != nil {
			t.Fatal(err)
		}
		ast.Inspect(parsed, func(n ast.Node) bool {
			spec, is := n.(*ast.ValueSpec)
			if !is {
				return true
			}
			isKind := func(e ast.Expr) bool {
				id, named := e.(*ast.Ident)
				return named && id.Name == "Kind"
			}
			for _, v := range spec.Values {
				if c, called := v.(*ast.CallExpr); called && isKind(c.Fun) {
					v = c.Args[0]
				} else if !isKind(spec.Type) {
					continue
				}
				lit, is := v.(*ast.BasicLit)
				if !is {
					t.Fatalf("%s declares a kind that is no literal", file)
				}
				text, err := strconv.Unquote(lit.Value)
				if err != nil {
					t.Fatal(err)
				}
				kinds = append(kinds, store.Kind(text))
			}
			return true
		})
	}
	for _, k := range []store.Kind{store.KindPrompt, store.KindRequest} {
		if !slices.Contains(kinds, k) {
			t.Fatalf("the kinds read from the store's source are %q", kinds)
		}
	}
	return kinds
}

// REQ-C1.9: whatever kind of item the operator is left with has a line, pushed
// to them or not, save news of a request, which waits for its push. Only a
// prompt's asks for a yes.
func TestEveryKindOfItemTheOperatorCanOwnHasALine(t *testing.T) {
	t.Parallel()
	for _, kind := range kindsOf(t) {
		for _, pushed := range []sql.NullInt64{{}, {Int64: 1, Valid: true}} {
			t.Run(fmt.Sprintf("%s, pushed %t", kind, pushed.Valid), func(t *testing.T) {
				t.Parallel()
				f := newFixture(t)
				db, err := sql.Open("sqlite", filepath.Join(f.dir, "core.db"))
				f.must(err)
				defer db.Close()
				_, err = db.ExecContext(t.Context(), `INSERT INTO inbox_items (id,kind,program,source,owner,body,at,pushed,refers)
					VALUES ('it',?,'alpha','core',?,'{}',1,?,?)`, kind, store.Operator, pushed, "acme/widgets#7"+head)
				f.must(err)
				got := f.lines(unjoined{})
				why, never := neverTheOperators[kind]
				if kind == store.KindOutcome && !pushed.Valid {
					why, never = "a session is still to show it", true
				}
				if never {
					if len(got) != 0 {
						t.Errorf("%s, and has the lines %q", why, got)
					}
					return
				}
				if len(got) != 1 {
					t.Fatalf("the operator's item of kind %s has the lines %q", kind, got)
				}
				if strings.Contains(got[0], "Your yes is needed") != (kind == store.KindPrompt) {
					t.Errorf("an item of kind %s reads %q", kind, got[0])
				}
			})
		}
	}
}

// REQ-E1.19: the request items raised about one request share a line, and the
// repeated reminder of all that are overdue has its own.
func TestARequestThatWaitsHasOneLine(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	rt, l := store.Routing{Timer: 10 * time.Minute}, store.Ledger{Mode: store.LedgerLive, MaxChars: 600, PerMessage: 3, Overdue: 24 * time.Hour}
	f.must(f.RegisterSelf(t.Context(), store.Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}))
	f.runs("mc")
	for _, words := range []string{"Rename the widget.", "Drop the old page."} {
		_, err := f.Capture(t.Context(), rt, l, store.Arrival{Session: "mc", Sender: store.Operator, Kind: store.FromOperator, Words: words})
		f.must(err)
	}
	raise := func(after time.Duration) {
		t.Helper()
		f.clk.Advance(after)
		f.must(f.RaiseRequests(t.Context(), rt, l))
		_, err := f.Escalate(t.Context(), rt)
		f.must(err)
	}
	at := f.clk.Now()
	raise(l.Overdue)
	raise(rt.Timer)
	want := []string{
		"waiting|A request is still open and needs a look: req-1|",
		"waiting|A request is still open and needs a look: req-2|",
	}
	equal(t, f.lines(unjoined{}), want...)
	f.clk.Set(at.Add(l.Overdue))
	raise(l.Overdue)
	equal(t, f.lines(unjoined{}), append(want, "waiting|One or more requests are open past their time, and need a look|")...)
}

func TestAnItemIsTheOperatorsOnceItsHolderNoLongerRuns(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.must(f.LaunchSession(t.Context(), store.Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}, store.Launch{}))
	f.record("q", store.KindQuestion, store.RoleOwner("alpha"), "May the docs move?", "")
	f.record("f", store.KindFailure, store.RoleOwner("alpha"), "raw text", "")
	f.worker("one", "alpha:1")
	f.raise("ask", store.KindPrompt, "one", `{"request":{"tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which color?","header":"H","multiSelect":false,"options":[{"label":"Red","description":"d"},{"label":"Blue","description":"d"}]}]}}}`)
	f.raise("bash", store.KindPrompt, "one", `{"request":{"tool_name":"Bash","input":{}}}`)
	unit := "unit|A task of the alpha spec: what it is doing is unknown|"
	equal(t, f.lines(unjoined{}), "unknown waiting|Something waits with a session that is not known to run, so it may wait for you|", unit)
	f.runs("mc")
	equal(t, f.lines(unjoined{}), unit)
	f.dies("mc")
	equal(t, f.lines(unjoined{}),
		"waiting|A question for you, from A task of the alpha spec: Which color?|",
		"waiting|A question for you: May the docs move?|",
		"waiting|Something failed and needs a look|",
		"waiting|Your yes is needed, for A task of the alpha spec to run a command|", unit)
}

func TestAnItemFromASessionWithNoUnitCarriesNoName(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.must(f.LaunchSession(t.Context(), store.Session{ID: "tower-session", Type: "tower", Program: "alpha"}, store.Launch{}))
	f.raise("bash", store.KindPrompt, "tower-session", `{"request":{"tool_name":"Bash","input":{}}}`)
	f.raise("done", store.KindResult, "tower-session", "raw text")
	equal(t, f.lines(unjoined{}),
		"waiting|Your yes is needed, for a session to run a command|",
		"waiting|A report for you to read, from a session|")
}

func TestEachOpenQuestionHasOneLineThatReadsAsAQuestion(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	ask := func(id, text string) {
		q, err := json.Marshal(map[string]any{"question": text, "options": []map[string]string{{"label": "Yes"}, {"label": "No"}}})
		f.must(err)
		f.clk.Advance(time.Second)
		f.must(f.OpenAsk(t.Context(), store.Ask{ID: id, Session: "one", Question: q}))
	}
	ask("a", "Ready to merge: Fix login (#9 in acme/widgets)")
	ask("b", "Two\nlines?")
	ask("c", "\u2800")
	f.must(f.Register(t.Context(), store.Session{ID: "asker", Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{}, store.Registration{}, nil))
	f.clk.Advance(time.Second)
	f.must(f.OpenAsk(t.Context(), store.Ask{ID: "d", Session: "asker", Question: []byte(`{"question":"Still wanted?"}`)}))
	f.must(f.Retire(t.Context(), "asker"))
	got := f.lines(unjoined{})
	equal(t, got[:len(got)-1],
		"waiting|A question for you, from A task of the alpha spec: Ready to merge: Fix login (#9 in acme/widgets)|",
		"waiting|A question for you, from A task of the alpha spec: Two lines?|",
		"waiting|A question for you, from A task of the alpha spec, with no text that can be shown|",
		"waiting|A question for you, from a session that has ended: Still wanted?|")
}

func TestEachReadyPullRequestHasOneLine(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.record("old", store.KindReadiness, store.Operator, "An earlier title", "acme/widgets#7"+head)
	f.record("bare", store.KindReadiness, store.Operator, "", "acme/widgets#8"+head)
	f.record("new", store.KindReadiness, store.Operator, "Add the widget\nwith a body", "acme/widgets#7"+head)
	f.record("lost", store.KindReadiness, store.Operator, "Fix the gadget", "acme/widgets#9")
	f.record("none", store.KindReadiness, store.Operator, "Names none", "")
	f.record("long", store.KindReadiness, store.Operator, "Names one too long", "acme/"+strings.Repeat("w", 101)+"#7"+head)
	f.record("secret", store.KindReadiness, store.Operator, "Names a credential", "acme/ghp_"+strings.Repeat("A", 36)+"#7"+head)
	equal(t, f.lines(unjoined{}),
		"ready|Ready to merge: Add the widget with a body (#7 in acme/widgets)|acme/widgets#7",
		"ready|Ready to merge: a pull request (#8 in acme/widgets)|acme/widgets#8",
		"unknown ready|Whether this is ready to merge is not known, its record names no commit: Fix the gadget (#9 in acme/widgets)|",
		"unknown ready|Whether this is ready to merge is not known, its record names no pull request: Names none|",
		"unknown ready|Whether this is ready to merge is not known, its record names no pull request: Names one too long|",
		"unknown ready|Whether this is ready to merge is not known, its repository's name reads as a credential: Names a credential|")
}

func TestAPullRequestIsReadyOnlyByItsNewestRecord(t *testing.T) {
	t.Parallel()
	closed, widget, gadget := "answered", "acme/widgets#7"+head, "acme/widgets#8"+head
	got := speaker{}.ready([]store.Item{
		{State: "queued", Refers: widget}, {State: closed, Refers: widget},
		{State: closed, Refers: gadget}, {State: "read", Refers: gadget, Body: "Fix the gadget"},
		{State: closed, Body: "Names none"},
		{State: "queued", Refers: "acme/gizmos#9" + head}, {State: closed, Refers: "Acme/Gizmos#9" + head},
	})
	want := []Line{{Kind: Ready, Ref: "acme/widgets#8", Text: "Ready to merge: Fix the gadget (#8 in acme/widgets)"}}
	if !slices.Equal(got, want) {
		t.Errorf("got %+v", got)
	}
}

func TestTheSessionsOfOneUnitShareItsLine(t *testing.T) {
	t.Parallel()
	at := func(point string) []store.StepPoint { return []store.StepPoint{{Point: point, State: "resolved"}} }
	w := func(id, repo, unit, scope, worktree string, points []store.StepPoint) store.PanelWorker {
		return store.PanelWorker{ID: id, Repo: repo, Unit: unit, Worktree: worktree, Scope: scope, Points: points}
	}
	for name, c := range map[string]struct {
		workers []store.PanelWorker
		want    []string
	}{
		"of one unit": {[]store.PanelWorker{
			w("early-reviewer", "", "", "", "/new", nil),
			w("first", "acme/widgets", "alpha:1", "", "/old", at("pre-ci")),
			w("relaunch", "acme/widgets", "alpha:1", "", "/new", at("post-pr")),
			w("helper", "acme/widgets", "alpha:1", "", "", nil),
			w("elsewhere", "acme/gadgets", "alpha:1", "", "/other", nil),
		}, []string{"early-reviewer,first,relaunch,helper post-pr", "elsewhere "}},
		"of one scope":          {[]store.PanelWorker{w("a", "", "", "docs", "", nil), w("b", "", "", "docs", "", nil), w("c", "", "", "site", "", nil)}, []string{"a,b ", "c "}},
		"of a scope and a unit": {[]store.PanelWorker{w("a", "", "", "alpha:task-1", "", nil), w("b", "", "alpha:1", "", "", nil)}, []string{"a,b "}},
		"of a named scope":      {[]store.PanelWorker{w("a", "", "", "docs", "", nil), w("b", "", "alpha:1", "docs", "", nil)}, []string{"a,b "}},
		"in one worktree":       {[]store.PanelWorker{w("a", "", "", "", "/w", nil), w("b", "", "", "", "/w", nil), w("c", "", "", "", "/x", nil)}, []string{"a,b ", "c "}},
		"after another unit":    {[]store.PanelWorker{w("a", "", "alpha:1", "", "/w", nil), w("b", "", "alpha:2", "", "/w", nil)}, []string{"a ", "b "}},
		"alone":                 {[]store.PanelWorker{w("a", "", "", "", "", nil), w("b", "", "", "", "", nil)}, []string{"a ", "b "}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			var got []string
			for _, u := range grouped(host{}, c.workers, nil) {
				point := ""
				if len(u.points) > 0 {
					point = u.points[0].Point
				}
				got = append(got, strings.Join(u.sessions, ",")+" "+point)
			}
			equal(t, got, c.want...)
		})
	}
	titles := map[string]string{"first": "An earlier title", "second": "Add the widget"}
	u := grouped(host{}, []store.PanelWorker{w("first", "", "alpha:1", "", "", nil), w("second", "", "alpha:1", "", "", nil), w("third", "", "alpha:1", "", "", nil)}, titles)
	if len(u) != 1 || u[0].title != "Add the widget" {
		t.Errorf("a unit retitled by its second session reads %+v", u)
	}
	u = grouped(host{}, []store.PanelWorker{w("a", "", "", "", "/w", nil), w("b", "", "alpha:1", "", "/w", nil)}, nil)
	if len(u) != 1 || u[0].title != "A task of the alpha spec" {
		t.Errorf("a unit named by its second session reads %+v", u)
	}
}

func TestNoLineCarriesASessionAScopeOrACount(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	const id = "mc-alpha-worker-92e2ac1dd8"
	f.worker(id, "")
	f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "re-11-1", OwnerRole: "alpha", Live: true,
		Scope: "review-effectiveness:task-11.1", Backend: "stream-json"}))
	f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "fl-2", OwnerRole: "alpha", Live: true,
		Scope: "flight:mc-alpha-worker-3d062aa6a5"}))
	f.record("q", store.KindQuestion, store.Operator, "May "+id+" move the docs, "+id+"?", "")
	f.raise("bash", store.KindPrompt, id, `{"request":{"tool_name":"Bash","input":{"description":"Stop `+id+`"}}}`)
	all := strings.Join(f.lines(unjoined{titles: map[string]string{id: "Finish " + id}}), "\n")
	if m := regexp.MustCompile(`92e2ac1dd8|3d062aa6a5|re-11-1|fl-2|task-11|flight|stream-json|health|\b[0-9]+ (session|waiting|ready|in flight)`).FindString(all); m != "" {
		t.Errorf("a line carries %q:\n%s", m, all)
	}
	if want := "May a session move the docs, a session?"; !strings.Contains(all, want) {
		t.Errorf("no line holds %q:\n%s", want, all)
	}
}

func TestOnlyASessionsWholeNameIsReplaced(t *testing.T) {
	t.Parallel()
	say := speaker{names: handles([]string{"one", "well-known", "worker12", "mc-alpha-1", "mc-alpha-12", "re-11-1", "flight-docs-fix"})}
	if got := (speaker{names: handles([]string{"mc-alpha-1", "mc-alpha-1.2"})}).plain("Stop mc-alpha-1.2", 200); got != "Stop a session" {
		t.Errorf("a name that extends another reads %q", got)
	}
	in := "one well-known worker12 mc-alpha-1 mc-alpha-12 mc-alpha-1-docs xmc-alpha-1 (mc-alpha-1) re-11-1 flight-docs-fix"
	if got, want := say.plain(in, 200), "one well-known worker12 a session a session mc-alpha-1-docs xmc-alpha-1 (a session) a session a session"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestATitleIsOneShortPlainLine(t *testing.T) {
	t.Parallel()
	say := speaker{}
	for in, want := range map[string]string{
		"a\tb\r\nc\u2028d   e":                   "a b c d e",
		"\x1b[31mred\x1b[0m\x07":                 "[31mred[0m",
		"c1 \u009b31m":                           "c1 31m",
		"\u202eevil\u200b\u2066":                 "evil",
		"bad \xff bytes":                         "bad bytes",
		"été 日本語 ✓":                              "été 日本語 ✓",
		"  \n ":                                  "",
		"\u2800\u2800":                           "",
		"\u3164":                                 "",
		"\u115f\u1160 \uffa0":                    "",
		"\u0301\u034f":                           "",
		"a\u2800b":                               "a b",
		"a\ufe0f\U000e0172b":                     "ab",
		"a" + strings.Repeat("\u0301", 40) + "b": "a" + strings.Repeat("\u0301", marksMax) + "b",
		"a" + strings.Repeat("\u0301\u0301\u200d", 20) + "b": "a" + strings.Repeat("\u0301", marksMax) + "b",
		"\U0001d159": "",
	} {
		if got := say.plain(in, 100); got != want {
			t.Errorf("%q reads as %q, want %q", in, got, want)
		}
	}
	if got := say.plain(strings.Repeat("é", 101), 100); got != strings.Repeat("é", 99)+"…" {
		t.Errorf("a long title is cut to %q", got)
	}
	if got := say.plain(strings.Repeat("é", 100), 100); got != strings.Repeat("é", 100) {
		t.Errorf("a title of just the length is cut to %q", got)
	}
}

func TestACredentialJoinedByCleaningIsMasked(t *testing.T) {
	t.Parallel()
	secret := "ghp_" + strings.Repeat("A", 36)
	for _, joint := range []string{"\u200b", "\u034f", "\ufe0f"} {
		if got := (speaker{}).plain("Use "+secret[:10]+joint+secret[10:]+"?", 200); strings.Contains(got, secret[10:]) || !strings.Contains(got, "[redacted") {
			t.Errorf("joined over %+q the line reads %q", joint, got)
		}
	}
	const tail = "/Zq83kfhQ9vBn2"
	if got := (speaker{names: []string{"mc-alpha-1"}}).plain("token=mc-alpha-1"+tail, 200); strings.Contains(got, tail) {
		t.Errorf("a credential holding a session's name reads %q", got)
	}
}

func TestAKeyJoinedByCleaningIsMaskedWhole(t *testing.T) {
	t.Parallel()
	body := strings.Repeat("QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo\n", 4)
	for _, end := range []string{"", "-----END PRIVATE KEY-----\n"} {
		if got := (speaker{}).plain("Use -----BEGIN PRIV\u200bATE KEY-----\n"+body+end, 200); got != "Use [redacted:private-key]" {
			t.Errorf("a key ending in %q reads %q", end, got)
		}
	}
}

func TestACredentialAtTheEdgeOfALongRecordIsNotShown(t *testing.T) {
	t.Parallel()
	key := func(n int) string {
		return "-----BEGIN PRIVATE KEY-----\n" + strings.Repeat("A", n) + "\n-----END PRIVATE KEY-----\n"
	}
	for back := range 40 {
		in := key(cleanMax-len(key(0))-back) + "https://user:hunter2hunter2hunter2@host/"
		if got := (speaker{}).plain(in, 200); strings.Contains(got, "hunter2") {
			t.Fatalf("with %d bytes before the edge it reads %q", back, got)
		}
	}
	if got := (speaker{}).plain(strings.Repeat("\u200b", cleanMax)+"late", 200); got != "late" {
		t.Errorf("text after what is dropped reads %q", got)
	}
}

func TestAQuestionAndATitleAreCutToTheirLengths(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	long := strings.Repeat("é", 300)
	f.worker("one", "")
	f.record("q", store.KindQuestion, store.Operator, long, "")
	equal(t, f.lines(unjoined{titles: map[string]string{"one": long}}),
		"waiting|A question for you: "+strings.Repeat("é", 199)+"…|",
		"unit|"+strings.Repeat("é", 79)+"…: what it is doing is unknown|")
}

func TestATitleIsWrittenFromTheUnitWhereNoneIsRecorded(t *testing.T) {
	t.Parallel()
	for _, c := range []struct{ unit, scope, branch, want string }{
		{"alpha-spec:13.3", "", "", "A task of the alpha-spec spec"},
		{"", "alpha-spec:task-3", "", "A task of the alpha-spec spec"},
		{"", "", "planwright/alpha-spec/task-3.1", "A task of the alpha-spec spec"},
		{"", "flight:docs", "", "A one-off change"},
		{"", "", "planwright/flight/docs", "A one-off change"},
		{"", "", "planwright/flight/7", "A one-off change"},
		{"", "", "planwright/flight/task-7", "A one-off change"},
		{"", "flight-panel-fix", "", "A one-off change"},
		{"flight-deck:3", "", "", "A task of the flight-deck spec"},
		{"", "flight-deck:task-3-4", "", "A task of the flight-deck spec"},
		{"", "", "planwright/alpha-spec/task-3-4", "A task of the alpha-spec spec"},
		{"", "", "planwright/flight-deck/amendment", "A piece of work"},
		{"", "", "fix/123", "A piece of work"},
		{"", "", "alice/task-7", "A piece of work"},
		{"\x1b[2J:3", "", "", "A piece of work"},
		{"", "", "", "A piece of work"},
	} {
		w := store.PanelWorker{Unit: c.unit, Branch: c.branch, Scope: c.scope}
		if got := (speaker{}).named(w); got != c.want {
			t.Errorf("%+v is titled %q", c, got)
		}
	}
}

func TestARecordThatCannotBeReadIsAnErrorNotAnEmptyPanel(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	broken := errors.New("broken")
	l := &Lines{Dir: f.dir, Wait: time.Second, Clock: f.clk, Zone: time.UTC, Host: f.host, Unjoined: unjoined{err: broken}}
	if rows, err := l.Read(t.Context(), "alpha"); !errors.Is(err, broken) || rows != nil {
		t.Errorf("read %v, %v", rows, err)
	}
}

func TestTheTimeALineWasReadIsTheReadersOwn(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "")
	f.clk.Set(epoch)
	l := &Lines{Dir: f.dir, Wait: time.Second, Clock: f.clk, Zone: time.FixedZone("east", 10*60*60), Host: f.host, Unjoined: unjoined{}}
	rows, err := l.Read(t.Context(), "alpha")
	if err != nil || len(rows) != 1 || !strings.HasSuffix(rows[0].Text, " · read 26 Dec 00:05") {
		t.Errorf("read %+v, %v", rows, err)
	}
}

func command(t *testing.T, h host, own string, u Unjoined, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = (&Command{Clock: clock.NewFake(epoch), Zone: time.UTC, Host: h, Unjoined: u, Out: &o, Err: &e,
		StoreDir: func() (string, error) {
			if own == "" {
				return "", errors.New("no store of its own")
			}
			return own, nil
		}}).Run(t.Context(), args)
	return rc, o.String(), e.String()
}

// The panel's shell suite reads the same file as the core's answer.
func TestTheCommandPrintsTheFormThePanelReads(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:13.3")
	f.at("one", "convergence", step("self-review", "begun"))
	f.worker("two", "")
	f.record("q", store.KindQuestion, store.Operator, "May the docs move?", "")
	f.record("p", store.KindReadiness, store.Operator, "Add the widget", "acme/widgets#7"+head)
	u := unjoined{titles: map[string]string{"one": "Show the panel's lines"}, readyLost: true}
	want, err := os.ReadFile(filepath.Join("..", "..", "..", "tests", "fixtures", "panel-lines", "core"))
	f.must(err)
	for name, args := range map[string][]string{
		"a store named":        {"--program", "alpha", "--store", f.dir},
		"the store of its own": {"--program", "alpha"},
	} {
		if rc, out, errw := command(t, f.host, f.dir, u, args...); rc != 0 || errw != "" || out != string(want) {
			t.Errorf("%s: exit %d, stderr %q, printed\n%s\nwant\n%s", name, rc, errw, out, want)
		}
	}
}

// The exit codes are the numbers scripts/mc-panel.sh reads.
func TestTheCommandFailsWithoutPrintingARow(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	exposed := newFixture(t)
	f.must(os.Chmod(exposed.dir, 0o755))
	missing := filepath.Join(t.TempDir(), "core")
	for name, c := range map[string]struct {
		args []string
		rc   int
		u    Unjoined
	}{
		"no program":            {nil, 2, unjoined{}},
		"a malformed program":   {[]string{"--program", "Not A Name"}, 2, unjoined{}},
		"an extra argument":     {[]string{"--program", "alpha", "more"}, 2, unjoined{}},
		"no store":              {[]string{"--program", "alpha", "--store", missing}, 3, unjoined{}},
		"no store of its own":   {[]string{"--program", "alpha"}, 3, unjoined{}},
		"a store others reach":  {[]string{"--program", "alpha", "--store", exposed.dir}, 6, unjoined{}},
		"an unreadable record":  {[]string{"--program", "alpha", "--store", f.dir}, 1, unjoined{err: errors.New("broken")}},
		"a store held too long": {[]string{"--program", "alpha", "--store", f.dir}, 5, unjoined{err: store.ErrBusy}},
		"an older store":        {[]string{"--program", "alpha", "--store", f.dir}, 4, unjoined{err: store.ErrOlderStore}},
		"another migration":     {[]string{"--program", "alpha", "--store", f.dir}, 4, unjoined{err: store.ErrMigrationDiffers}},
		"a newer store":         {[]string{"--program", "alpha", "--store", f.dir}, 4, unjoined{err: store.ErrNewerStore}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if rc, out, errw := command(t, host{}, "", c.u, c.args...); rc != c.rc || out != "" || errw == "" {
				t.Errorf("exit %d, printed %q, stderr %q; want exit %d and only a reason", rc, out, errw, c.rc)
			}
		})
	}
}

func TestARunIsStillShownOnceTheStepMachinesTrialIsRecordedAnew(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.clk.Set(epoch.Add(time.Hour))
	f.must(f.UpdateSwitch(f.t.Context(), steps.Slice.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: sw.State, Version: sw.Version, Judging: "another trial"}, nil
	}))
	equal(t, f.lines(unjoined{}), "unit|A task of the alpha spec: reviewing the work, at the step polish|")
}

func TestARunOpenedBeforeTheStepMachineWasTurnedOnIsNotShown(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	start := "unit|A task of the alpha spec: "
	equal(t, f.lines(unjoined{}), start+"reviewing the work, at the step polish|")
	f.clk.Set(epoch.Add(time.Hour))
	f.turn(steps.Slice.Name, "", store.SwitchOff)
	f.turn(steps.Slice.Name, "code "+steps.Code, store.SwitchOn)
	equal(t, f.lines(unjoined{}), start+"what it is doing is unknown|")
	f.clk.Set(epoch.Add(2 * time.Hour))
	f.must(f.OpenStepRun(t.Context(), store.StepUnit{Worktree: "/work/one", Branch: "planwright/flight/one", Kind: "flight"}, "later", store.StepLive))
	f.must(f.UpdateStepRun(t.Context(), "/work/one", "later", func(r *store.StepRun) error {
		r.Points = []store.StepPoint{{Point: "pre-pr", State: "resolved", Resolved: f.clk.Now()}}
		return nil
	}))
	equal(t, f.lines(unjoined{}), start+"getting the pull request ready|")
}

func TestAWorkerMarkedDoneSaysSoWhereItsStepIsUnknown(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	for id, unit := range map[string]string{"one": "alpha:1", "two": "beta:1"} {
		f.register(store.Session{ID: id, Program: "alpha", Unit: unit, Branch: "planwright/flight/one", Worktree: "/work/one"}, "")
	}
	f.at("one", "convergence", step("polish", "begun"))
	f.must(f.Complete(t.Context(), "one"))
	got := f.lines(unjoined{})
	slices.Sort(got)
	equal(t, got,
		"unit|A task of the alpha spec: marked as done, and what it is doing is unknown|",
		"unit|A task of the beta spec: what it is doing is unknown|")
}

func TestAWorkerMarkedDoneCanStillHaveAPromptThatIsNotOnRecord(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "alpha", Live: true}))
	f.must(f.Complete(t.Context(), "w"))
	equal(t, f.lines(unjoined{}), "unknown waiting|"+promptsUnkept+"|")
	f.runs("w")
	equal(t, f.lines(unjoined{}), "unknown waiting|"+promptsUnkept+"|")
	f.dies("w")
	equal(t, f.lines(unjoined{}))
}

func TestASessionInAWorktreeOfTwoUnitsIsOfNeither(t *testing.T) {
	t.Parallel()
	w := func(id, unit, worktree string) store.PanelWorker {
		return store.PanelWorker{ID: id, Unit: unit, Worktree: worktree}
	}
	units := grouped(host{}, []store.PanelWorker{w("a", "alpha:1", "/w"), w("b", "beta:1", "/w"), w("again", "beta:1", "/w"), w("c", "", "/w"), w("d", "", "/x"), w("e", "beta:1", "/x")}, nil)
	for id, want := range map[string]string{"a": "A task of the alpha spec", "b": "A task of the beta spec", "c": unnamed, "d": "A task of the beta spec"} {
		if got := from(id, units); got != want {
			t.Errorf("the session %s works on %q, want %q", id, got, want)
		}
	}
}

func TestAStepsNameIsMaskedAsItWasWritten(t *testing.T) {
	t.Parallel()
	u := &unit{state: proc.Alive, at: proc.Alive, points: []store.StepPoint{{Point: "convergence", State: "resolved", Steps: []store.StepState{step("sk-abcdefghijklmnopqrstuvwx", "begun")}}}}
	if got, want := u.doing(), "reviewing the work, at the step [redacted:token]"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestOnlyAStepsOwnLastEndStopsItsPoint(t *testing.T) {
	t.Parallel()
	report := func(point, step, outcome string) store.StepRecord {
		return store.StepRecord{Point: point, Step: step, Outcome: outcome}
	}
	for name, c := range map[string]struct {
		state   string
		reports []store.StepRecord
		want    string
	}{
		"failed":                 {"ended", []store.StepRecord{report("convergence", "polish", steps.OutcomeFailed)}, "polish"},
		"failed, begun again":    {"begun", []store.StepRecord{report("convergence", "polish", steps.OutcomeFailed)}, ""},
		"another point's":        {"ended", []store.StepRecord{report("convergence", "polish", steps.OutcomePassed), report("pre-pr", "polish", steps.OutcomeFailed)}, ""},
		"another step's":         {"ended", []store.StepRecord{report("convergence", "polish", steps.OutcomePassed), report("convergence", "more", steps.OutcomeFailed)}, ""},
		"failed, then it passed": {"ended", []store.StepRecord{report("convergence", "polish", steps.OutcomeFailed), report("convergence", "polish", steps.OutcomePassed)}, ""},
	} {
		if got := stopper(store.StepPoint{Point: "convergence", Steps: []store.StepState{step("polish", c.state)}}, c.reports); got != c.want {
			t.Errorf("%s: the point is stopped by %q, want %q", name, got, c.want)
		}
	}
}

func TestAWorkerMarkedDoneWhoseStepStoppedItHasNoLine(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "ended"))
	f.must(f.UpdateStepRun(t.Context(), "/work/one", "run", func(r *store.StepRun) error {
		r.Records = []store.StepRecord{{Seq: 1, Name: "1", Point: "convergence", Step: "polish", Outcome: steps.OutcomeFailed, Body: []byte("x")}}
		return nil
	}))
	f.must(f.Complete(t.Context(), "one"))
	equal(t, f.lines(unjoined{}))
}

func TestAUnitIsMarkedDoneOnlyWhenAllItsSessionsAre(t *testing.T) {
	t.Parallel()
	points := []store.StepPoint{{Point: "convergence", State: "resolved"}}
	for _, first := range []bool{true, false} {
		u := grouped(host{}, []store.PanelWorker{
			{ID: "a", Unit: "alpha:1", Completed: first, Points: points},
			{ID: "b", Unit: "alpha:1", Completed: !first, Points: points},
		}, nil)
		if len(u) != 1 || strings.Contains(u[0].doing(), "marked as done") {
			t.Errorf("a unit with one session not marked done reads %+v", u)
		}
	}
}

func TestAWorkerMarkedDoneKeepsItsLineWhileItsStepsAreNotOnRecord(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.worker("one", "alpha:1")
	f.at("one", "convergence", step("polish", "begun"))
	f.must(f.Complete(t.Context(), "one"))
	unsure := "unit|A task of the alpha spec: marked as done, and what it is doing is unknown|"
	f.clk.Set(epoch.Add(time.Hour))
	f.turn(steps.Slice.Name, "", store.SwitchOff)
	equal(t, f.lines(unjoined{}), unsure)
	f.clk.Set(epoch.Add(time.Hour))
	f.turn(steps.Slice.Name, "code "+steps.Code, store.SwitchOn)
	equal(t, f.lines(unjoined{}), unsure)
	f.dies("one")
	equal(t, f.lines(unjoined{}))
}

func TestAStepsNameIsMaskedAsItIsShown(t *testing.T) {
	t.Parallel()
	u := &unit{state: proc.Alive, at: proc.Alive, points: []store.StepPoint{{Point: "convergence", State: "resolved", Steps: []store.StepState{step("token-0123456789abcdef0123456789abcdef", "begun")}}}}
	if got, want := u.doing(), "reviewing the work, at the step token [redacted]"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestASessionInAScopeOfTwoUnitsIsOfNeither(t *testing.T) {
	t.Parallel()
	a := store.PanelWorker{ID: "a", Unit: "alpha:1", Scope: "both"}
	b := store.PanelWorker{ID: "b", Unit: "beta:1", Scope: "both"}
	again := store.PanelWorker{ID: "again", Unit: "alpha:1", Scope: "both"}
	c := store.PanelWorker{ID: "c", Scope: "both"}
	for _, workers := range [][]store.PanelWorker{{a, b, c}, {b, a, c}, {a, b, again, c}} {
		if got := from("c", grouped(host{}, workers, nil)); got != unnamed {
			t.Errorf("a session of a scope two units share works on %q, want %q", got, unnamed)
		}
	}
	if got, want := from("c", grouped(host{}, []store.PanelWorker{a, again, c}, nil)), "A task of the alpha spec"; got != want {
		t.Errorf("a session of one unit's scope works on %q, want %q", got, want)
	}
}

func TestAWorktreeOfTwoUnitsStaysSharedOnceOneIsMarkedDone(t *testing.T) {
	t.Parallel()
	for _, shared := range []store.Session{{Worktree: "/w"}, {}} {
		f := newFixture(t)
		scope := ""
		if shared.Worktree == "" {
			scope = "both"
		}
		for id, unit := range map[string]string{"a": "alpha:1", "b": "beta:1", "c": ""} {
			f.register(store.Session{ID: id, Program: "alpha", Unit: unit, Worktree: shared.Worktree}, scope)
		}
		f.must(f.Complete(t.Context(), "a"))
		got := f.lines(unjoined{})
		slices.Sort(got)
		equal(t, got,
			"unit|A piece of work: what it is doing is unknown|",
			"unit|A task of the beta spec: what it is doing is unknown|")
	}
}

func TestAWorktreeUsedAgainIsNotOfTheUnitMarkedDoneInIt(t *testing.T) {
	t.Parallel()
	for scope, worktrees := range map[string][3]string{"": {"/w", "/x", "/w"}, "docs": {}} {
		f := newFixture(t)
		f.register(store.Session{ID: "a", Program: "alpha", Unit: "alpha:1", Worktree: worktrees[0]}, scope)
		f.must(f.Complete(t.Context(), "a"))
		f.register(store.Session{ID: "a2", Program: "alpha", Unit: "alpha:1", Worktree: worktrees[1]}, "")
		f.register(store.Session{ID: "c", Program: "alpha", Worktree: worktrees[2]}, scope)
		f.raise("p", store.KindPrompt, "c", `{"request":{"tool_name":"Bash","input":{}}}`)
		equal(t, f.lines(unjoined{}),
			"waiting|Your yes is needed, for A piece of work to run a command|",
			"unit|A task of the alpha spec: what it is doing is unknown|",
			"unit|A piece of work: what it is doing is unknown|")
	}
}

func TestAnEndedWorkerNotMarkedDoneKeepsItsPromptsUnknown(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.must(f.Mirror(t.Context(), f.host, store.Mirrored{ID: "w", OwnerRole: "alpha", Live: true}))
	f.runs("w")
	f.dies("w")
	if got, want := f.lines(unjoined{}), "unknown waiting|"+promptsUnkept+"|"; !slices.Contains(got, want) {
		t.Errorf("got %q, want a line %q", got, want)
	}
}
