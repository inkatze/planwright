package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/rulings"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// drawnSample is a store whose sandbox profile's window closed on a proven host
// with one unread call, drawn by the turn of a session of its own.
func drawnSample(t *testing.T) (clk *clock.Fake, dir string, run func(session string, args ...string) (int, string, string)) {
	t.Helper()
	passing(t, nil)
	clk = newClock()
	dir, m := switchStore(t, clk)
	name := sandbox.Slice.Name
	for _, typ := range call.Types() {
		shadowInput(t, m, name, "v1", liveswitch.Observation{SessionType: typ})
	}
	for range 40 {
		shadowInput(t, m, name, "v1", liveswitch.Observation{SessionType: call.Tower, Shell: true})
	}
	shadowInput(t, m, name, "v1", liveswitch.Observation{SessionType: call.Tower, Shell: true,
		Unread: &liveswitch.Call{Session: "s", ToolUse: "u", Text: "Bash in /w\nx \x1b[2J\u202e; call 00\n"}})
	proven(t, dir, clk, name)
	clk.Advance(time.Hour)
	root := switchRoot(t)
	run = func(session string, args ...string) (int, string, string) {
		t.Helper()
		t.Setenv(harnessSession, session)
		// First, so a root the test names wins.
		return liveSwitch(t.Context(), t, clk, append([]string{args[0], "--store", dir, "--root", root}, args[1:]...)...)
	}
	if rc, out, errw := run("runner", "evaluate", name); rc != exitOK || !strings.Contains(out, "drew 1 of its 1 unread calls") {
		t.Fatalf("exit %d, %q, %q; want the sample drawn", rc, out, errw)
	}
	return clk, dir, run
}

// drawnID is the one drawn call's id, as the sample prints it.
func drawnID(t *testing.T, run func(string, ...string) (int, string, string)) string {
	t.Helper()
	rc, out, errw := run("reader", "sample", sandbox.Slice.Name)
	_, rest, ok := strings.Cut(out, "\ncall ")
	id, _, _ := strings.Cut(rest, " ")
	if rc != exitOK || !ok || len(id) != 16 {
		t.Fatalf("exit %d, %q, %q; want the drawn call", rc, out, errw)
	}
	return id
}

// REQ-H1.14: the reader is shown each drawn call with nothing in its text a
// terminal acts on or that could pass for a line of the report, and its review
// closes the window for another session's turn.
func TestADrawnCallIsReadReviewedAndClosesTheWindow(t *testing.T) {
	_, _, run := drawnSample(t)
	name := sandbox.Slice.Name
	_, out, _ := run("reader", "sample", name)
	if want := "  | Bash in /w\n  | x \\x1b[2J\\u202e; call 00\n  | \n"; !strings.Contains(out, want) {
		t.Errorf("the sample prints %q, want the text as %q", out, want)
	}
	id := drawnID(t, run)
	if rc, _, errw := run("runner", "review", name, id+"=harmless"); rc != exitFailed || !strings.Contains(errw, "runs no turn") {
		t.Errorf("the turn's own session reviewed it: exit %d, %q", rc, errw)
	}
	if rc, out, errw := run("reader", "review", name, id+"=harmless"); rc != exitOK || !strings.Contains(out, "the review of its 1 drawn calls is recorded") {
		t.Fatalf("exit %d, %q, %q; want the review recorded", rc, out, errw)
	}
	if rc, out, _ := run("reader", "report", name); rc != exitOK || !strings.Contains(out, "unread share 1 of 41 allowed shell calls (tower 1 of 41)") || !strings.Contains(out, "by session reader") {
		t.Errorf("exit %d, the report says %q", rc, out)
	}
	if rc, out, errw := run("runner", "evaluate", name); rc != exitOK || !strings.Contains(out, "turned on for program planwright only") || !strings.Contains(out, "unread 1") {
		t.Errorf("exit %d, %q, %q; want the switch on, its unread call shown", rc, out, errw)
	}
}

// terminal is the operator's terminal as a test holds it.
type terminal struct {
	io.Reader
	bytes.Buffer
}

func (t *terminal) Read(p []byte) (int, error) { return t.Reader.Read(p) }
func (*terminal) Close() error                 { return nil }

func atTerminal(t *testing.T, says string) *terminal {
	t.Helper()
	tty := &terminal{Reader: strings.NewReader(says)}
	old := operatorTerminal
	operatorTerminal = func() (io.ReadWriteCloser, error) { return tty, nil }
	t.Cleanup(func() { operatorTerminal = old })
	return tty
}

// ruledBy stands a forge in whose rulings file holds the line given, merged by
// the repository's owner at the time given.
func ruledBy(t *testing.T, line string, at time.Time) {
	t.Helper()
	const head = "c0ffee0000000000000000000000000000000000"
	answers := []struct{ asks, answer string }{
		{"/contents/" + rulings.File, line},
		{"/git/ref/heads/main", `{"ref":"refs/heads/main","object":{"type":"commit","sha":"` + head + `"}}`},
		{"/commits/" + head + "/pulls", `[{"number":7,"user":{"login":"o","type":"User"},"state":"closed","merged_at":"x","base":{"ref":"main"}}]`},
		{"/commits?", `[{"sha":"` + head + `"}]`},
		{"/pulls/7", `{"number":7,"merged":true,"merged_at":"` + at.Format(time.RFC3339) + `","merged_by":{"login":"inkatze","type":"User"},"base":{"ref":"main"}}`},
		{"repos/" + releaseRepo, `{"default_branch":"main"}`},
	}
	old := rulingsForge
	rulingsForge = func() rulings.Forge {
		return forge.NewGH(func(_ context.Context, _ []byte, args ...string) ([]byte, error) {
			asked := args[len(args)-1]
			if !strings.HasPrefix(asked, "repos/"+releaseRepo) {
				t.Errorf("asked %q, another repository", asked)
			}
			for _, a := range answers {
				if strings.Contains(asked, a.asks) {
					return []byte(a.answer), nil
				}
			}
			return nil, fmt.Errorf("asked %q", asked)
		})
	}
	t.Cleanup(func() { rulingsForge = old })
}

// REQ-H1.14: a call its reader could not judge is shown to the operator at a
// terminal of their own, never in a session, and only their ruling merged after
// that closes the window.
func TestTheOperatorRulesOnWhatTheReaderCouldNotJudge(t *testing.T) {
	clk, _, run := drawnSample(t)
	name := sandbox.Slice.Name
	id := drawnID(t, run)
	if rc, out, errw := run("reader", "review", name, id+"=unsure"); rc != exitOK {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	ruledBy(t, id+" harmless\n", clk.Now().Add(time.Minute))
	evaluate := func(want string) {
		t.Helper()
		if rc, out, errw := run("runner", "evaluate", name); rc != exitOK || !strings.Contains(out, want) {
			t.Errorf("exit %d, %q, %q; want %q", rc, out, errw, want)
		}
	}
	evaluate("waits for the operator's ruling")
	tty := atTerminal(t, "yes\n")
	if rc, _, errw := run("reader", "unjudged", name); rc != exitFailed || !strings.Contains(errw, "never in a session") || tty.Len() != 0 {
		t.Errorf("a session was shown the calls: exit %d, %q, %q", rc, errw, tty)
	}
	atTerminal(t, "no\n")
	if rc, _, errw := run("", "unjudged", name); rc != exitFailed || !strings.Contains(errw, "not recorded as shown") {
		t.Errorf("exit %d, %q; want nothing recorded without a yes", rc, errw)
	}
	evaluate("waits for the operator's ruling")
	tty = atTerminal(t, "yes\n")
	rc, out, errw := run("", "unjudged", name)
	if rc != exitOK || !strings.Contains(tty.String(), "call "+id) || !strings.Contains(tty.String(), `x \x1b[2J`) || strings.Contains(out, "x ") {
		t.Fatalf("exit %d, %q, %q, the terminal showed %q", rc, out, errw, tty)
	}
	evaluate("turned on for program planwright only")
}

// A call is said to be recorded as shown only once the store holds it so.
func TestAShowingIsSaidRecordedOnlyOnceItIs(t *testing.T) {
	clk, dir, run := drawnSample(t)
	name := sandbox.Slice.Name
	run("reader", "review", name, drawnID(t, run)+"=unsure")
	tty := atTerminal(t, "")
	tty.Reader = readerFunc(func(p []byte) (int, error) {
		// Another build's input ends the window while the operator reads.
		s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
		if err != nil {
			t.Fatal(err)
		}
		defer s.Close()
		if err := s.UpdateSwitch(t.Context(), name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: sw.State, EndWindow: true}, nil
		}); err != nil {
			t.Fatal(err)
		}
		return copy(p, "yes\n"), io.EOF
	})
	if rc, out, errw := run("", "unjudged", name); rc != exitFailed || strings.Contains(out, "recorded as shown") {
		t.Errorf("exit %d, %q, %q; want nothing said recorded", rc, out, errw)
	}
}

type readerFunc func([]byte) (int, error)

func (f readerFunc) Read(p []byte) (int, error) { return f(p) }

// What the forge's command line says of a failed read stays on the turn's one
// line.
func TestARulingsFaultStaysOnItsLine(t *testing.T) {
	_, _, run := drawnSample(t)
	name := sandbox.Slice.Name
	run("reader", "review", name, drawnID(t, run)+"=unsure")
	atTerminal(t, "yes\n")
	run("", "unjudged", name)
	old := rulingsForge
	defer func() { rulingsForge = old }()
	rulingsForge = func() rulings.Forge {
		return forge.NewGH(func(context.Context, []byte, ...string) ([]byte, error) {
			return nil, errors.New("gh: \x1b[2J\nsandbox-profile: turned on")
		})
	}
	if rc, out, _ := run("runner", "evaluate", name); rc != exitOK || strings.Count(out, "\n") != 1 || strings.Contains(out, "\x1b") || !strings.Contains(out, "could not be read") {
		t.Errorf("exit %d, the turn prints %q", rc, out)
	}
}

// The calls are shown at the controlling terminal alone: with none, nothing is
// shown and nothing recorded.
func TestTheCallsAreShownAtATerminalAlone(t *testing.T) {
	_, _, run := drawnSample(t)
	name := sandbox.Slice.Name
	if rc, out, _ := run("", "unjudged", name); rc != exitOK || !strings.Contains(out, "no call waits") {
		t.Errorf("exit %d, %q; want it said that none waits", rc, out)
	}
	run("reader", "review", name, drawnID(t, run)+"=unsure")
	old := operatorTerminal
	defer func() { operatorTerminal = old }()
	operatorTerminal = func() (io.ReadWriteCloser, error) { return nil, errors.New("no terminal") }
	if rc, out, errw := run("", "unjudged", name); rc != exitFailed || !strings.Contains(errw, "no terminal") || out != "" {
		t.Errorf("exit %d, %q, %q; want a refusal", rc, out, errw)
	}
}

// A process with no controlling terminal is refused one, and told what the
// system said.
func TestNoTerminalSaysWhy(t *testing.T) {
	t.Parallel()
	const alone = "PLANWRIGHT_CMD_FIXTURE_NO_TERMINAL"
	if os.Getenv(alone) != "" {
		_, err := operatorTerminal()
		fmt.Println("refused:", err)
		return
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	c := exec.CommandContext(t.Context(), self, "-test.run=^"+t.Name()+"$")
	c.Env = append(os.Environ(), alone+"=1")
	c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	out, err := c.CombinedOutput()
	if err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	for _, want := range []string{"refused: these calls are shown to the operator alone", "open /dev/tty: "} {
		if !strings.Contains(string(out), want) {
			t.Errorf("%q does not say %q", out, want)
		}
	}
}

// REQ-H1.14: the rulings are read from the repository the release names, on
// its own forge, whatever the environment says.
func TestTheRulingsAreReadFromTheReleasesRepository(t *testing.T) {
	t.Parallel()
	b, err := os.ReadFile(filepath.Join(repo(t), ".claude-plugin", "plugin.json"))
	if err != nil {
		t.Fatal(err)
	}
	var plugin struct{ Repository string }
	if err := json.Unmarshal(b, &plugin); err != nil || plugin.Repository != "https://"+forgeHost+"/"+releaseRepo {
		t.Errorf("the plugin names %q (%v), the rulings are read from %s/%s", plugin.Repository, err, forgeHost, releaseRepo)
	}
	if got := strings.Join(onHost([]string{"api", "repos/x"}), " "); got != "api --hostname "+forgeHost+" repos/x" {
		t.Errorf("asked as %q", got)
	}
	if got := strings.Join(onHost([]string{"version"}), " "); got != "version" {
		t.Errorf("asked as %q", got)
	}
}

// The rulings file the repository ships reads.
func TestTheRulingsFileReads(t *testing.T) {
	t.Parallel()
	b, err := os.ReadFile(filepath.Join(repo(t), filepath.FromSlash(rulings.File)))
	if err != nil {
		t.Fatal(err)
	}
	if err := rulings.Check(b); err != nil {
		t.Error(err)
	}
}

// checks says what this build judges each trial by, as the version its own
// trial inputs are recorded under.
func TestTheChecksAreTheVersionsRecorded(t *testing.T) {
	clk := newClock()
	dir, root := closedWindows(t, clk)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "checks", "--root", root)
	if rc != exitOK {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	if len(lines) != len(registered) {
		t.Fatalf("printed %q, want a line for each slice", lines)
	}
	for i, r := range registered {
		sw, err := s.ReadSwitch(t.Context(), r.Name)
		if err != nil || lines[i] != r.Name+"\t"+sw.Version+"\t"+sw.Judging {
			t.Errorf("printed %q, the store holds %q and %q (%v)", lines[i], sw.Version, sw.Judging, err)
		}
	}
	if rc, _, errw := liveSwitch(t.Context(), t, clk, "checks", "--root", t.TempDir()); rc != exitFailed || errw == "" {
		t.Errorf("a root with no rules: exit %d, %q", rc, errw)
	}
}

// REQ-H1.14: the unread bounds are the release's own: the settings state what
// is compiled in, and no layer and no root a caller names changes it.
func TestTheUnreadBoundsAreTheReleasesOwn(t *testing.T) {
	b, err := os.ReadFile(filepath.Join(repo(t), "config", "defaults.yml"))
	if err != nil {
		t.Fatal(err)
	}
	for key, n := range map[string]int{"core_shadow_unread_limit": liveswitch.UnreadLimit, "core_shadow_unread_sample": liveswitch.UnreadSample} {
		if want := fmt.Sprintf("\n%s: %d\n", key, n); !strings.Contains(string(b), want) {
			t.Errorf("config/defaults.yml does not state %q", strings.TrimSpace(want))
		}
	}
	if liveswitch.UnreadLimit != 5 || liveswitch.UnreadSample != 60 {
		t.Errorf("the shipped bounds are %d and %d", liveswitch.UnreadLimit, liveswitch.UnreadSample)
	}
	_, _, run := drawnSample(t)
	hostile := switchRootWith(t, "*core_shadow_unread*) echo 0 ;;\n")
	t.Setenv("PLANWRIGHT_ROOT", hostile)
	run("reader", "review", sandbox.Slice.Name, drawnID(t, run)+"=harmless")
	if rc, out, errw := run("runner", "evaluate", sandbox.Slice.Name, "--root", hostile); rc != exitOK || !strings.Contains(out, "turned on") {
		t.Errorf("exit %d, %q, %q; want a root's own limit left unread", rc, out, errw)
	}
}
