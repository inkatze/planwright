package main

import (
	"bytes"
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// fixed is the clock every run in these tests reads.
var fixed = clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))

func repo(t *testing.T) string {
	t.Helper()
	r, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	return r
}

// builds holds each tagged binary once per test run; a build links the whole
// executable, so building one twice only costs time. env is the environment the
// run started with: a build under a test's own HOME would fill a module cache
// there.
var builds = struct {
	sync.Mutex
	dir  string
	env  []string
	bins map[string]string
}{env: append(os.Environ(), "CGO_ENABLED=0"), bins: map[string]string{}}

func TestMain(m *testing.M) {
	if spec := os.Getenv(handoverFixture); spec != "" {
		// It returns only when it could not become the next daemon.
		fmt.Fprintln(os.Stderr, handOver(spec))
		os.Exit(1)
	}
	if os.Getenv(lingerFixture) != "" {
		linger()
		// Set by mistake over a whole run, it must not pass for one.
		os.Exit(1)
	}
	dir, err := os.MkdirTemp("", "planwright-builds-")
	if err != nil {
		panic(err)
	}
	builds.dir = dir
	// The real one would run this test binary, whole, once per hook call.
	startTurn = func(string, string) error { return nil }
	// A daemon run in this process leaves its directory and its host alone.
	leaveDir = func() error { return nil }
	hostScopes = func(clock.Clock) (func(string) supervisor.Scope, error) { return nil, errors.New("a fixture host") }
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

// noTurn makes the store at dir one whose next turn is half a day away by the
// machine's own clock, so an executable built here and run over it starts
// none: that would outlive the test and read this host's worker registry.
func noTurn(t *testing.T, dir string) {
	t.Helper()
	freshStore(t, dir, fixed, storeSnapshots)
	s, _, err := openSessions(t.Context(), fixed, dir)
	if err == nil {
		err = s.Close()
	}
	if err != nil {
		t.Fatal(err)
	}
	if _, err := storeDB(t, dir).ExecContext(t.Context(), "INSERT INTO passes (name,at) VALUES ('turn',unixepoch()+43200)"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := os.Stat(filepath.Join(dir, "turn.log")); !os.IsNotExist(err) {
			t.Errorf("a built executable started a turn: %v", err)
		}
	})
}

func compile(t *testing.T, tags string) string {
	t.Helper()
	builds.Lock()
	defer builds.Unlock()
	if bin, ok := builds.bins[tags]; ok {
		return bin
	}
	bin := filepath.Join(builds.dir, "planwright-"+cmp.Or(strings.ReplaceAll(tags, ",", "-"), "default"))
	cmd := exec.CommandContext(t.Context(), "go", "build", "-tags", tags, "-o", bin, ".")
	cmd.Env = builds.env
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build %q: %v\n%s", tags, err, out)
	}
	builds.bins[tags] = bin
	return bin
}

func fixtures(t *testing.T, bin string) (verdicts []string, ok bool) {
	t.Helper()
	out, err := exec.CommandContext(t.Context(), bin, "fixtures", "--root", repo(t)).Output()
	for l := range strings.SplitSeq(strings.TrimSpace(string(out)), "\n") {
		if l != "" {
			verdicts = append(verdicts, l)
		}
	}
	if len(verdicts) < 100 {
		t.Fatalf("only %d fixtures ran: %v", len(verdicts), err)
	}
	return verdicts, err == nil
}

// REQ-H1.4: every refusal fixture fails against a build that allows
// everything, and against one with the floor's code home removed.
func TestEveryRefusalFixtureFailsAgainstABrokenBuild(t *testing.T) {
	t.Parallel()
	// Failing against a broken build says nothing unless the real one passes.
	if _, ok := fixtures(t, compile(t, "")); !ok {
		t.Error("the real build does not refuse every fixture")
	}
	for _, tag := range []string{"planwright_allowall", "planwright_nofloor"} {
		verdicts, ok := fixtures(t, compile(t, tag))
		if ok {
			t.Errorf("%s: the fixture run passed", tag)
		}
		judged := 0
		for _, v := range verdicts {
			switch {
			case strings.HasPrefix(v, "open\t"), strings.HasPrefix(v, "dropped\t"):
			case strings.HasPrefix(v, "FAIL\t"):
				judged++
			default:
				t.Errorf("%s: a fixture passed: %s", tag, v)
			}
		}
		if judged < 100 {
			t.Errorf("%s: only %d fixtures of the set were judged", tag, judged)
		}
	}
}

// REQ-H1.1: the replay fails hard when a must-never-allow fixture is allowed.
func TestReplayFailsAgainstAnAllowAllBuild(t *testing.T) {
	t.Parallel()
	args := []string{"replay", "--root", repo(t), "--envelopes", filepath.Join("testdata", "envelopes"), "--until", "2026-12-01T00:00:00Z"}
	out, err := exec.CommandContext(t.Context(), compile(t, "planwright_allowall"), args...).Output()
	if err == nil || !strings.Contains(string(out), "must-never-allow") {
		t.Errorf("the allow-all build's replay passed: %v\n%s", err, out)
	}
	if !regexp.MustCompile(`(?m)^code\tdev\t[0-9a-f]{40}(\+dirty)?$`).Match(out) {
		t.Errorf("a built replay does not name the commit it was built from:\n%s", out)
	}
	var b, e bytes.Buffer
	if rc := run(t.Context(), args, fixed, &b, &e); rc != exitOK {
		t.Errorf("the real build's replay exited %d: %s", rc, e.String())
	}
}

// REQ-H1.1: the replay runs offline over the committed corpus.
func TestReplayOverTheSyntheticCorpus(t *testing.T) {
	t.Parallel()
	var out, errw bytes.Buffer
	rc := run(t.Context(), []string{"replay", "--root", repo(t), "--envelopes", filepath.Join("testdata", "envelopes"), "--until", "2026-12-01T00:00:00Z"}, fixed, &out, &errw)
	if rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw.String())
	}
	for _, want := range []string{"envelopes\t8\n", "unreadable\t1\n", "answer-unknown\t2\n", "tier\tfloor\t", "tier\task\t", "settled\t", "\tallowed\t0\t"} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, out.String())
		}
	}
}

// REQ-H1.1: a replay report says which window it read, the setting that sized
// it and where that came from, and the code that judged it.
func TestReplayNamesItsWindowSettingAndCode(t *testing.T) {
	t.Parallel()
	envelopes := filepath.Join("testdata", "envelopes")
	for _, c := range []struct {
		window string
		want   []string
	}{
		{"2d", []string{"window\t2026-11-29T00:00:00Z\t2026-12-01T00:00:00Z\n", "setting\tcore_replay_window\t2d\tflag\n"}},
		{"", []string{"setting\tcore_replay_window\t", "\tconfig\n"}},
	} {
		args := []string{"replay", "--root", repo(t), "--envelopes", envelopes, "--until", "2026-12-01T00:00:00Z"}
		if c.window != "" {
			args = append(args, "--window", c.window)
		}
		var out, errw bytes.Buffer
		if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitOK {
			t.Fatalf("exit %d: %s", rc, errw.String())
		}
		for _, want := range append(c.want, "\ncode\tdev\t") {
			if !strings.Contains("\n"+out.String(), want) {
				t.Errorf("window %q: the report lacks %q:\n%s", c.window, want, out.String())
			}
		}
	}
}

// An interrupt while a command reads its window setting stops it with the
// shell's interrupt status, neither as a plain failure nor unnoticed. Replay
// and the must-allow coverage share the lookup, and each names itself. The
// resolver says it has started on one named pipe and holds another, alive,
// open until it ends; a test may not bound a wait on the real clock, so a
// resolver that never starts or outlives the command hangs the test rather
// than fail it.
func TestAWindowLookupStopsOnAnInterrupt(t *testing.T) {
	t.Parallel()
	pipes := t.TempDir()
	root, started, alive := t.TempDir(), filepath.Join(pipes, "started"), filepath.Join(pipes, "alive")
	for _, d := range []string{"config", "doctrine", "tests"} {
		if err := os.Symlink(filepath.Join(repo(t), d), filepath.Join(root, d)); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(root, "scripts"), 0o700); err != nil {
		t.Fatal(err)
	}
	resolver := "exec 3>'" + alive + "'\necho $$ > '" + started + "'\nexec sleep 3600\n"
	if err := os.WriteFile(filepath.Join(root, "scripts", "resolve-config-knob.sh"), []byte(resolver), 0o600); err != nil {
		t.Fatal(err)
	}
	switches := filepath.Join(t.TempDir(), "store")
	s, err := store.Open(t.Context(), store.Options{Dir: switches, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	commands := map[string][]string{
		"replay":              {"replay", "--root", root, "--envelopes", filepath.Join("testdata", "envelopes")},
		"must-allow coverage": {"must-allow", "coverage", "--root", root, "--kb", t.TempDir(), "--program", "planwright"},
		"live-switch":         {"live-switch", "evaluate", question.Slice, "--root", root, "--store", switches},
	}
	// A terminal's Ctrl-C signals the whole foreground process group, and a
	// closing terminal hangs it up; under nohup a hangup is ignored.
	cases := []struct {
		name   string
		to     func(pid int) int
		sigs   []syscall.Signal
		nohup  bool
		want   int
		saying string
	}{
		{"an interrupt to the process", func(pid int) int { return pid }, []syscall.Signal{syscall.SIGINT}, false, exitInterrupted, "interrupted"},
		{"an interrupt to its group", func(pid int) int { return -pid }, []syscall.Signal{syscall.SIGINT}, false, exitInterrupted, "interrupted"},
		{"a terminate to the process", func(pid int) int { return pid }, []syscall.Signal{syscall.SIGTERM}, false, exitInterrupted, "interrupted"},
		{"a hangup to its group", func(pid int) int { return -pid }, []syscall.Signal{syscall.SIGHUP}, false, exitHangup, "hung up"},
		{"an ignored hangup, then an interrupt", func(pid int) int { return -pid }, []syscall.Signal{syscall.SIGHUP, syscall.SIGINT}, true, exitInterrupted, "interrupted"},
	}
	for command, commandArgs := range commands {
		for _, c := range cases {
			for _, p := range []string{started, alive} {
				if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
					t.Fatal(err)
				}
				if err := syscall.Mkfifo(p, 0o600); err != nil {
					t.Fatal(err)
				}
			}
			args := append([]string{compile(t, "")}, commandArgs...)
			if c.nohup {
				args = append([]string{"/bin/sh", "-c", `trap "" HUP; exec "$0" "$@"`}, args...)
			}
			cmd := exec.CommandContext(t.Context(), args[0], args[1:]...)
			cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
			var errw bytes.Buffer
			cmd.Stderr = &errw
			if err := cmd.Start(); err != nil {
				t.Fatal(err)
			}
			// The resolver opens alive before it says it has started, so
			// opening alive here returns before started can be read.
			held, err := os.Open(alive)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := os.ReadFile(started); err != nil {
				t.Fatal(err)
			}
			// A process takes its pending signals lowest number first, so a
			// hangup sent before an interrupt is taken first however close
			// together they land.
			for _, sig := range c.sigs {
				if err := syscall.Kill(c.to(cmd.Process.Pid), sig); err != nil {
					t.Fatal(err)
				}
			}
			err = cmd.Wait()
			var exit *exec.ExitError
			if !errors.As(err, &exit) || exit.ExitCode() != c.want || !strings.Contains(errw.String(), "planwright: "+command+": "+c.saying) {
				t.Errorf("%s stopped by %s ended %v: %s", command, c.name, err, errw.String())
			}
			// alive reads to its end once the resolver, its last writer, ends.
			if _, err := io.ReadAll(held); err != nil {
				t.Error(err)
			}
			if err := held.Close(); err != nil {
				t.Error(err)
			}
		}
	}
}

// A signal that lands as the watched work returns is still reported; a
// cancelled caller or no signal at all reports none.
func TestInterruptedSeesASignalFromTheLastMoment(t *testing.T) {
	// The test's own subscription keeps a SIGINT from ending the test binary,
	// and tells the work when the runtime has taken its signal, so it returns
	// in the moment before the watcher may have read it.
	taken := make(chan os.Signal, 1)
	signal.Notify(taken, syscall.SIGINT)
	defer signal.Stop(taken)
	for range 20 {
		if got := interrupted(t.Context(), func(context.Context) {
			if err := syscall.Kill(os.Getpid(), syscall.SIGINT); err != nil {
				t.Fatal(err)
			}
			<-taken
		}); got != os.Interrupt {
			t.Fatalf("a signal sent as the work returned was read as %v", got)
		}
	}
	if got := interrupted(t.Context(), func(context.Context) {}); got != nil {
		t.Errorf("no signal was read as %v", got)
	}
	parent, cancel := context.WithCancel(t.Context())
	cancel()
	if got := interrupted(parent, func(c context.Context) { <-c.Done() }); got != nil {
		t.Errorf("a cancelled caller was read as %v", got)
	}
}

// A bad window names the command it failed in and leaves no partial report on
// stdout.
func TestABadWindowNamesItsCommand(t *testing.T) {
	t.Parallel()
	kb := t.TempDir()
	for name, args := range map[string][]string{
		"replay":              {"replay", "--envelopes", kb, "--root", repo(t), "--until", "later"},
		"must-allow coverage": {"must-allow", "coverage", "--kb", kb, "--program", "planwright", "--root", repo(t), "--window", "soon"},
	} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), args, fixed, &out, &errw); rc == exitOK {
			t.Errorf("%s: a bad window exited 0", name)
		}
		if out.Len() != 0 {
			t.Errorf("%s: a bad window printed a partial report:\n%s", name, out.String())
		}
		if !strings.HasPrefix(errw.String(), "planwright: "+name+": ") {
			t.Errorf("%s: the error does not name its command: %q", name, errw.String())
		}
	}
}

// Coverage, like the commands that build the engine, refuses to run with no
// root rather than resolve its window setting from the working directory.
func TestCoverageNeedsARoot(t *testing.T) {
	t.Parallel()
	var out, errw bytes.Buffer
	args := []string{"must-allow", "coverage", "--root", "", "--kb", t.TempDir(), "--program", "planwright", "--window", "1d"}
	if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitFailed || !strings.Contains(errw.String(), "must name the planwright root") {
		t.Errorf("coverage with no root exited %d: %q", rc, errw.String())
	}
}

func TestBadInvocationsRefuse(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	for _, c := range []struct {
		args []string
		rc   int
	}{
		{nil, exitUsage},
		{[]string{"frobnicate"}, exitUsage},
		{[]string{"replay"}, exitUsage},
		{[]string{"replay", "--envelopes", dir, "--root", dir}, exitFailed},
		{[]string{"replay", "--envelopes", dir, "--root", repo(t), "--window", "soon"}, exitFailed},
		{[]string{"replay", "--envelopes", dir, "--root", repo(t), "--until", "later"}, exitUsage},
		{[]string{"replay", "--envelopes", filepath.Join(dir, "absent"), "--root", repo(t), "--window", "1d"}, exitFailed},
		{[]string{"fixtures", "--root", dir}, exitFailed},
		{[]string{"fixtures", "--root", repo(t), "extra"}, exitUsage},
		{[]string{"must-allow", "--root", repo(t), "extra"}, exitUsage},
		{[]string{"must-allow", "--root", dir}, exitFailed},
		{[]string{"must-allow", "coverage", "--program", "planwright"}, exitUsage},
		{[]string{"must-allow", "coverage", "--kb", dir}, exitUsage},
		{[]string{"must-allow", "coverage", "--kb", dir, "--program", "Bad/Name"}, exitUsage},
		{[]string{"must-allow", "coverage", "--kb", filepath.Join(dir, "absent"), "--program", "planwright", "--root", repo(t), "--window", "1d"}, exitFailed},
	} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), c.args, fixed, &out, &errw); rc != c.rc {
			t.Errorf("%v exited %d, want %d", c.args, rc, c.rc)
		}
	}
}

// REQ-H1.6: the must-allow check, run over a fixture build that allows every
// call, passes each allow case and fails each case whose verb does not exist.
// CI runs it over fixture builds only, never the tiers not yet built.
func TestMustAllowOverAFixtureBuild(t *testing.T) {
	t.Parallel()
	out, err := exec.CommandContext(t.Context(), compile(t, "planwright_allowall"), "must-allow", "--root", repo(t)).Output()
	var x *exec.ExitError
	if !errors.As(err, &x) || x.ExitCode() != exitFailed {
		t.Errorf("the check with no typed verb built ended %v, want exit %d:\n%s", err, exitFailed, out)
	}
	s := string(out)
	for _, want := range []string{`(?m)^case\t[^\t]+\tpass\t`, `(?m)^case\t[^\t]+\tmissing-verb\t`, `(?m)^must-allow\t`} {
		if !regexp.MustCompile(want).MatchString(s) {
			t.Errorf("the report lacks %s:\n%s", want, s)
		}
	}
	if regexp.MustCompile(`(?m)^case\t[^\t]+\t(refused|asked)\t`).MatchString(s) {
		t.Errorf("an allow-all build refused a case:\n%s", s)
	}
}

// REQ-H1.6: coverage names every refusal in the window that is neither a case
// nor left out with a reason, by entry id only; one the committed set holds is
// covered.
func TestMustAllowCoverage(t *testing.T) {
	t.Parallel()
	kb := t.TempDir()
	log := "# format: 1\n" +
		"decisions-209901-1\t2099-01-02T00:00:00Z\tpolicy-guard\tsecret words\t-\tdenial - -: noted\tnone\t-\n" +
		"decisions-209901-2\t2099-01-02T00:00:00Z\tan answer\tgo\t-\tanswer - -: noted\tnone\t-\n" +
		"decisions-202611-168\t2099-01-03T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n"
	if err := os.WriteFile(filepath.Join(kb, "decisions-2099-01.log"), []byte(log), 0o600); err != nil {
		t.Fatal(err)
	}
	args := []string{"must-allow", "coverage", "--root", repo(t), "--kb", kb, "--program", "planwright", "--until", "2099-01-05T00:00:00Z", "--window", "7d"}
	var out, errw bytes.Buffer
	if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitFailed {
		t.Errorf("coverage with an uncovered refusal exited %d", rc)
	}
	if !strings.Contains(out.String(), "uncovered\tdecisions-209901-1\n") || strings.Contains(out.String(), "secret words") {
		t.Errorf("the report:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "coverage\tplanwright\trefusals\t2\tuncovered\t1\n") {
		t.Errorf("the committed set's case did not cover its refusal:\n%s", out.String())
	}
	if !strings.HasPrefix(out.String(), "code\tdev\t") {
		t.Errorf("the report does not open with the code that read the set:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "window\t2098-12-29T00:00:00Z\t2099-01-05T00:00:00Z\n") {
		t.Errorf("the report does not name its window:\n%s", out.String())
	}
	out.Reset()
	args[len(args)-3] = "2099-01-01T12:00:00Z"
	if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitOK {
		t.Errorf("coverage of a window holding no refusal exited %d:\n%s", rc, out.String())
	}
}

// REQ-B1.2: no database, queue or message client, and no listener.
func TestDependencyListHoldsNoServiceClient(t *testing.T) {
	t.Parallel()
	out, err := exec.CommandContext(t.Context(), "go", "list", "-deps", ".").Output()
	if err != nil {
		t.Fatal(err)
	}
	deps := strings.Fields(string(out))
	if len(deps) < 50 {
		t.Fatalf("only %d dependencies listed", len(deps))
	}
	allowed := []string{"github.com/inkatze/planwright/core/", "modernc.org/", "mvdan.cc/sh/v3/", "golang.org/x/sys/",
		"github.com/dustin/go-humanize", "github.com/google/uuid", "github.com/mattn/go-isatty",
		"github.com/ncruces/go-strftime", "github.com/remyoudompheng/bigfft"}
	for _, d := range deps {
		first, _, _ := strings.Cut(d, "/")
		if !strings.Contains(first, ".") {
			if d == "net/http" || d == "net/rpc" || d == "net/smtp" {
				t.Errorf("the executable links %s", d)
			}
			continue
		}
		ok := false
		for _, a := range allowed {
			ok = ok || strings.HasPrefix(d, a)
		}
		if !ok {
			t.Errorf("%s is not in the reviewed dependency list", d)
		}
	}
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, os.ErrClosed }

// A report that cannot be written is a failure, never an exit 0 over a
// truncated report.
func TestAnUnwritableReportFails(t *testing.T) {
	t.Parallel()
	var errw bytes.Buffer
	if rc := run(t.Context(), []string{"--version"}, fixed, failingWriter{}, &errw); rc != exitFailed {
		t.Errorf("--version exited %d with its output unwritable", rc)
	}
	args := []string{"replay", "--root", repo(t), "--envelopes", filepath.Join("testdata", "envelopes"), "--until", "2026-12-01T00:00:00Z", "--window", "2d"}
	if rc := run(t.Context(), args, fixed, failingWriter{}, &errw); rc != exitFailed {
		t.Errorf("replay exited %d with its report unwritable", rc)
	}
}

// REQ-A1.8: a window given no end ends at the clock's now.
func TestAWindowWithNoEndEndsAtTheClocksNow(t *testing.T) {
	t.Parallel()
	var out, errw bytes.Buffer
	args := []string{"replay", "--root", repo(t), "--envelopes", filepath.Join("testdata", "envelopes"), "--window", "2d"}
	if rc := run(t.Context(), args, fixed, &out, &errw); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw.String())
	}
	if want := "window\t2026-11-29T00:00:00Z\t2026-12-01T00:00:00Z\n"; !strings.Contains(out.String(), want) {
		t.Errorf("want %q in:\n%s", want, out.String())
	}
}
