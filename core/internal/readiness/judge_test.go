package readiness

import (
	"context"
	"errors"
	"reflect"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

// forgeFixture is the forge's current state, read afresh at each call.
type forgeFixture struct {
	state      forge.State
	paths      map[string][]string
	pathsOf    []string
	fail       error
	layers     map[string][]byte
	layerFail  error
	layerReads int
	defaultRef string
	defaultErr error
	heads      map[string]string
	headErr    error
	// files are the ledgers, by <commit>:<path>; one with no entry cannot be
	// read, and a nil one is not there.
	files map[string][]byte
}

func (f *forgeFixture) File(_ context.Context, repo, path, ref string) ([]byte, error) {
	b, ok := f.files[ref+":"+path]
	if repo != "acme/widgets" || !ok {
		return nil, errors.New("unread")
	}
	return b, nil
}

// BranchHead names a branch's head commit, "head-of-<branch>" unless heads
// says otherwise.
func (f *forgeFixture) BranchHead(_ context.Context, repo, branch string) (string, error) {
	if repo != "acme/widgets" {
		return "", errors.New("another repository")
	}
	if sha, ok := f.heads[branch]; ok {
		return sha, f.headErr
	}
	return "head-of-" + branch, f.headErr
}

func (f *forgeFixture) DefaultBranch(_ context.Context, repo string) (string, error) {
	if repo != "acme/widgets" {
		return "", errors.New("another repository")
	}
	if f.defaultRef == "" {
		return "main", f.defaultErr
	}
	return f.defaultRef, f.defaultErr
}

func (f *forgeFixture) SettingsLayer(_ context.Context, repo, ref string) ([]byte, error) {
	if repo != "acme/widgets" {
		return nil, errors.New("another repository")
	}
	f.layerReads++
	return f.layers[ref], f.layerFail
}

func (f *forgeFixture) State(_ context.Context, repo, n string) (forge.State, error) {
	if f.fail != nil {
		return forge.State{}, f.fail
	}
	if repo != "acme/widgets" || n != "7" {
		return forge.State{}, errors.New("no such pull request")
	}
	st := f.state
	st.Commits = append([]forge.CommitState(nil), f.state.Commits...)
	for i := range st.Commits {
		st.Commits[i].Paths, st.Commits[i].PathsRead = nil, false
	}
	return st, nil
}

func (f *forgeFixture) CommitPaths(_ context.Context, _, sha string) ([]string, error) {
	f.pathsOf = append(f.pathsOf, sha)
	p, ok := f.paths[sha]
	if !ok {
		return nil, errors.New("unread")
	}
	return p, nil
}

type storeFixture struct {
	rows      map[string]*call.Session
	runs      map[string][]store.StepRun
	approvals map[string][]store.FlipApproval
	fail      error
}

func (s *storeFixture) SessionAt(_ context.Context, wt string) (*call.Session, error) {
	return s.rows[wt], s.fail
}

func (s *storeFixture) StepRunsOnBranch(_ context.Context, branch string) ([]store.StepRun, error) {
	return s.runs[branch], s.fail
}

func (s *storeFixture) FlipApprovals(_ context.Context, target string) ([]store.FlipApproval, error) {
	return s.approvals[target], s.fail
}

type switchFixture struct {
	live     bool
	state    string
	fail     error
	program  string
	observed []liveswitch.Observation
}

func (s *switchFixture) DecidingFor(_ context.Context, slice, _, program string) (string, bool, error) {
	s.program = program
	state := s.state
	if state == "" {
		state = store.SwitchOff
		if s.live {
			state = store.SwitchOn
		}
	}
	return state, s.live && slice == Slice.Name, s.fail
}

func (s *switchFixture) Trial(_ context.Context, slice, _ string, o liveswitch.Observation) error {
	if slice != Slice.Name {
		return errors.New("another slice")
	}
	s.observed = append(s.observed, o)
	return nil
}

func fixtures(branch string) (*forgeFixture, *storeFixture, *switchFixture, *Judge) {
	in := ready()
	in.State.Head = branch
	in.State.HeadRepo = "acme/widgets"
	f := &forgeFixture{state: in.State, paths: map[string][]string{}}
	for _, c := range in.State.Commits {
		f.paths[c.SHA] = c.Paths
	}
	s := &storeFixture{
		rows:      map[string]*call.Session{"/wt": {ID: "w", Type: call.HeadlessWorker, Program: "planwright", Worktree: "/wt", Repo: "acme/widgets", Branch: branch}},
		runs:      map[string][]store.StepRun{branch: in.Runs},
		approvals: map[string][]store.FlipApproval{},
	}
	sw := &switchFixture{}
	j := &Judge{Forge: f, Store: s, Switch: sw, Settings: func(context.Context, *call.Session, Layer) (Config, error) { return Config{SpecRoot: "specs"}, nil }}
	return f, s, sw, j
}

// core-rewrite REQ-C1.6: read through the store and the forge, a spec task,
// a flight and a mission-control launch with the same records get the same
// verdict.
func TestTheSameRecordsGetTheSameVerdictForEveryUnitKind(t *testing.T) {
	var got []Verdict
	for _, branch := range []string{"planwright/core-rewrite/task-12", "planwright/flight/fix-x", "planwright/flight/mc-planwright-worker-1"} {
		_, _, _, j := fixtures(branch)
		v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7")
		if err != nil {
			t.Fatal(err)
		}
		if v.Kind != KindOf(branch) {
			t.Errorf("%s: kind %s", branch, v.Kind)
		}
		v.Kind = ""
		got = append(got, v)
	}
	if !got[0].Ready || !reflect.DeepEqual(got[0], got[1]) || !reflect.DeepEqual(got[0], got[2]) {
		t.Errorf("verdicts differ by unit kind:\n%+v\n%+v\n%+v", got[0], got[1], got[2])
	}
}

// The verdict is read from the forge's current state each time: a head that
// moved, or a check that turned red, after an earlier verdict is what the
// next one judges.
func TestTheVerdictReadsTheForgesCurrentState(t *testing.T) {
	f, s, _, j := fixtures("planwright/flight/fix-x")
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || !v.Ready {
		t.Fatalf("first: %+v, %v", v, err)
	}
	f.state.Commits = append(f.state.Commits, forge.CommitState{SHA: headD, Checks: green("lint", "test")})
	f.state.HeadSHA = headD
	f.paths[headD] = []string{"scripts/y.sh"}
	v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7")
	if err != nil || v.Ready || v.Head != headD || !strings.Contains(v.condition("cadence").Detail, "changes code") {
		t.Errorf("after a code push: %+v, %v", v, err)
	}
	s.runs["planwright/flight/fix-x"] = append(s.runs["planwright/flight/fix-x"], converged("000002", headD))
	f.state.Commits[3].Checks[0].State = "FAILURE"
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || v.Ready || !v.failed("ci") || v.failed("cadence") {
		t.Errorf("a check turned red: %+v, %v", v, err)
	}
}

// Only the commits after the earliest head a record or a hosted run names
// have their files read, and at most maxPathReads of them.
func TestOnlyTheCommitsAJudgementNeedsAreRead(t *testing.T) {
	f, s, _, j := fixtures("planwright/flight/fix-x")
	if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil {
		t.Fatal(err)
	}
	if len(f.pathsOf) != 0 {
		t.Errorf("converged on the head, yet commits were read: %q", f.pathsOf)
	}
	s.runs["planwright/flight/fix-x"] = []store.StepRun{converged("000001", headA)}
	f.pathsOf = nil
	if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(f.pathsOf, []string{headB, headC}) {
		t.Errorf("read %q", f.pathsOf)
	}
	j.Settings = func(context.Context, *call.Session, Layer) (Config, error) {
		return Config{HostedReviewChecks: []string{"PR-Agent"}}, nil
	}
	s.runs["planwright/flight/fix-x"] = nil
	f.state.Commits[1].Checks = []forge.CheckRun{{Name: "PR-Agent", State: forge.CheckSuccess}}
	f.pathsOf = nil
	if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(f.pathsOf, []string{headC}) {
		t.Errorf("read %q for a hosted run on the middle commit", f.pathsOf)
	}
	in := Input{State: forge.State{Commits: make([]forge.CommitState, maxPathReads+5)}}
	for i := range in.State.Commits {
		in.State.Commits[i].SHA = strings.Repeat("0", 39) + string(rune('a'+i%6))
	}
	reads := 0
	fillPaths(t.Context(), countingReader{&reads}, "acme/widgets", &in, 0)
	if reads != maxPathReads {
		t.Errorf("%d commits read past the bound", reads)
	}
}

type countingReader struct{ n *int }

func (countingReader) State(context.Context, string, string) (forge.State, error) {
	return forge.State{}, nil
}

func (countingReader) File(context.Context, string, string, string) ([]byte, error) {
	return nil, nil
}

func (countingReader) BranchHead(context.Context, string, string) (string, error) {
	return "", nil
}

func (countingReader) DefaultBranch(context.Context, string) (string, error) {
	return "main", nil
}

func (countingReader) SettingsLayer(context.Context, string, string) ([]byte, error) {
	return nil, nil
}

func (c countingReader) CommitPaths(context.Context, string, string) ([]string, error) {
	*c.n++
	return nil, nil
}

// core-rewrite REQ-C1.11, through the store: an approval record for the
// pull request's ready flip naming its head is read.
func TestTheFlipsApprovalRecordIsReadFromTheStore(t *testing.T) {
	_, s, _, j := fixtures("planwright/flight/fix-x")
	j.Settings = func(context.Context, *call.Session, Layer) (Config, error) {
		return Config{OperatorFacingPaths: []string{"docs/*"}}, nil
	}
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || v.Ready {
		t.Errorf("no record: %+v, %v", v, err)
	}
	s.approvals["acme/widgets#7"] = []store.FlipApproval{{ID: "ap-9", Commit: headC}}
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || !v.Ready {
		t.Errorf("a record naming the head: %+v, %v", v, err)
	}
}

// With the switch off, a judgement changes nothing the caller sees: it is
// observed for the shadow window, compared on the shell's fields, and a
// call with no session row, or none of whose fields the core can read, is
// not judged at all.
func TestOffTheShadowObservesAndDecidesNothing(t *testing.T) {
	_, _, sw, j := fixtures("planwright/flight/fix-x")
	live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true, "cadence": false})
	if err != nil || live != SwitchOff || v.Conditions != nil {
		t.Errorf("off: live %v, %+v, %v", live, v, err)
	}
	want := []liveswitch.Observation{{SessionType: call.HeadlessWorker, Differs: "cadence", Case: Comparison{Differs: "cadence", Kind: Flight, Since: headC + ".." + headC}}}
	if !reflect.DeepEqual(sw.observed, want) || sw.program != "planwright" {
		t.Errorf("observed %+v for program %q", sw.observed, sw.program)
	}
	sw.observed = nil
	if _, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true, "cadence": true}); err != nil ||
		!reflect.DeepEqual(sw.observed, []liveswitch.Observation{{SessionType: call.HeadlessWorker}}) {
		t.Errorf("agreeing: %+v, %v", sw.observed, err)
	}
	for name, mutate := range map[string]func(*forgeFixture, *storeFixture) map[string]bool{
		"no row": func(_ *forgeFixture, s *storeFixture) map[string]bool {
			delete(s.rows, "/wt")
			return map[string]bool{"ci": true}
		},
		"an unreadable forge": func(f *forgeFixture, _ *storeFixture) map[string]bool {
			f.fail = errors.New("down")
			return map[string]bool{"ci": true}
		},
		"no field": func(*forgeFixture, *storeFixture) map[string]bool { return nil },
	} {
		f, s, sw, j := fixtures("planwright/flight/fix-x")
		shell := mutate(f, s)
		live, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", shell)
		if live != SwitchOff || len(sw.observed) != 0 {
			t.Errorf("%s: live %v, observed %+v, %v", name, live, sw.observed, err)
		}
	}
}

// Live, the core's verdict decides; one it cannot compute is never ready.
func TestLiveTheVerdictDecidesAndFailsClosed(t *testing.T) {
	f, s, sw, j := fixtures("planwright/flight/fix-x")
	sw.live = true
	live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": false})
	if err != nil || live != SwitchLive || !v.Ready || len(sw.observed) != 0 {
		t.Errorf("live: %v, %+v, %v, observed %+v", live, v, err, sw.observed)
	}
	for name, mutate := range map[string]func(){
		"an unreadable forge": func() { f.fail = errors.New("down") },
		"an unreadable store": func() { f.fail, s.fail = nil, errors.New("busy") },
	} {
		mutate()
		live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil)
		if err == nil || live != SwitchLive || v.Ready || !v.failed("core") {
			t.Errorf("%s: live %v, %+v, %v", name, live, v, err)
		}
	}
	_, s, sw, j = fixtures("planwright/flight/fix-x")
	sw.live = true
	delete(s.rows, "/wt")
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); live != SwitchLive || err == nil || v.Ready || !v.failed("core") {
		t.Errorf("no row, the switch on everywhere: live %v, %+v, %v", live, v, err)
	}
}

// Settings that cannot be read are never read as empty lists: live, the
// verdict is not ready; off, nothing is observed.
func TestUnreadableSettingsAreNeverEmptySettings(t *testing.T) {
	_, _, sw, j := fixtures("planwright/flight/fix-x")
	j.Settings = func(context.Context, *call.Session, Layer) (Config, error) {
		return Config{}, errors.New("resolver failed")
	}
	sw.live = true
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); err == nil || live != SwitchLive || v.Ready || !v.failed("core") {
		t.Errorf("live: live %v, %+v, %v", live, v, err)
	}
	sw.live = false
	if live, _, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true}); err == nil || live != SwitchOff || len(sw.observed) != 0 {
		t.Errorf("off: live %v, observed %+v, %v", live, sw.observed, err)
	}
}

// core-rewrite REQ-C1.11: the settings are read with the repository layer the
// repository's default branch commits, from the forge, never the base the
// pull request's author chose; one that cannot be read, or a default branch
// that cannot, is never read as no layer.
func TestTheSettingsReadTheDefaultBranchsCommittedLayer(t *testing.T) {
	f, _, sw, j := fixtures("planwright/flight/fix-x")
	f.state.Base = "relaxed"
	f.defaultRef = "trunk"
	f.layers = map[string][]byte{"head-of-trunk": []byte("operator_facing_paths: docs/*\n"), "relaxed": []byte("operator_facing_paths: nothing\n")}
	var got []byte
	j.Settings = func(ctx context.Context, _ *call.Session, layer Layer) (Config, error) {
		var err error
		got, err = layer(ctx)
		return Config{}, err
	}
	if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || string(got) != "operator_facing_paths: docs/*\n" {
		t.Errorf("read %q, %v", got, err)
	}
	f.layerFail = errors.New("down")
	sw.live = true
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); err == nil || live != SwitchLive || v.Ready || !v.failed("core") {
		t.Errorf("an unreadable layer: live %v, %+v, %v", live, v, err)
	}
	f.layerFail, f.defaultErr = nil, errors.New("down")
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); err == nil || live != SwitchLive || v.Ready || !v.failed("core") {
		t.Errorf("an unreadable default branch: live %v, %+v, %v", live, v, err)
	}
	f.defaultErr, f.headErr = nil, errors.New("down")
	if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); err == nil || live != SwitchLive || v.Ready || !v.failed("core") {
		t.Errorf("an unreadable branch head: live %v, %+v, %v", live, v, err)
	}
	f, _, _, j = fixtures("planwright/flight/fix-x")
	f.layerFail = errors.New("down")
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || !v.Ready || f.layerReads != 0 {
		t.Errorf("settings that never ask for the layer: %+v, %v, %d reads", v, err, f.layerReads)
	}
}

// A switch whose state cannot be read is unknown, never off: with or without
// the shell's fields, the judgement says so and is not ready. A row that
// cannot be read leaves a program's switch unknown too.
func TestAnUnreadableSwitchIsUnknownNotOff(t *testing.T) {
	for _, shell := range []map[string]bool{nil, {"ci": true}} {
		_, _, sw, j := fixtures("planwright/flight/fix-x")
		sw.fail = errors.New("the store is locked")
		live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", shell)
		if err == nil || live != SwitchUnknown || v.Ready || !v.failed("core") || len(sw.observed) != 0 {
			t.Errorf("fields %v: live %v, %+v, %v, observed %+v", shell, live, v, err, sw.observed)
		}
	}
}

// Whether a row that cannot be read, or none, leaves the switch unknown
// turns on its state: off everywhere it is off, so a switch turned back off
// is honoured; on for one program it is unknown, since the row names the
// program it would decide for. A readable row of another program is off.
func TestARowDecidesTheSwitchOnlyUnderAProgramState(t *testing.T) {
	for _, c := range []struct {
		name, state string
		mutate      func(*storeFixture)
		want        Switched
	}{
		{"an unreadable row, the switch off", store.SwitchOff, func(s *storeFixture) { s.fail = errors.New("busy") }, SwitchOff},
		{"an unreadable row, the switch on for a program", store.SwitchProgram, func(s *storeFixture) { s.fail = errors.New("busy") }, SwitchUnknown},
		{"no row, the switch off", store.SwitchOff, func(s *storeFixture) { delete(s.rows, "/wt") }, SwitchOff},
		{"no row, the switch on for a program", store.SwitchProgram, func(s *storeFixture) { delete(s.rows, "/wt") }, SwitchUnknown},
	} {
		_, s, sw, j := fixtures("planwright/flight/fix-x")
		sw.state = c.state
		c.mutate(s)
		live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true})
		if live != c.want || v.Ready || len(sw.observed) != 0 {
			t.Errorf("%s: live %v, %+v, %v, observed %+v", c.name, live, v, err, sw.observed)
		}
		if c.want == SwitchUnknown && (err == nil || !v.failed("core")) {
			t.Errorf("%s: unknown without its reason: %+v, %v", c.name, v, err)
		}
	}
	_, _, sw, j := fixtures("planwright/flight/fix-x")
	sw.state = store.SwitchProgram
	live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true})
	if live != SwitchOff || err != nil || v.Ready || len(sw.observed) != 1 || sw.program != "planwright" {
		t.Errorf("a readable row of another program: live %v, %+v, %v, observed %+v, asked for %q", live, v, err, sw.observed, sw.program)
	}
}

// Only a call whose deadline passed says so: one cancelled for another reason,
// a signal's say, names no deadline.
func TestOnlyAPassedDeadlineIsNamed(t *testing.T) {
	read := errors.New("the read stopped")
	for _, c := range []struct {
		name  string
		cause error
		want  bool
	}{{"its deadline", context.DeadlineExceeded, true}, {"a cancel", context.Canceled, false}, {"no cancel", nil, false}} {
		ctx, cancel := context.WithCancelCause(t.Context())
		if c.cause != nil {
			cancel(c.cause)
		}
		v, err := failed(ctx, read)
		cancel(nil)
		if got := strings.Contains(err.Error(), "deadline"); got != c.want || !errors.Is(err, read) || !v.failed("core") {
			t.Errorf("%s: %+v, %v", c.name, v, err)
		}
	}
}

// A pull request whose head is in another repository, a fork's sharing the
// row's branch name, or one whose head repository is gone, is not the row's.
func TestAForksPullRequestIsNotTheRowsOwn(t *testing.T) {
	for _, head := range []string{"fork/widgets", ""} {
		f, _, sw, j := fixtures("planwright/flight/fix-x")
		f.state.HeadRepo = head
		if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); !errors.Is(err, ErrNotItsPull) {
			t.Errorf("head in %q: %v", head, err)
		}
		sw.live = true
		if live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil); !errors.Is(err, ErrNotItsPull) || live != SwitchLive || v.Ready {
			t.Errorf("head in %q, live: %v, %+v, %v", head, live, v, err)
		}
	}
	f, _, _, j := fixtures("planwright/flight/fix-x")
	f.state.HeadRepo = "Acme/Widgets"
	if v, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || !v.Ready {
		t.Errorf("the repository's case: %+v, %v", v, err)
	}
}

// A worktree's row is judged only for its own pull request: a row naming
// another repository or branch, or none, is refused, never judged with its
// settings and records.
func TestARowIsJudgedOnlyForItsOwnPullRequest(t *testing.T) {
	for name, mutate := range map[string]func(*call.Session){
		"another repository":    func(r *call.Session) { r.Repo = "acme/other" },
		"another branch":        func(r *call.Session) { r.Branch = "planwright/flight/other" },
		"no repository":         func(r *call.Session) { r.Repo = "" },
		"no branch":             func(r *call.Session) { r.Branch = "" },
		"the repository's case": func(r *call.Session) { r.Repo = "Acme/Widgets" },
	} {
		_, s, sw, j := fixtures("planwright/flight/fix-x")
		mutate(s.rows["/wt"])
		_, verr := j.Verdict(t.Context(), "/wt", "acme/widgets", "7")
		sw.live = true
		live, v, err := j.Judge(t.Context(), "/wt", "acme/widgets", "7", nil)
		if name == "the repository's case" {
			if verr != nil || err != nil || !v.Ready {
				t.Errorf("%s: %v; live %v, %+v, %v", name, verr, live, v, err)
			}
			continue
		}
		if !errors.Is(verr, ErrNotItsPull) || !errors.Is(err, ErrNotItsPull) || live != SwitchLive || v.Ready || !v.failed("core") {
			t.Errorf("%s: %v; live %v, %+v, %v", name, verr, live, v, err)
		}
		_, s, sw, j = fixtures("planwright/flight/fix-x")
		mutate(s.rows["/wt"])
		live, _, err = j.Judge(t.Context(), "/wt", "acme/widgets", "7", map[string]bool{"ci": true})
		if !errors.Is(err, ErrNotItsPull) || live != SwitchOff || len(sw.observed) != 0 {
			t.Errorf("%s, the switch off: live %v, %v, observed %+v", name, live, err, sw.observed)
		}
	}
}

// A tag sharing the default branch's name never answers for the branch: the
// branch is resolved to its head commit once, and the layer is read at that
// commit.
func TestATagNamedLikeTheDefaultBranchIsNeverTheLayer(t *testing.T) {
	f, _, _, j := fixtures("planwright/flight/fix-x")
	branchHead := strings.Repeat("e", 40)
	f.heads = map[string]string{"main": branchHead}
	f.layers = map[string][]byte{"main": []byte("operator_facing_paths: nothing\n"), branchHead: []byte("operator_facing_paths: docs/*\n")}
	var got []byte
	j.Settings = func(ctx context.Context, _ *call.Session, layer Layer) (Config, error) {
		var err error
		got, err = layer(ctx)
		return Config{}, err
	}
	if _, err := j.Verdict(t.Context(), "/wt", "acme/widgets", "7"); err != nil || string(got) != "operator_facing_paths: docs/*\n" {
		t.Errorf("read %q, %v", got, err)
	}
}
