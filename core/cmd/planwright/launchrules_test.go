package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	flightBranch = "planwright/flight/fix-0123abcd"
	noPurpose    = "purpose: it names no goal and states no reason; goals on the list: fast-ci, core-live"
)

// rulesDesk is a launch desk whose rules are judged in this process, or by the
// built executable bin where it names one.
type rulesDesk struct {
	*launchDesk
	bin string
}

// ownEnv takes what the caller of these tests set for its own session or git
// out of the environment, for as long as the test runs.
func ownEnv(t *testing.T) {
	t.Helper()
	for _, v := range os.Environ() {
		name, _, _ := strings.Cut(v, "=")
		if strings.HasPrefix(name, "PLANWRIGHT_") || strings.HasPrefix(name, "CLAUDE") || strings.HasPrefix(name, "GIT_") {
			t.Setenv(name, "")
			if err := os.Unsetenv(name); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func TestADeskPutsTheCallersEnvironmentBack(t *testing.T) {
	t.Setenv("GIT_DIR", "/nowhere")
	t.Setenv("PLANWRIGHT_WORKER_HANDLE", "the-callers")
	t.Run("desk", func(t *testing.T) {
		newRulesDesk(t).refuses(noPurpose)
		for _, name := range []string{"GIT_DIR", "PLANWRIGHT_WORKER_HANDLE"} {
			if v, ok := os.LookupEnv(name); ok {
				t.Errorf("%s is %q", name, v)
			}
		}
	})
	if dir, handle := os.Getenv("GIT_DIR"), os.Getenv("PLANWRIGHT_WORKER_HANDLE"); dir != "/nowhere" || handle != "the-callers" {
		t.Errorf("left with %q and %q", dir, handle)
	}
}

// layRules is a desk with a goals list, the rules on, and a forge that holds no
// pull request.
func layRules(t *testing.T, bin string) *rulesDesk {
	t.Helper()
	ownEnv(t)
	d := &rulesDesk{launchDesk: layLaunchDesk(t), bin: bin}
	t.Setenv("PLANWRIGHT_ROOT", d.root)
	t.Setenv(storeOverride, d.storeDir)
	t.Chdir(d.repo)
	d.goals("fast-ci acme/widgets:demo\ncore-live\n")
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.pullsAre("[]")
	return d
}

func newRulesDesk(t *testing.T) *rulesDesk {
	t.Helper()
	return layRules(t, "")
}

func (d *rulesDesk) goals(text string) {
	d.t.Helper()
	list := filepath.Join(d.root, "goals")
	d.write(list, text)
	d.setting(goalsKey, list)
}

func (d *rulesDesk) noList() {
	d.t.Helper()
	if err := os.Remove(filepath.Join(d.root, "settings", goalsKey)); err != nil {
		d.t.Fatal(err)
	}
}

func (d *rulesDesk) call(args ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	args = append([]string{"launch-rules"}, args...)
	var out, errw bytes.Buffer
	if d.bin == "" {
		rc = run(d.t.Context(), args, d.clk, &out, &errw)
		return rc, out.String(), errw.String()
	}
	cmd := exec.CommandContext(d.t.Context(), d.bin, args...)
	cmd.Stdout, cmd.Stderr = &out, &errw
	err := cmd.Run()
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		d.t.Fatal(err)
	}
	return cmd.ProcessState.ExitCode(), out.String(), errw.String()
}

// judge asks about a worker's launch, or another a later argument names.
func (d *rulesDesk) judge(more ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	return d.call(append([]string{"judge", "--by", "launcher", "--fleet", d.fleet, "--program", "alpha", "--name", launchName, "--kind", "worker"}, more...)...)
}

func (d *rulesDesk) starts(want string, more ...string) {
	d.t.Helper()
	if rc, out, errw := d.judge(more...); rc != exitOK || out != want {
		d.t.Errorf("%q: exit %d, %q, %q, want %q", more, rc, out, errw, want)
	}
}

func (d *rulesDesk) refuses(want string, more ...string) {
	d.t.Helper()
	rc, out, errw := d.judge(more...)
	if rc != exitHeld || !strings.HasPrefix(out, "refused\trefusing to launch ") || !strings.Contains(out, want) || strings.Count(out, "\n") != 1 {
		d.t.Errorf("%q: exit %d, %q, %q, want %q", more, rc, out, errw, want)
	}
}

// core-rewrite REQ-G1.16.
func TestALaunchMustSayWhatItIsFor(t *testing.T) {
	d := newRulesDesk(t)
	list := filepath.Join(d.root, "goals")
	if err := os.Chmod(list, 0o400); err != nil {
		t.Fatal(err)
	}
	was, err := os.Stat(list)
	if err != nil {
		t.Fatal(err)
	}
	d.refuses(noPurpose)
	d.refuses(`purpose: goal "speed" is not on the list; goals on the list: fast-ci, core-live`, "--goal", "speed")
	d.starts("admitted\n", "--kind", "tower", "--name", "tower-1")
	d.refuses(noPurpose, "--kind", "", "--name", "bare")
	d.starts("admitted\ngoal\tfast-ci\n", "--goal", "fast-ci")
	d.starts("admitted\nreason\ttwo words\n", "--reason", "two words", "--name", "other")
	if d.events() != "" {
		t.Errorf("raised %q", d.events())
	}
	now, err := os.Stat(list)
	b, rerr := os.ReadFile(list)
	if err != nil || rerr != nil || string(b) != "fast-ci acme/widgets:demo\ncore-live\n" || now.Mode() != was.Mode() || !now.ModTime().Equal(was.ModTime()) {
		t.Errorf("the list was changed: %q, %v", b, now)
	}
	if beside, err := filepath.Glob(list + "*"); err != nil || len(beside) != 1 {
		t.Errorf("beside the list: %q, %v", beside, err)
	}
}

func TestALaunchRulesCallIsChecked(t *testing.T) {
	d := newRulesDesk(t)
	for _, args := range [][]string{
		{}, {"start"}, {"judge"}, {"judge", "--by", "me", "--fleet", d.fleet, "--name", "x"}, {"judge", "--by", "launcher", "--name", "x"},
		{"judge", "--by", "launcher", "--fleet", d.fleet, "--name", "x y"}, {"hold", "--name", "x"}, {"hold", "--name", "x", "--reason", ""},
		{"judge", "--by", "launcher", "--fleet", d.fleet, "--name", "x", "--reason", "a\nstate\tlaunched"},
		{"judge", "--by", "launcher", "--fleet", d.fleet, "--name", "x", "--queued", "q1.00000000"}, {"goals", "now"},
		{"watch"}, {"watch", "--by", "launcher", "--name", "x"},
	} {
		if rc, _, errw := d.call(args...); rc != exitUsage || !strings.Contains(errw, "usage: planwright launch-rules") {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
	}
}

// core-rewrite REQ-G1.16.
func TestAGoalLeftOffTheRecordIsNamed(t *testing.T) {
	d := newRulesDesk(t)
	for name, given := range map[string][]string{
		"worker": {"--goal", "speed", "--reason", "why"}, "tower": {"--goal", "speed", "--kind", "tower"},
	} {
		want := "admitted\n"
		if name == "worker" {
			want += "reason\twhy\n"
		}
		rc, out, errw := d.judge(append(given, "--name", name)...)
		if rc != exitOK || out != want || !strings.Contains(errw, `goal "speed" is not found on the goals list`) {
			t.Errorf("%s: exit %d, %q, %q", name, rc, out, errw)
		}
	}
	d.starts("admitted\nreason\twhy\n", "--name", "worker")
}

// The scripts repeat the last line an exit of 2 wrote.
func TestAMisuseEndsWithItsReason(t *testing.T) {
	d := newRulesDesk(t)
	_, _, errw := d.call("judge", "--by", "launcher", "--fleet", d.fleet, "--name", "x", "--reason", "-")
	lines := strings.Split(strings.TrimSpace(errw), "\n")
	if last := lines[len(lines)-1]; !strings.Contains(last, "is no reason") {
		t.Errorf("it ends with %q", last)
	}
}

// Where a call ends without an answer, the scripts go by the rules' mark.
func TestALaunchThatCannotBeReadLeavesTheMarkOnlyWhereTheRulesDecide(t *testing.T) {
	d := newRulesDesk(t)
	mark := filepath.Join(d.fleet, rulesMark)
	for _, tc := range []struct {
		state string
		stand bool
	}{{store.SwitchOff, false}, {store.SwitchOn, true}} {
		for _, args := range [][]string{{"--reason", "a\u200bb"}, {"--no-such-flag"}} {
			d.turnSlice(launchrules.Slice, tc.state)
			if rc, out, errw := d.judge(args...); rc != exitUsage || out != "" {
				t.Errorf("%s, %q: exit %d, %q, %q", tc.state, args, rc, out, errw)
			}
			if _, err := os.Lstat(mark); (err == nil) != tc.stand {
				t.Errorf("%s, %q: the mark: %v", tc.state, args, err)
			}
			if err := os.RemoveAll(mark); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func TestARelaunchTakesTheRecordedPurpose(t *testing.T) {
	d := newRulesDesk(t)
	on := []string{"--branch", flightBranch, "--dir", d.repo}
	d.starts("admitted\ngoal\tfast-ci\n", append(on, "--goal", "fast-ci")...)
	d.starts("admitted\ngoal\tfast-ci\n", on...)
	d.starts("admitted\ngoal\tfast-ci\n")
	d.starts("admitted\ngoal\tfast-ci\n", append(on, "--name", "another", "--kind", "reviewer")...)
	d.goals("core-live\n")
	d.starts("admitted\ngoal\tfast-ci\n", on...)
	d.goals("a b\n")
	d.starts("admitted\ngoal\tfast-ci\n", on...)
	d.setting(goalsKey, "relative")
	d.starts("admitted\ngoal\tfast-ci\n", on...)
	d.starts("admitted\nreason\tmine\n", append(on, "--reason", "mine")...)
	d.starts("admitted\nreason\tmine\n", append(on, "--name", "third")...)
	d.goals("fast-ci\n")
	d.refuses("it names no goal", "--name", "elsewhere", "--branch", "planwright/flight/other-0123abcd", "--dir", d.repo)
}

// What a primary checkout stands on is every launch's from there and none's
// own.
func TestTheBranchOfAPrimaryCheckoutIsNoLaunchsWork(t *testing.T) {
	d := newRulesDesk(t)
	head, err := gitIn(t.Context(), d.repo, "symbolic-ref", "--short", "HEAD")
	if err != nil {
		t.Fatal(err)
	}
	on := []string{"--branch", strings.TrimSpace(string(head)), "--dir", d.repo}
	d.starts("admitted\nreason\tone\n", append(on, "--reason", "one")...)
	d.refuses(noPurpose, append(on, "--name", "another")...)
}

func TestAChildTakesItsStartersPurpose(t *testing.T) {
	d := newRulesDesk(t)
	row := func(name, kind string, more ...string) {
		d.session(name, append([]string{"format\t1", "name\t" + name, "state\tlaunched", "program\talpha", "kind\t" + kind}, more...)...)
	}
	row("mc-alpha-worker-goal", "worker", "goal\tfast-ci", "reason\t-", "reason-held\t-")
	row("mc-alpha-worker-held", "worker", "goal\t-", "reason\t-", "reason-held\tmc-alpha-worker-far")
	row("mc-alpha-worker-none", "worker", "goal\t-", "reason\t-")
	row("mc-alpha-worker-old", "worker")
	row("mc-alpha-mission-control", "mission-control", "goal\tfast-ci")
	d.write(filepath.Join(d.fleet, "mission-control", "sessions", "mc-alpha-worker-torn"), "format\t1\nname\tmc-alpha-wor")
	d.starts("admitted\nreason\tits own launch\n", "--name", "tmux-flight-x", "--reason", "its own launch")
	for _, tc := range []struct{ variable, name, starts, refuses string }{
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-goal", "goal\tfast-ci\n", ""},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-held", "reason-held\tmc-alpha-worker-far\n", ""},
		{"PLANWRIGHT_WORKER_HANDLE", "tmux-flight-x", "reason\tits own launch\n", ""},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-none", "", noPurpose},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-old", "", noPurpose},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-nobody", "", noPurpose},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-mission-control", "", noPurpose},
		{"PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-torn", "", "purpose could not be read: the row of the session that starts it: it is torn"},
		{"PLANWRIGHT_SESSION_HANDLE", "../x", "", "purpose could not be read"},
	} {
		t.Setenv("PLANWRIGHT_SESSION_HANDLE", "")
		t.Setenv("PLANWRIGHT_WORKER_HANDLE", "")
		t.Setenv(tc.variable, tc.name)
		child := []string{"--name", "child-of-" + strings.Trim(tc.name, "./")}
		if tc.refuses != "" {
			d.refuses(tc.refuses, child...)
			continue
		}
		d.starts("admitted\n"+tc.starts, child...)
	}
	t.Setenv("PLANWRIGHT_WORKER_HANDLE", "")
	t.Setenv("PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-goal")
	d.starts("admitted\nreason\tmine\n", "--name", "own", "--reason", "mine")
}

func TestWithNoListALaunchIsAskedNothing(t *testing.T) {
	d := newRulesDesk(t)
	d.noList()
	d.starts("admitted\n")
	d.starts("admitted\ngoal\tspeed\n", "--goal", "speed")
	d.goals("fast-ci\n")
	d.starts("admitted\ngoal\tspeed\n")
	d.noList()
	d.starts("admitted\nreason\twhy not\n", "--reason", "why not")
	d.goals("fast-ci\n")
	d.starts("admitted\nreason\twhy not\n")
}

func TestAnUnreadableGoalsListOrSettingIsRaised(t *testing.T) {
	d := newRulesDesk(t)
	list := filepath.Join(d.root, "goals")
	remove := func() {
		t.Helper()
		if err := os.RemoveAll(list); err != nil {
			t.Fatal(err)
		}
	}
	raised := func(what string, want int) {
		t.Helper()
		if got := d.events(); strings.Count(got, "\n") != want || strings.Count(got, "launch-input-unreadable "+launchName+" purpose") != want {
			t.Errorf("%s: raised %q", what, got)
		}
		if err := os.RemoveAll(d.said); err != nil {
			t.Fatal(err)
		}
	}
	for what, spoil := range map[string]func() error{
		"no file":        func() error { return nil },
		"a directory":    func() error { return os.Mkdir(list, 0o700) },
		"not to be read": func() error { return os.WriteFile(list, []byte("fast-ci\n"), 0) },
		"a pipe":         func() error { return syscall.Mkfifo(list, 0o600) },
		"over the limit": func() error { return os.WriteFile(list, bytes.Repeat([]byte("#\n"), launchrules.ListLimit), 0o600) },
		"malformed":      func() error { return os.WriteFile(list, []byte("fast-ci\nno goal\n"), 0o600) },
	} {
		remove()
		if err := spoil(); err != nil {
			t.Fatal(err)
		}
		d.refuses("purpose could not be read: the goals list: ", "--goal", "fast-ci")
		raised(what, 1)
		d.refuses("purpose: it names no goal and states no reason, and the goals list cannot be read")
		raised(what, 0)
	}
	d.starts("admitted\nreason\twhy\n", "--reason", "why", "--name", "reasoned")
	for what, spoil := range map[string]func(){
		"the reader fails":    func() { d.script("config-get.sh", "exit 6") },
		"a control character": func() { d.script("config-get.sh", `printf 'adopter\t/go\033als\n'`) },
	} {
		spoil()
		d.refuses("purpose could not be read: the goals list's setting", "--goal", "fast-ci")
		d.refuses("purpose could not be read: the goals list's setting")
		raised(what, 2)
		d.starts("admitted\nreason\twhy\n", "--name", "reasoned")
	}
	// A flight names no program: the event is its starter's, if that has one.
	ofFlight := func() {
		t.Helper()
		if rc, out, errw := d.call("judge", "--by", "flight", "--fleet", d.fleet, "--name", launchName, "--kind", "worker", "--goal", "fast-ci"); rc != exitHeld {
			t.Errorf("a flight: exit %d, %q, %q", rc, out, errw)
		}
	}
	ofFlight()
	raised("a flight nobody of a program starts", 0)
	d.session("mc-alpha-tower-1", "format\t1", "name\tmc-alpha-tower-1", "state\tlaunched", "program\talpha", "kind\ttower")
	t.Setenv("PLANWRIGHT_SESSION_HANDLE", "mc-alpha-tower-1")
	ofFlight()
	raised("a flight a program's tower starts", 1)
}

func TestALaunchWhosePurposeCannotBeRecordedIsRefused(t *testing.T) {
	d := newRulesDesk(t)
	d.starts("admitted\nreason\twhy\n", "--reason", "why")
	t.Setenv(storeOverride, "")
	d.refuses("the launch's purpose could not be recorded", "--reason", "why")
	d.starts("admitted\n", "--kind", "tower", "--name", "tower-1")
	d.refuses("purpose could not be read")
}

func TestAReplayIsHeldToItsQueueEntry(t *testing.T) {
	d := newRulesDesk(t)
	entry := func(id string, more ...string) {
		d.write(filepath.Join(d.fleet, "mission-control", "alpha", "usage", "queue", id, "entry"),
			strings.Join(append([]string{"format\t1", "id\t" + id, "action\tlaunch", "kind\tworker", "scope\tdocs:fix"}, more...), "\n")+"\n")
	}
	entry("q1.00000001", "goal\told", "reason\t-")
	entry("q1.00000002", "goal\t-", "reason\t-")
	entry("q1.00000003")
	entry("q1.00000004", "goal\t-", "reason\tit's two words")
	entry("q1.00000005", "goal\t-", "reason\t-", "reason-held\tmc-alpha-worker-far")
	replay := func(id string, more ...string) []string {
		return append([]string{"--queued", id, "--scope", "docs:fix"}, more...)
	}
	d.starts("admitted\n", replay("q1.00000002")...)
	d.starts("admitted\n", replay("q1.00000003")...)
	d.starts("admitted\ngoal\told\n", replay("q1.00000001", "--goal", "old")...)
	d.starts("admitted\nreason\tit's two words\n", replay("q1.00000004", "--reason", "it's two words")...)
	d.starts("admitted\nreason-held\tmc-alpha-worker-far\n", replay("q1.00000005", "--reason-held", "mc-alpha-worker-far")...)
	for _, args := range [][]string{
		replay("q1.00000009"), replay("q1.00000001"), replay("q1.00000001", "--goal", "other"), {"--queued", "q1.00000002", "--scope", "docs:other"},
		replay("q1.00000002", "--kind", "reviewer"),
	} {
		d.refuses("purpose could not be read: the queue entry", append(args, "--name", "fresh")...)
	}
}

// The offload's script is handed a replay by its row, which says which entry it
// is of, and what the entry says it is for.
func TestAReplayHandedOnIsNotAskedAgain(t *testing.T) {
	d := newRulesDesk(t)
	const id = "q1.00000001"
	entry := filepath.Join(d.fleet, "mission-control", "alpha", "usage", "queue", id, "entry")
	lay := func(goal string) {
		d.write(entry, "format\t1\nid\t"+id+"\naction\tlaunch\nkind\tworker\nscope\tdocs:fix\ngoal\t"+goal+"\nreason\t-\n")
	}
	row := func(state string) {
		d.session(launchName, "format\t1", "name\t"+launchName, "state\t"+state, "program\talpha", "kind\tworker", "scope\tdocs:fix", "queued\t"+id)
	}
	handed := []string{"--by", "offload", "--program", ""}
	lay("-")
	row("launching")
	d.starts("admitted\n", handed...)
	lay("old")
	d.starts("admitted\ngoal\told\n", handed...)
	d.refuses("goal \"other\" is not on the list", "--by", "launcher", "--goal", "other", "--name", "elsewhere")
	if err := os.Remove(entry); err != nil {
		t.Fatal(err)
	}
	d.refuses("purpose could not be read: the queue entry", handed...)
	lay("-")
	row("launched")
	d.starts("admitted\ngoal\told\n", handed...)
}

// The launcher's row says what the launch it hands on is for, whenever the rules
// came into force.
func TestALaunchHandedOnIsForWhatItsRowSays(t *testing.T) {
	d := newRulesDesk(t)
	row := func(state string) {
		d.session(launchName, "format\t1", "name\t"+launchName, "state\t"+state, "program\talpha", "kind\tworker", "scope\tdocs:fix", "goal\t-", "reason\ttwo words")
	}
	row("launched")
	d.refuses(noPurpose, "--by", "offload")
	row("launching")
	d.starts("admitted\nreason\ttwo words\n", "--by", "offload")
	d.starts("admitted\nreason\tits own\n", "--by", "offload", "--reason", "its own")
}

// core-rewrite REQ-G1.16: a purpose taken from the record is not checked again.
func TestALaunchHandedOnKeepsThePurposeOnItsRecord(t *testing.T) {
	d := newRulesDesk(t)
	row := func(goal string) {
		d.session(launchName, "format\t1", "name\t"+launchName, "state\tlaunching", "program\talpha", "kind\tworker", "scope\tdocs:fix", "goal\t"+goal, "reason\t-")
	}
	const kept = "admitted\ngoal\tfast-ci\n"
	d.starts(kept, "--goal", "fast-ci")
	row("fast-ci")
	d.goals("core-live\n")
	d.starts(kept, "--by", "offload")
	d.goals("a b\n")
	d.starts(kept, "--by", "offload")
	d.goals("core-live\n")
	d.refuses(`goal "fast-ci" is not on the list`, "--by", "offload", "--goal", "fast-ci")
	row("speed")
	d.refuses(`goal "speed" is not on the list`, "--by", "offload")
}

func TestTheGoalsListIsReportedOn(t *testing.T) {
	d := newRulesDesk(t)
	says := func(want string) {
		t.Helper()
		if rc, out, errw := d.call("goals"); rc != exitOK || !strings.HasPrefix(out, want) || strings.Count(out, "\n") != 1 {
			t.Errorf("exit %d, %q, %q, want %q", rc, out, errw, want)
		}
	}
	says("read\n")
	d.goals("no such form\n")
	says("unreadable\tthe goals list: ")
	d.setting(goalsKey, "relative")
	says("unreadable\tthe goals list's setting: ")
	d.noList()
	says("none\n")
}

func TestALaunchTakenForLaterIsNotRecorded(t *testing.T) {
	d := newRulesDesk(t)
	for _, by := range [][]string{{"--by", "queue"}, {"--dry-run"}} {
		d.refuses(noPurpose, by...)
		d.starts("admitted\nreason\tlater\n", append(by, "--reason", "later")...)
		d.refuses(noPurpose)
	}
}

func TestAReasonIsHeldHereForALaunchElsewhere(t *testing.T) {
	d := newRulesDesk(t)
	if rc, out, errw := d.call("hold", "--name", launchName, "--reason", "zebra crossing", "--program", "alpha"); rc != exitOK || out != "" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	d.starts("admitted\nreason\tzebra crossing\n")
	d.starts("admitted\nreason-held\t"+launchName+"\n", "--name", "far", "--reason-held", launchName)
	d.starts("admitted\nreason-held\t"+launchName+"\n", "--name", "far")
	t.Setenv(storeOverride, "")
	if rc, _, _ := d.call("hold", "--name", launchName, "--reason", "zebra crossing"); rc != exitFailed {
		t.Errorf("with no store: exit %d", rc)
	}
}

// core-rewrite REQ-G1.16: a launch sent to another host with nothing given is
// for what this host has on record, a reason's words staying here.
func TestALaunchSentElsewhereCarriesWhatItsWorkIsFor(t *testing.T) {
	d := newRulesDesk(t)
	carries := func(want, name, scope string) {
		t.Helper()
		rc, out, errw := d.call("carry", "--fleet", d.fleet, "--program", "alpha", "--name", name, "--scope", scope, "--dir", d.repo)
		if rc != exitOK || out != want {
			t.Errorf("%s, %s: exit %d, %q, %q, want %q", name, scope, rc, out, errw, want)
		}
	}
	carries("none\n", "w-1", "demo:task-3")
	d.starts("admitted\nreason\ttwo words\n", "--branch", taskBranch, "--dir", d.repo, "--reason", "two words")
	carries("carried\nreason-held\tw-2\n", "w-2", "demo:task-3")
	d.starts("admitted\nreason\ttwo words\n", "--name", "w-2")
	carries("none\n", "w-3", "demo:task-4")
	d.starts("admitted\ngoal\tfast-ci\n", "--name", "w-4", "--goal", "fast-ci")
	carries("carried\ngoal\tfast-ci\n", "w-4", "docs:fix")
	d.session("mc-alpha-worker-goal", "format\t1", "name\tmc-alpha-worker-goal", "state\tlaunched", "program\talpha", "kind\tworker", "goal\tcore-live")
	t.Setenv("PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-goal")
	carries("carried\ngoal\tcore-live\n", "w-5", "docs:fix")
	t.Setenv(storeOverride, "")
	if rc, out, _ := d.call("carry", "--fleet", d.fleet, "--name", "w-5", "--scope", "docs:fix", "--dir", d.repo); rc != exitFailed || out != "" {
		t.Errorf("with no store: exit %d, %q", rc, out)
	}
}

// core-rewrite REQ-G1.16: a purpose taken elsewhere is taken here, behind what
// this host has on record, and is not checked again.
func TestAPurposeCarriedHereIsTakenWhereThisHostHasNone(t *testing.T) {
	d := newRulesDesk(t)
	const goal, held = "admitted\ngoal\tspeed\n", "admitted\nreason-held\tw-0\n"
	d.starts(goal, "--name", "w-1", "--carried", "--goal", "speed")
	d.starts(goal, "--name", "w-1")
	d.refuses(`goal "speed" is not on the list`, "--name", "w-2", "--goal", "speed")
	d.starts(held, "--name", "w-2", "--carried", "--reason-held", "w-0")
	d.starts("admitted\ngoal\tfast-ci\n", "--name", "w-2", "--goal", "fast-ci")
	d.starts("admitted\ngoal\tfast-ci\n", "--name", "w-2", "--carried", "--reason-held", "w-0")
	d.goals("a b\n")
	d.starts(goal, "--name", "w-3", "--carried", "--goal", "speed")
	for _, bad := range [][]string{{"--carried"}, {"--carried", "--reason", "why"}, {"--carried", "--goal", "speed", "--reason", "why"}} {
		if rc, out, errw := d.judge(bad...); rc != exitUsage || out != "" {
			t.Errorf("%q: exit %d, %q, %q", bad, rc, out, errw)
		}
	}
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	if rc, out, errw := d.judge("--name", "w-4", "--carried", "--goal", "speed"); rc != exitOK || out != "off\ngoal\tspeed\n" {
		t.Errorf("off: exit %d, %q, %q", rc, out, errw)
	}
}

// core-rewrite REQ-G1.16: what a launch sent elsewhere was given is what this
// host has on record for its work, a goal where the list here holds it.
func TestWhatIsSentElsewhereIsOnRecordHere(t *testing.T) {
	d := newRulesDesk(t)
	answers := func(want string, code int, args ...string) {
		t.Helper()
		if rc, out, errw := d.call(args...); rc != code || out != want {
			t.Errorf("%q: exit %d, %q, %q, want %d, %q", args, rc, out, errw, code, want)
		}
	}
	carry := func(name, scope string) []string {
		return []string{"carry", "--fleet", d.fleet, "--name", name, "--scope", scope, "--dir", d.repo}
	}
	d.starts("admitted\nreason\ttwo words\n", "--branch", taskBranch, "--dir", d.repo, "--reason", "two words")
	answers("none\n", exitOK, "hold", "--name", "w-1", "--scope", "demo:task-3", "--dir", d.repo, "--goal", "fast-ci")
	answers("carried\ngoal\tfast-ci\n", exitOK, carry("w-9", "demo:task-3")...)
	answers("none\n", exitOK, "hold", "--name", "w-2", "--scope", "docs:fix", "--dir", d.repo, "--goal", "speed")
	answers("none\n", exitOK, carry("w-2", "docs:fix")...)
	answers("none\n", exitOK, "hold", "--name", "w-3", "--scope", "demo:task-3", "--dir", t.TempDir(), "--goal", "fast-ci")
	answers("carried\ngoal\tfast-ci\n", exitOK, carry("w-3", "docs:fix")...)
	answers("", exitOK, "hold", "--name", "w-4", "--scope", "demo:task-3", "--dir", d.repo, "--reason", "three words")
	answers("carried\nreason-held\tw-4\n", exitOK, carry("w-4", "demo:task-3")...)
	answers("", exitUsage, "hold", "--name", "w-5")
	if _, err := switchDB(t, d.storeDir).ExecContext(t.Context(), `CREATE TRIGGER unwritable BEFORE INSERT ON decisions BEGIN SELECT RAISE(ABORT, 'unwritable'); END`); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.call(carry("w-6", "demo:task-3")...); rc != exitHeld || !strings.HasPrefix(out, "refused\trefusing to launch w-6, ") || strings.Contains(out+errw, "three words") {
		t.Errorf("unwritten: exit %d, %q, %q", rc, out, errw)
	}
	answers("", exitFailed, "hold", "--name", "w-7", "--goal", "fast-ci")
}

// watches has a launch the switch let go seen by the trial.
func (d *rulesDesk) watches(more ...string) (stderr string) {
	d.t.Helper()
	rc, out, errw := d.call(append([]string{"watch", "--by", "launcher", "--fleet", d.fleet, "--program", "alpha", "--name", launchName, "--kind", "worker"}, more...)...)
	if rc != exitOK || out != "" {
		d.t.Errorf("%q: exit %d, %q, %q", more, rc, out, errw)
	}
	return errw
}

func TestASwitchThatIsOffHoldsNothing(t *testing.T) {
	d := newRulesDesk(t)
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	// An answer of off reads only the switch: neither the list, nor a brief, nor
	// the forge.
	d.script("config-get.sh", `[ "$2" != `+goalsKey+` ] || { echo read >"`+d.root+`/asked"; exit 6; }; exit 3`)
	d.starts("off\n", "--scope", "demo:task-3", "--brief", filepath.Join(d.root, "gone"))
	d.starts("off\ngoal\tspeed\n", "--goal", "speed", "--name", "other")
	d.starts("off\n", "--reason", " ")
	d.starts("off\n", "--by", "queue")
	if _, err := os.Lstat(filepath.Join(d.root, "asked")); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("off read the list: %v", err)
	}
	if seen, _ := d.shadowOf(launchrules.Slice.Name); seen != 0 {
		t.Errorf("an answer waited for the trial, which saw %d", seen)
	}
	if _, err := os.Lstat(filepath.Join(d.fleet, rulesMark)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("off left the mark: %v", err)
	}
	t.Setenv(storeOverride, "")
	d.starts("off\ngoal\tspeed\n", "--goal", "speed")
	if d.events() != "" {
		t.Errorf("raised %q", d.events())
	}
}

func TestALaunchTheSwitchLetGoIsWatched(t *testing.T) {
	d := newRulesDesk(t)
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	d.watches()
	d.watches("--reason", "two words", "--name", "other")
	d.watches("--by", "queue", "--name", "later", "--reason", "later")
	if seen, differs := d.shadowOf(launchrules.Slice.Name); seen != 2 || differs != "" {
		t.Errorf("the trial saw %d, differing on %q", seen, differs)
	}
	// The launcher's own call saw the launch it hands the offload's script.
	d.session(launchName, "format\t1", "name\t"+launchName, "state\tlaunching", "program\talpha", "kind\tworker")
	d.starts("off\nwatched\tby the launcher\ngoal\tspeed\n", "--by", "offload", "--goal", "speed")
	d.watches("--by", "offload")
	if seen, _ := d.shadowOf(launchrules.Slice.Name); seen != 2 {
		t.Errorf("the trial saw one launch twice")
	}
	if d.events() != "" {
		t.Errorf("raised %q", d.events())
	}
	// A replay's entry is gone once its launch has started.
	on := []string{"--branch", flightBranch, "--dir", d.repo}
	d.watches(append(on, "--reason", "its work", "--name", "first")...)
	d.watches(append(on, "--queued", "q1.00000001", "--scope", "docs:fix", "--name", "replay")...)
	if seen, differs := d.shadowOf(launchrules.Slice.Name); seen != 4 || differs != "" {
		t.Errorf("the trial saw %d, differing on %q", seen, differs)
	}
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.starts("admitted\nreason\ttwo words\n", "--name", "other")
	d.starts("admitted\nreason\tits work\n", "--name", "replay")
	d.refuses(noPurpose, "--name", "later")
	// A launch that started as the rules came into force keeps what it was for,
	// and is not in the trial.
	d.watches("--reason", "let go before", "--name", "third")
	d.starts("admitted\nreason\tlet go before\n", "--name", "third")
	if seen, _ := d.shadowOf(launchrules.Slice.Name); seen != 4 {
		t.Errorf("the trial saw a launch the rules decide")
	}
	t.Setenv(storeOverride, "")
	d.watches("--goal", "speed")
}

func TestABlankReasonIsNone(t *testing.T) {
	d := newRulesDesk(t)
	for _, blank := range []string{" ", "...", "\u3164"} {
		d.turnSlice(launchrules.Slice, store.SwitchOff)
		d.watches("--reason", blank)
		d.turnSlice(launchrules.Slice, store.SwitchOn)
		d.refuses(noPurpose)
		d.refuses(noPurpose, "--reason", blank)
		if rc, out, errw := d.call("hold", "--name", "x", "--reason", blank); rc != exitOK || out != "none\n" {
			t.Errorf("held %q: exit %d, %q, %q", blank, rc, out, errw)
		}
		d.refuses(noPurpose, "--name", "x")
	}
	d.session("mc-alpha-worker-blank", "format\t1", "name\tmc-alpha-worker-blank", "state\tlaunched", "program\talpha", "kind\tworker", "goal\t-", "reason\t ")
	t.Setenv("PLANWRIGHT_SESSION_HANDLE", "mc-alpha-worker-blank")
	d.refuses(noPurpose)
}

// What masking makes longer is kept to the length a row, an entry and the
// scripts take.
func TestAMaskedReasonKeepsToTheLimit(t *testing.T) {
	reason := strings.TrimSpace(strings.Repeat("é password=a1B2c3D4 ", 1000)[:launchrules.ReasonLimit-2])
	if n := len(redact.Text(reason)); n <= launchrules.ReasonLimit {
		t.Fatalf("fixture: masked it is %d bytes", n)
	}
	d := newRulesDesk(t)
	rc, out, errw := d.judge("--reason", reason)
	told, ok := strings.CutPrefix(out, "admitted\nreason\t")
	told = strings.TrimSuffix(told, "\n")
	if rc != exitOK || !ok || len(told) > launchrules.ReasonLimit || !utf8.ValidString(told) || strings.Contains(told, "a1B2c3D4") {
		t.Fatalf("exit %d, %d bytes, %q, %q", rc, len(told), out, errw)
	}
	d.starts("admitted\nreason\t" + told + "\n")
	const id = "q1.00000001"
	d.write(filepath.Join(d.fleet, "mission-control", "alpha", "usage", "queue", id, "entry"),
		"format\t1\nid\t"+id+"\naction\tlaunch\nkind\tworker\nscope\tdocs:fix\ngoal\t-\nreason\t"+told+"\n")
	d.starts("admitted\nreason\t"+told+"\n", "--queued", id, "--scope", "docs:fix", "--reason", told, "--name", "again")
}

// Once live here, a store that cannot say so was lost.
func TestTheRulesStandWhereTheirSwitchWasLost(t *testing.T) {
	d := newRulesDesk(t)
	d.refuses(noPurpose)
	if err := os.RemoveAll(d.storeDir); err != nil {
		t.Fatal(err)
	}
	d.refuses(noPurpose)
	t.Setenv(storeOverride, "")
	d.refuses("purpose could not be read")
}

// core-rewrite REQ-H1.4: the check of each refusal fails on the build that
// refuses nothing.
func TestTheRulesHoldNothingInABrokenBuild(t *testing.T) {
	d := layRules(t, compile(t, "planwright_allowall"))
	for _, by := range []string{"launcher", "flight", "offload"} {
		d.starts("admitted\n", "--by", by)
	}
	d.starts("admitted\ngoal\tspeed\n", "--goal", "speed", "--name", "other")
}

func TestALaunchThatMustBeLetThroughSpoilsTheTrial(t *testing.T) {
	d := newLaunchDesk(t)
	list := filepath.Join(d.root, "goals")
	d.write(list, "fast-ci\n")
	d.setting(goalsKey, list)
	watch := func() {
		t.Helper()
		var out, errw bytes.Buffer
		if rc := run(t.Context(), []string{"launch-rules", "watch", "--by", "launcher", "--fleet", d.fleet, "--name", launchName, "--kind", "worker"}, d.clk, &out, &errw); rc != exitOK || out.String() != "" {
			t.Fatalf("exit %d, %q, %q", rc, out.String(), errw.String())
		}
	}
	watch()
	if seen, differs := d.shadowOf(launchrules.Slice.Name); seen != 1 || differs != "" {
		t.Errorf("a refusal: saw %d, differing on %q", seen, differs)
	}
	was := launchCases
	t.Cleanup(func() { launchCases = was })
	launchCases = []launchrules.Case{{Name: "one the rules refuse", Facts: launchrules.Facts{Asked: true, Purpose: launchrules.Without, List: launchrules.ListRead}}}
	watch()
	if seen, differs := d.shadowOf(launchrules.Slice.Name); seen != 2 || differs != liveswitch.MustAllowRefusal {
		t.Errorf("one that must be let through: saw %d, differing on %q", seen, differs)
	}
	if _, err := rulesInForce(d.root)(t.Context(), launchrules.Slice.Name, ""); err == nil || !strings.Contains(err.Error(), "one the rules refuse") {
		t.Errorf("the turn judged its launches as let through: %v", err)
	}
	launchCases = was
	if rules, err := rulesInForce(d.root)(t.Context(), launchrules.Slice.Name, ""); err != nil || rules != "" {
		t.Errorf("the shipped launches: %q, %v", rules, err)
	}
}

func TestAThrownKillSwitchLiftsTheRules(t *testing.T) {
	d := newLaunchDesk(t)
	list := filepath.Join(d.root, "goals")
	d.write(list, "fast-ci\n")
	d.setting(goalsKey, list)
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	was := launchKilled
	launchKilled = func(context.Context, *store.Store) (bool, error) { return true, nil }
	t.Cleanup(func() { launchKilled = was })
	var out, errw bytes.Buffer
	if rc := run(t.Context(), []string{"launch-rules", "judge", "--by", "launcher", "--fleet", d.fleet, "--name", launchName, "--kind", "worker"}, d.clk, &out, &errw); rc != exitOK || out.String() != "off\n" {
		t.Errorf("exit %d, %q, %q", rc, out.String(), errw.String())
	}
}

// core-rewrite REQ-H1.5.
func TestTheRulesStayOffWithoutACleanWindow(t *testing.T) {
	passing(t, nil)
	d := newLaunchDesk(t)
	d.shadow()
	d.clk.Advance(100 * 24 * time.Hour)
	if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "evaluate", launchrules.Slice.Name, "--store", d.storeDir, "--root", repo(t)); !strings.Contains(out, launchrules.Slice.Name+": no change") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}
