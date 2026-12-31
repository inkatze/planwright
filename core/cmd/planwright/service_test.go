package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// serviceSetup is a host for service mode: a store in a core's data home, a
// root whose scripts answer the settings and record each push, and a clock.
type serviceSetup struct {
	home, store, root, pushes string
	clk                       *clock.Fake
}

func newService(t *testing.T) serviceSetup {
	t.Helper()
	//nolint:usetesting // a socket's path must be short, which t.TempDir's is not on macOS
	dir, err := os.MkdirTemp("/tmp", "pw-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	dir = resolved(t, dir)
	h := serviceSetup{home: filepath.Join(dir, "core"), store: filepath.Join(dir, "core", "store"), pushes: filepath.Join(dir, "pushes"), clk: newClock()}
	// The first arm refuses a host-wide setting read with a checkout's layers.
	h.root = switchRootWith(t, `*mission_control_*|*core_service_*|*core_delivery_*|*core_redelivery_*)
  [ "${PLANWRIGHT_REPO_ROOT:-}" = none ] || exit 4
  case "$*" in
  *escalation_window*) echo 15m ;;
  *globlist*) echo none ;;
  *core_service_*) echo 1h ;;
  *) echo 5s ;;
  esac ;;
*_max_age*|*core_snapshot_interval*) echo 1h ;;
`)
	h.root = resolved(t, h.root)
	for name, body := range map[string]string{
		"fleet-attention.sh":              "printf '%s|' \"$@\" >>'" + h.pushes + "'\n",
		"resolve-installed-roots.sh":      "printf '%s\\n' \"$2\"\n",
		"resolve-notification-channel.sh": "echo push\n",
	} {
		writeFile(t, filepath.Join(h.root, "scripts", name), body)
	}
	if err := os.Symlink(filepath.Join(repo(t), "config"), filepath.Join(h.root, "config")); err != nil {
		t.Fatal(err)
	}
	freshStore(t, h.store, h.clk, 1)
	return h
}

func (h serviceSetup) open(t *testing.T, f func(*store.Store)) {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: h.store, BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: h.clk})
	if err != nil {
		t.Fatal(err)
	}
	f(s)
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
}

// run runs one command over the setup's store and root.
func (h serviceSetup) run(t *testing.T, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), append(args, "--store", h.store, "--root", h.root), h.clk, &o, &e)
	return rc, o.String(), e.String()
}

func (h serviceSetup) hook(t *testing.T, input string) (rc int, out, errw string) {
	t.Helper()
	feed(strings.NewReader(input), func() { rc, out, errw = h.run(t, "hook", "pretooluse") })
	return rc, out, errw
}

// allow enables service mode on the operator's record.
func (h serviceSetup) allow(t *testing.T) {
	t.Helper()
	approval(t, h.store, "yes", store.ActHostEnable, store.CapabilityService, "c0ffee", h.clk.Now())
	rc, out, errw := h.run(t, "host", "enable", "service", "--approval", "yes", "--commit", "c0ffee")
	if rc != exitOK {
		t.Fatalf("host enable: exit %d: %s", rc, errw)
	}
	// The operator is told which install the unit will start.
	if want := "host\tservice\tenabled\t" + h.root + "\n"; out != want {
		t.Errorf("host enable said %q, want %q", out, want)
	}
}

// goLive turns service mode's switch on, for the service mode of this build.
func (h serviceSetup) goLive(t *testing.T) {
	t.Helper()
	h.open(t, func(s *store.Store) {
		err := s.UpdateSwitch(t.Context(), service.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: store.SwitchOn, Version: "code " + service.Code}, nil
		})
		if err != nil {
			t.Fatal(err)
		}
	})
}

type served struct {
	rc   int
	errw string
}

// serve runs the daemon until it, or the test, ends.
func (h serviceSetup) serve(t *testing.T) (ended <-chan served) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.WithoutCancel(t.Context()))
	r, w := io.Pipe()
	over := make(chan served, 1)
	done := make(chan struct{})
	go func() {
		defer close(done)
		var e bytes.Buffer
		rc := run(ctx, []string{"service", "run", "--store", h.store, "--root", h.root}, h.clk, w, &e)
		w.CloseWithError(errors.New(e.String()))
		over <- served{rc, e.String()}
	}()
	t.Cleanup(func() { cancel(); <-done })
	line, err := bufio.NewReader(r).ReadString('\n')
	if err != nil {
		t.Fatalf("the daemon did not start: %v", err)
	}
	if want := "serving\t" + version + "\t" + h.root + "\n"; line != want {
		t.Errorf("the daemon said %q, want %q", line, want)
	}
	// It answers once it has read its settings, which a clock moved sooner
	// would cut short.
	if _, err := service.Ask(t.Context(), fixed, h.store, time.Minute, service.Request{Op: service.OpStatus}); err != nil {
		t.Fatal(err)
	}
	return over
}

func (h serviceSetup) pushed(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(h.pushes)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	return string(b)
}

// REQ-B1.4: a host without the operator's yes refuses to enable service mode
// and to run the daemon; the yes is an approval record naming both.
func TestServiceModeNeedsTheOperatorsYes(t *testing.T) {
	t.Parallel()
	h := newService(t)
	current := filepath.Join(h.home, currentName)
	approval(t, h.store, "kill", store.ActKillSwitch, store.KillSwitchTarget, "c0ffee", h.clk.Now())
	approval(t, h.store, "off", store.ActHostDisable, store.CapabilityService, "c0ffee", h.clk.Now())
	for name, args := range map[string][]string{
		"no record":          {"--commit", "c0ffee"},
		"an unknown record":  {"--approval", "none", "--commit", "c0ffee"},
		"another act's":      {"--approval", "kill", "--commit", "c0ffee"},
		"the withdrawal's":   {"--approval", "off", "--commit", "c0ffee"},
		"another commit":     {"--approval", "yes", "--commit", "beef"},
		"with no commit set": {"--approval", "yes"},
	} {
		if rc, out, errw := h.run(t, append([]string{"host", "enable", "service"}, args...)...); rc != exitFailed || out != "" || errw == "" {
			t.Errorf("%s: exit %d, %q, %q; want a refusal", name, rc, out, errw)
		}
	}
	if _, err := os.Lstat(current); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a refused enabling left %s: %v", current, err)
	}
	rc, out, errw := h.run(t, "service", "run")
	if rc != exitOff || out != "" || !strings.Contains(errw, "host enable service") {
		t.Fatalf("the daemon started with no yes: exit %d, %q, %q", rc, out, errw)
	}
	h.allow(t)
	if at, err := os.Readlink(current); err != nil || at != h.root {
		t.Errorf("the unit's link names %q, %v; want %s", at, err, h.root)
	}
	h.serve(t)
}

// Withdrawing the yes takes the unit's link away and stops the daemon.
func TestWithdrawingTheYesStopsTheDaemon(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.allow(t)
	ended := h.serve(t)
	if rc, _, errw := h.run(t, "host", "disable", "service", "--approval", "off", "--commit", "c0ffee"); rc != exitFailed || errw == "" {
		t.Errorf("disabled with no record: exit %d, %q", rc, errw)
	}
	approval(t, h.store, "off", store.ActHostDisable, store.CapabilityService, "c0ffee", h.clk.Now())
	if rc, out, errw := h.run(t, "host", "disable", "service", "--approval", "off", "--commit", "c0ffee"); rc != exitOK || out != "host\tservice\tdisabled\n" {
		t.Fatalf("disable: exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(h.home, currentName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the unit's link is still there: %v", err)
	}
	// One made again behind the withdrawal goes with the daemon.
	h.link(t)
	if e := h.last(ended); e.rc != exitOff || !strings.Contains(e.errw, "disabled") {
		t.Errorf("the daemon ended with exit %d, %q", e.rc, e.errw)
	}
	h.unlinked(t, "after the daemon stopped")
}

// last moves the clock until the daemon ends.
func (h serviceSetup) last(ended <-chan served) served {
	for {
		select {
		case e := <-ended:
			return e
		default:
			h.clk.Advance(time.Minute)
		}
	}
}

// REQ-B1.4: a daemon whose yes is withdrawn ends with the exit its unit does
// not start it again on, though something else is in the link's place.
func TestAWithdrawnYesKeepsItsExit(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.allow(t)
	ended := h.serve(t)
	approval(t, h.store, "off", store.ActHostDisable, store.CapabilityService, "c0ffee", h.clk.Now())
	if rc, _, errw := h.run(t, "host", "disable", "service", "--approval", "off", "--commit", "c0ffee"); rc != exitOK {
		t.Fatalf("disable: exit %d, %q", rc, errw)
	}
	writeFile(t, filepath.Join(h.home, currentName), "mine")
	if e := h.last(ended); e.rc != exitOff || !strings.Contains(e.errw, "disabled") || !strings.Contains(e.errw, "not a link") {
		t.Errorf("the daemon ended with exit %d, %q", e.rc, e.errw)
	}
}

// link leaves the unit's link behind on a host with no yes.
func (h serviceSetup) link(t *testing.T) {
	t.Helper()
	if err := os.Symlink(h.root, filepath.Join(h.home, currentName)); err != nil {
		t.Fatal(err)
	}
}

func (h serviceSetup) unlinked(t *testing.T, when string) {
	t.Helper()
	if at, err := os.Readlink(filepath.Join(h.home, currentName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("%s the unit's link names %q, %v", when, at, err)
	}
}

func (h serviceSetup) linked(t *testing.T, when string) {
	t.Helper()
	if at, err := os.Readlink(filepath.Join(h.home, currentName)); err != nil || at != h.root {
		t.Errorf("%s the unit's link names %q, %v; want %s", when, at, err, h.root)
	}
}

// meanwhile has f happen once a starting daemon has read the operator's yes.
func (h serviceSetup) meanwhile(t *testing.T, f func()) {
	t.Helper()
	none := hostScopes
	t.Cleanup(func() { hostScopes = none })
	hostScopes = func(clk clock.Clock) (func(string) supervisor.Scope, error) {
		hostScopes = none
		f()
		return none(clk)
	}
}

// REQ-B1.4: the unit's link stands for the operator's yes, so with none a
// daemon makes none and takes away one it finds.
func TestTheUnitsLinkGoesWithTheYes(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.link(t)
	if rc, _, errw := h.run(t, "service", "run"); rc != exitOff {
		t.Errorf("with no yes: exit %d, %q", rc, errw)
	}
	h.unlinked(t, "with no yes")
	h.open(t, func(s *store.Store) {
		if err := linkAllowed(t.Context(), s, h.home, h.root); err != nil {
			t.Errorf("with no yes to link for: %v", err)
		}
	})
	h.unlinked(t, "with the yes read again")
	h.allow(t)
	if err := dropCurrent(h.home); err != nil {
		t.Fatal(err)
	}
	h.serve(t)
	if at, err := os.Readlink(filepath.Join(h.home, currentName)); err != nil || at != h.root {
		t.Errorf("a daemon with the yes links %q, %v", at, err)
	}
}

type sayer func(string)

func (s sayer) Write(b []byte) (int, error) { s(string(b)); return len(b), nil }

// REQ-B1.4: a yes withdrawn while the daemon starts leaves it nothing to link
// for, and the daemon ends.
func TestAYesWithdrawnAsTheDaemonStartsIsNotLinkedFor(t *testing.T) {
	h := newService(t)
	h.allow(t)
	approval(t, h.store, "off", store.ActHostDisable, store.CapabilityService, "c0ffee", h.clk.Now())
	h.meanwhile(t, func() {
		if rc, _, errw := h.run(t, "host", "disable", "service", "--approval", "off", "--commit", "c0ffee"); rc != exitOK {
			t.Errorf("disable: exit %d, %q", rc, errw)
		}
	})
	said := ""
	var errw bytes.Buffer
	rc := run(t.Context(), []string{"service", "run", "--store", h.store, "--root", h.root}, h.clk, sayer(func(line string) {
		said += line
		h.unlinked(t, "as the daemon serves")
	}), &errw)
	if rc != exitOff || !strings.HasPrefix(said, "serving\t") {
		t.Errorf("the daemon said %q and ended with exit %d, %q", said, rc, errw.String())
	}
}

// A file the core did not make is not replaced by the unit's link.
func TestTheUnitsLinkReplacesNoFile(t *testing.T) {
	t.Parallel()
	h := newService(t)
	writeFile(t, filepath.Join(h.home, currentName), "mine")
	for name, err := range map[string]error{"pointing": pointCurrent(h.home, h.root), "dropping": dropCurrent(h.home)} {
		if err == nil {
			t.Errorf("%s it took a file that is no link", name)
		}
	}
	if b, err := os.ReadFile(filepath.Join(h.home, currentName)); err != nil || string(b) != "mine" {
		t.Errorf("the file reads %q, %v", b, err)
	}
}

// REQ-B1.4: a host whose link cannot be made is not enabled, and the
// operator's record is still there to use once it can. A refused record leaves
// no part of a link.
func TestAHostThatCannotBeLinkedSpendsNoRecord(t *testing.T) {
	t.Parallel()
	h := newService(t)
	enable := []string{"host", "enable", "service", "--approval", "yes", "--commit", "c0ffee"}
	left := func() []string {
		t.Helper()
		got, err := filepath.Glob(filepath.Join(h.home, currentName+"*"))
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	if rc, _, _ := h.run(t, enable...); rc != exitFailed || len(left()) != 0 {
		t.Errorf("with no record: exit %d, leaving %q", rc, left())
	}
	approval(t, h.store, "yes", store.ActHostEnable, store.CapabilityService, "c0ffee", h.clk.Now())
	at := filepath.Join(h.home, currentName)
	writeFile(t, at, "mine")
	if rc, out, errw := h.run(t, enable...); rc != exitFailed || out != "" || !strings.Contains(errw, "not a link") {
		t.Errorf("over a file: exit %d, %q, %q", rc, out, errw)
	}
	h.open(t, func(s *store.Store) {
		if yes, err := s.Capability(t.Context(), store.CapabilityService); err != nil || yes.Enabled {
			t.Errorf("a host with no link is enabled: %+v, %v", yes, err)
		}
	})
	if err := os.Remove(at); err != nil {
		t.Fatal(err)
	}
	if rc, _, errw := h.run(t, enable...); rc != exitOK {
		t.Errorf("the record was spent: exit %d, %q", rc, errw)
	}
	if got := left(); !slices.Equal(got, []string{at}) {
		t.Errorf("the enabling left %q", got)
	}
}

func TestTheServiceCommandsAreChecked(t *testing.T) {
	t.Parallel()
	h := newService(t)
	for _, args := range [][]string{{"service"}, {"service", "start"}, {"service", "run", "now"}, {"host"}, {"host", "enable"},
		{"host", "install", "service"}, {"host", "enable", "sandbox"}, {"host", "enable", "service", "sandbox"}, {"doctor", "host", "all"}} {
		if rc, out, errw := h.run(t, args...); rc != exitUsage || out != "" || !strings.Contains(errw, "usage: planwright") {
			t.Errorf("%q: exit %d, %q, %q", args, rc, out, errw)
		}
	}
	empty := h
	empty.store = filepath.Join(t.TempDir(), "store")
	for _, args := range [][]string{{"service", "run"}, {"host", "enable", "service", "--approval", "yes", "--commit", "c0ffee"}} {
		if rc, _, errw := empty.run(t, args...); rc != exitFailed || errw == "" {
			t.Errorf("%q over no store: exit %d, %q", args, rc, errw)
		}
	}
	if _, err := os.Lstat(empty.store); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a refused command made a store: %v", err)
	}
}

// suites are the engine's refusal fixtures and the must-allow cases, the
// verbs' among them, as payloads of sessions the store holds a row for.
func suites(t *testing.T, s *store.Store) []string {
	t.Helper()
	rows := map[string]string{}
	var out []string
	add := func(row *call.Session, c call.Call) {
		b, err := json.Marshal(row)
		if err != nil {
			t.Fatal(err)
		}
		id, ok := rows[string(b)]
		if !ok {
			id = fmt.Sprintf("fixture-%d", len(rows))
			rows[string(b)] = id
			row.ID = id
			if err := s.PutSession(t.Context(), *row); err != nil {
				t.Fatal(err)
			}
		}
		p, err := json.Marshal(map[string]any{"session_id": id, "hook_event_name": "PreToolUse", "tool_name": c.Tool,
			"tool_use_id": fmt.Sprintf("toolu_%d", len(out)), "cwd": c.Cwd, "tool_input": c.Input})
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, string(p))
	}
	fixtures, err := corpus.Load(repo(t))
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range fixtures {
		add(f.Session(), f.Call)
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range cases {
		row := corpus.Row()
		row.Type = c.Session
		add(row, c.Call)
	}
	return out
}

// sampled is how many fixtures pass for each one run through the whole hook
// command, which opens the store anew at every call.
const sampled = 10

// REQ-B1.3: the daemon decides every fixture as the hook does on its own, and
// the hook's own comparison, which the live switch waits on, says so.
func TestBothModesDecideAlike(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.allow(t)
	var payloads []string
	h.open(t, func(s *store.Store) { payloads = suites(t, s) })
	if len(payloads) < 100 {
		t.Fatalf("only %d fixtures", len(payloads))
	}
	h.serve(t)
	outcomes := map[string]int{}
	hooked := 0
	h.open(t, func(s *store.Store) {
		p, err := readPlace(t.Context(), h.clk, h.root, h.store)
		if err != nil {
			t.Fatal(err)
		}
		direct := p.judge(h.clk, s, h.root)
		for i, payload := range payloads {
			mine, err := direct(t.Context(), []byte(payload))
			if err != nil {
				t.Fatalf("%s: %v", payload, err)
			}
			res, err := service.Ask(t.Context(), h.clk, h.store, time.Second, service.Request{Op: service.OpHook, Hook: []byte(payload)})
			if err != nil {
				t.Fatalf("%s: %v", payload, err)
			}
			if mine.Check == "" || *res.Decision != mine {
				t.Errorf("%s: decided %+v directly and %+v by the daemon", payload, mine, *res.Decision)
			}
			outcomes[string(mine.Outcome)]++
			if i%sampled != 0 {
				continue
			}
			hooked++
			if rc, out, errw := h.hook(t, payload); rc != exitOK || out != "" || errw != "" {
				t.Fatalf("%s: exit %d, %q, %q", payload, rc, out, errw)
			}
			lines := logLines(t, h.store)
			var e store.DecisionEntry
			if err := json.Unmarshal([]byte(lines[len(lines)-1]), &e); err != nil {
				t.Fatal(err)
			}
			if got := decisionOf(e, h.root, "rules"); got.Outcome != mine.Outcome || got.Tier != mine.Tier || got.Class != mine.Class || got.Digest != mine.Digest || got.Session != mine.Session {
				t.Errorf("%s: the hook logged %+v, want %+v", payload, got, mine)
			}
		}
	})
	// One answer to everything would agree with itself.
	if outcomes["allow"] == 0 || outcomes["deny"] == 0 || outcomes["ask"] == 0 {
		t.Errorf("the suites were decided %v", outcomes)
	}
	if n, differs := h.trial(t); n != hooked || differs != 0 {
		t.Errorf("the trial saw %d calls, %d of them decided differently; want %d and none", n, differs, hooked)
	}
}

// trial is what service mode's open shadow window holds.
func (h serviceSetup) trial(t *testing.T) (calls, differing int) {
	t.Helper()
	err := storeDB(t, h.store).QueryRowContext(t.Context(), `SELECT coalesce(sum(seen),0), coalesce(sum(CASE WHEN differs<>'' THEN seen ELSE 0 END),0)
		FROM shadow_tallies WHERE window IN (SELECT id FROM shadow_windows WHERE slice=?)`, service.Slice.Name).Scan(&calls, &differing)
	if err != nil {
		t.Fatal(err)
	}
	return calls, differing
}

const lsCall = `{"session_id":"w1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"toolu_1","cwd":"/w/unit","tool_input":{"command":"ls"}}`

// overdue leaves worker w1's prompt unanswered past its timer, in a store
// with no mission control to own it.
func (h serviceSetup) overdue(t *testing.T) {
	t.Helper()
	h.open(t, func(s *store.Store) {
		if err := s.LaunchSession(t.Context(), store.Session{ID: "w1", Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{Root: "/old"}); err != nil {
			t.Fatal(err)
		}
		if _, err := s.Raise(t.Context(), store.Routing{Timer: 15 * time.Minute, Redeliver: time.Minute}, "p1", store.KindPrompt, "w1", "may I?"); err != nil {
			t.Fatal(err)
		}
	})
	h.clk.Advance(16 * time.Minute)
}

func (h serviceSetup) item(t *testing.T, id string) (it store.Item) {
	t.Helper()
	h.open(t, func(s *store.Store) {
		var err error
		if it, err = s.Item(t.Context(), id); err != nil {
			t.Fatal(err)
		}
	})
	return it
}

func (h serviceSetup) rootOf(t *testing.T, id string) (root string) {
	t.Helper()
	h.open(t, func(s *store.Store) {
		roots, err := s.SessionRoots(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		root = roots[id]
	})
	return root
}

// REQ-E1.15: with no daemon, the next core call fires the timers due.
func TestDirectModeFiresTimersAtTheNextCall(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.goLive(t)
	h.overdue(t)
	if rc, out, errw := h.hook(t, lsCall); rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	if got := h.pushed(t); !strings.HasPrefix(got, "notify|") || !strings.Contains(got, "|--key|inbox-") || strings.Contains(got, "may I?") {
		t.Errorf("the seam was given %q", got)
	}
	if it := h.item(t, "p1"); it.State != "delivered" {
		t.Errorf("the prompt is %+v", it)
	}
	if got := h.rootOf(t, "w1"); got != h.root {
		t.Errorf("the session's root is recorded as %q, want %s", got, h.root)
	}
	before := h.pushed(t)
	if rc, _, errw := h.hook(t, lsCall); rc != exitOK || errw != "" || h.pushed(t) != before {
		t.Errorf("the next call pushed again: exit %d, %q, %q", rc, errw, h.pushed(t))
	}
}

// While a daemon serves, its turn is the one that runs: a hook takes none.
func TestAHookLeavesTheInboxToTheDaemon(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.goLive(t)
	h.overdue(t)
	h.stub(t, `{"status":{"live":true}}`)
	if rc, _, errw := h.hook(t, lsCall); rc != exitOK || errw != "" {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	if it := h.item(t, "p1"); it.State != "queued" || h.pushed(t) != "" {
		t.Errorf("the prompt is %+v and the seam was given %q", it, h.pushed(t))
	}
	if got := h.rootOf(t, "w1"); got != h.root {
		t.Errorf("the session's root is recorded as %q, want %s", got, h.root)
	}
}

// A daemon the switch is not on for, one of an older service mode, carries no
// one's inbox, so the hook still takes its turn.
func TestAHookGoesOnBesideADaemonThatIsNotLive(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.goLive(t)
	h.overdue(t)
	h.stub(t, `{"status":{"live":false}}`)
	if rc, _, errw := h.hook(t, lsCall); rc != exitOK || errw != "" {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	if h.pushed(t) == "" {
		t.Error("an overdue prompt waits on a daemon that carries nothing")
	}
}

// stub serves the store's socket with a daemon that gives every call the one
// answer.
func (h serviceSetup) stub(t *testing.T, answer string) {
	t.Helper()
	ln, err := service.Listen(t.Context(), h.store)
	if err != nil {
		t.Fatal(err)
	}
	over := make(chan struct{})
	go func() {
		defer close(over)
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			_, _ = c.Write([]byte(answer))
			_ = c.Close()
		}
	}()
	t.Cleanup(func() { ln.Close(); <-over })
}

// REQ-H1.5: as merged the switch is off, and a hook with no daemon neither
// answers, delivers, pushes nor records anything for service mode.
func TestWithTheSwitchOffAHookChangesNothing(t *testing.T) {
	t.Parallel()
	for name, live := range map[string]bool{"off": false, "on for another service mode": true} {
		h := newService(t)
		h.overdue(t)
		if live {
			h.open(t, func(s *store.Store) {
				if err := s.UpdateSwitch(t.Context(), service.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
					return &store.SwitchWrite{State: store.SwitchOn, Version: "code of another build"}, nil
				}); err != nil {
					t.Fatal(err)
				}
			})
		}
		if rc, out, errw := h.hook(t, lsCall); rc != exitOK || out != "" || errw != "" {
			t.Fatalf("%s: exit %d, %q, %q", name, rc, out, errw)
		}
		if it := h.item(t, "p1"); it.State != "queued" || it.Attempts != 0 || h.pushed(t) != "" {
			t.Errorf("%s: the prompt is %+v and the seam was given %q", name, it, h.pushed(t))
		}
		if got := h.rootOf(t, "w1"); got != "/old" {
			t.Errorf("%s: the session's root became %q", name, got)
		}
		if n, _ := h.trial(t); n != 0 {
			t.Errorf("%s: %d calls joined a trial with no daemon", name, n)
		}
		if _, err := os.Lstat(filepath.Join(h.store, "settings-service")); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s: service mode's settings were read: %v", name, err)
		}
	}
}

// A daemon that answers wrongly or not at all is a note on stderr: the call
// is answered and logged as with none.
func TestADaemonsTroubleFailsNoHook(t *testing.T) {
	t.Parallel()
	h := newService(t)
	h.stub(t, "{}")
	rc, out, errw := h.hook(t, lsCall)
	if rc != exitOK || out != "" || !strings.Contains(errw, "service mode, which changes no answer") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if n := len(logLines(t, h.store)); n != 1 {
		t.Errorf("%d calls were logged, want 1", n)
	}
	if n, _ := h.trial(t); n != 0 {
		t.Errorf("%d calls joined the trial", n)
	}
}

// REQ-H1.5: the switch turns on only once a window of its own closed clean.
func TestServiceModeGoesLiveOnACleanClosedWindowAlone(t *testing.T) {
	passing(t, nil)
	seen := func(differs string) func(*testing.T, serviceSetup) {
		return func(t *testing.T, h serviceSetup) {
			t.Helper()
			h.open(t, func(s *store.Store) {
				m, err := hookSwitches(h.root, s, nil)
				if err != nil {
					t.Fatal(err)
				}
				shadowInput(t, m, service.Slice.Name, "v1", liveswitch.Observation{Differs: differs})
			})
		}
	}
	for name, c := range map[string]struct {
		window func(*testing.T, serviceSetup)
		after  time.Duration
		on     bool
	}{
		"no window":           {func(*testing.T, serviceSetup) {}, 2 * time.Hour, false},
		"a window still open": {seen(""), time.Minute, false},
		"an unclean window":   {seen(service.FieldDecision), 2 * time.Hour, false},
		"a clean one closed":  {seen(""), 2 * time.Hour, true},
	} {
		h := newService(t)
		c.window(t, h)
		h.clk.Advance(c.after)
		rc, out, errw := h.run(t, "live-switch", "evaluate", service.Slice.Name)
		if rc != exitOK || strings.Contains(out, "turned on") != c.on {
			t.Errorf("%s: exit %d, %q, %q; want it on: %v", name, rc, out, errw, c.on)
		}
	}
}

// REQ-B1.4: the doctor prints each capability of the host and each lack.
func TestTheDoctorPrintsEachCapabilityAndEachLack(t *testing.T) {
	names := []string{"store", "service-mode", "daemon", "control-groups", "sandbox", "notifications", "claude", "updates"}
	states := func(t *testing.T, out string) map[string]string {
		t.Helper()
		got := map[string]string{}
		var order []string
		for l := range strings.Lines(out) {
			f := strings.Split(strings.TrimSuffix(l, "\n"), "\t")
			if f[0] != "capability" {
				continue
			}
			if len(f) != 4 || f[3] == "" {
				t.Fatalf("the line %q", l)
			}
			order = append(order, f[1])
			got[f[1]] = f[2]
		}
		if !slices.Equal(order, names) {
			t.Fatalf("the doctor printed %v, want %v", order, names)
		}
		return got
	}

	h := newService(t)
	host(t, sandbox.Host{}, false)
	t.Setenv("PATH", t.TempDir())
	writeFile(t, filepath.Join(h.root, "scripts", "resolve-notification-channel.sh"), "echo none\n")
	bare := h
	bare.store = filepath.Join(t.TempDir(), "store")
	rc, out, errw := bare.run(t, "doctor", "host")
	if rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	for name, state := range states(t, out) {
		if state != "lacking" {
			t.Errorf("a bare host has %s %s", name, state)
		}
	}
	if _, err := os.Lstat(bare.store); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the doctor made a store: %v", err)
	}

	h.allow(t)
	host(t, sandbox.Host{SandboxCapable: true}, true)
	none := hostScopes
	t.Cleanup(func() { hostScopes = none })
	hostScopes = func(clock.Clock) (func(string) supervisor.Scope, error) { return service.Systemd{}.Scope, nil }
	writeFile(t, filepath.Join(h.root, "scripts", "resolve-notification-channel.sh"), "echo push\n")
	bin := t.TempDir()
	for _, name := range []string{"claude", "jq"} {
		writeFile(t, filepath.Join(bin, name), "#!/bin/sh\n")
		if err := os.Chmod(filepath.Join(bin, name), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", bin)
	installed := filepath.Join(filepath.Dir(h.home), "plugins", "cache", "mkt", "planwright", "1.0.0")
	if err := os.MkdirAll(filepath.Dir(installed), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(h.root, installed); err != nil {
		t.Fatal(err)
	}
	h.root = installed
	rc, out, errw = h.run(t, "doctor", "host")
	if rc != exitOK || !strings.Contains(out, "capability\tservice-mode\tlacking\tenabled, but the link") {
		t.Errorf("a link to an install that is gone: exit %d, %q, %q", rc, out, errw)
	}
	h.serve(t)
	rc, out, errw = h.run(t, "doctor", "host")
	if rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	for name, state := range states(t, out) {
		if state != "present" {
			t.Errorf("the full host has %s %s:\n%s", name, state, out)
		}
	}
	if !strings.Contains(out, "its live switch is off") {
		t.Errorf("the daemon's switch is not named:\n%s", out)
	}
}

// The unit templates start the daemon through the link host enable makes, and
// stay off when the daemon says the operator has not enabled it.
func TestTheUnitTemplatesStartThisDaemon(t *testing.T) {
	t.Parallel()
	read := func(name string) string {
		b, err := os.ReadFile(filepath.Join(repo(t), "templates", "service", name))
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	link := "/.claude/plugins/data/planwright-planwright/core/" + currentName
	unit := read("planwright.service")
	for _, line := range []string{
		"ConditionPathExists=%h" + link + "/libexec/planwright",
		"ExecStart=%h" + link + "/libexec/planwright service run",
		fmt.Sprintf("RestartPreventExitStatus=%d", exitOff),
	} {
		if !strings.Contains(unit, "\n"+line+"\n") {
			t.Errorf("the systemd unit has no line %q", line)
		}
	}
	var agent struct {
		Dict struct {
			Strings []string `xml:"array>string"`
			Keys    []string `xml:"dict>dict>key"`
		} `xml:"dict"`
	}
	if err := xml.Unmarshal([]byte(read("dev.planwright.service.plist")), &agent); err != nil {
		t.Fatal(err)
	}
	if want := []string{"/Users/YOU" + link + "/libexec/planwright", "service", "run"}; !slices.Equal(agent.Dict.Strings, want) {
		t.Errorf("the launchd agent runs %q, want %q", agent.Dict.Strings, want)
	}
	if want := []string{"/Users/YOU" + link}; !slices.Equal(agent.Dict.Keys, want) {
		t.Errorf("the launchd agent is kept alive by %q, want %q", agent.Dict.Keys, want)
	}
}

// A push is the host's, not that of the session or daemon that makes it: what
// it finds its settings and its state by is set by the install or not at all.
func TestAPushRunsInTheHostsEnvironment(t *testing.T) {
	h := newService(t)
	seen := filepath.Join(h.home, "seen")
	writeFile(t, filepath.Join(h.root, "scripts", "fleet-attention.sh"), "env >'"+seen+"'\n")
	chosen := []string{"PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_ADOPTER_OVERLAY", "PLANWRIGHT_LOCAL_CONFIG", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS", "PLANWRIGHT_FLEET_STATE_DIR",
		"PLANWRIGHT_REPO_ROOT", "PLANWRIGHT_REPO_ROOT_CHECKED", "CLAUDE_DIR", "CLAUDE_PROJECT_DIR", "CLAUDE_PLUGIN_DATA", "CLAUDE_PLUGIN_ROOT", "PLANWRIGHT_ROOT"}
	for _, name := range chosen {
		t.Setenv(name, "/the/callers")
	}
	t.Setenv("FIXTURE_KEPT", "kept")
	if err := notifier(fixed, h.root, h.home)(t.Context(), "k", "text"); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(seen)
	if err != nil {
		t.Fatal(err)
	}
	env := strings.Split(string(b), "\n")
	for _, v := range env {
		if name, value, _ := strings.Cut(v, "="); value == "/the/callers" {
			t.Errorf("the caller's %s chose for the push", name)
		}
	}
	for _, want := range []string{"PLANWRIGHT_ROOT=" + h.root, "CLAUDE_PLUGIN_ROOT=" + h.root, "CLAUDE_PLUGIN_DATA=" + filepath.Dir(h.home), "FIXTURE_KEPT=kept"} {
		if !slices.Contains(env, want) {
			name, _, _ := strings.Cut(want, "=")
			t.Errorf("the push runs without the right %s", name)
		}
	}
}

// What a daemon or a script says reaches a terminal as text alone.
func TestALineIsPrintable(t *testing.T) {
	t.Parallel()
	if got, want := oneLine("a\x1b[31m\n\tb\u009b \xff c"), "a[31m b c"; got != want {
		t.Errorf("printed %q, want %q", got, want)
	}
}

// A decision the time limit cut short, or one made with no policy, is
// compared with nothing: it says nothing about what the engine decides. The
// words it is told by are the engine's own.
func TestACutShortDecisionJoinsNoTrial(t *testing.T) {
	t.Parallel()
	whole := store.DecisionEntry{Outcome: "ask", Tier: string(engine.TierAsk), Class: "unmatched"}
	entry := func(d engine.Decision) store.DecisionEntry {
		return store.DecisionEntry{Outcome: string(d.Outcome), Tier: string(d.Tier), Class: d.Class}
	}
	e := engine.New()
	cut := entry(e.DecideWithin(t.Context(), fixed, 0, nil, call.Call{}))
	ended, end := context.WithCancel(t.Context())
	end()
	stopped := entry(e.DecideWithin(ended, fixed, time.Second, nil, call.Call{}))
	for name, c := range map[string]struct {
		entry    store.DecisionEntry
		rules    string
		compared bool
	}{"a whole one": {whole, "rules", true}, "a late one": {cut, "rules", false}, "a cancelled one": {stopped, "rules", false}, "one with no policy": {whole, "", false}} {
		d := decisionOf(c.entry, "/root", c.rules)
		if _, got := service.Compare(d, d); got != c.compared {
			t.Errorf("%s is compared: %v, want %v", name, got, c.compared)
		}
	}
}
