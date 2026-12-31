package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// released copies this source tree under dir, appends each edit to the file
// it names (created when missing), and builds the copy with
// scripts/core-dist.sh, the release's own build. The go it finds builds and
// lists for this host alone, the other platforms' executables standing empty.
func released(t *testing.T, dir, version string, edits map[string]string) string {
	t.Helper()
	root := repo(t)
	for _, rel := range []string{"core/cmd", "core/internal"} {
		if err := os.CopyFS(filepath.Join(dir, rel), os.DirFS(filepath.Join(root, rel))); err != nil {
			t.Fatal(err)
		}
	}
	for _, rel := range []string{"core/go.mod", "core/go.sum", "scripts/core-dist.sh", "mise.toml"} {
		b, err := os.ReadFile(filepath.Join(root, rel))
		if err != nil {
			t.Fatal(err)
		}
		put(t, filepath.Join(dir, rel), string(b))
	}
	for rel, text := range edits {
		put(t, filepath.Join(dir, rel), text)
	}
	toolchain, err := exec.LookPath("go")
	if err != nil {
		t.Fatal(err)
	}
	host := runtime.GOOS + "-" + runtime.GOARCH
	put(t, filepath.Join(dir, "bin", "go"), `#!/bin/sh
case "$1 $GOOS-$GOARCH" in
  "build `+host+`" | "list `+host+`") ;;
  "list "?*-*) exit ;;
  "build "?*-*)
    while [ "$1" != -o ]; do shift; done
    : >"$2"
    exit
    ;;
esac
exec '`+toolchain+`' "$@"
`)
	if err := os.Chmod(filepath.Join(dir, "bin", "go"), 0o755); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "dist")
	cmd := exec.CommandContext(t.Context(), "/bin/sh", filepath.Join(dir, "scripts", "core-dist.sh"), "--version", version, "--out", out)
	cmd.Env = append(os.Environ(), "PATH="+filepath.Join(dir, "bin")+":"+os.Getenv("PATH"))
	if b, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("the release build in %s: %v\n%s", dir, err, b)
	}
	return filepath.Join(out, "planwright-"+version+"-"+host)
}

// put appends text to the file at path, creating it and its directory. No
// process starts while the file is open: one that inherited it would keep an
// executable written here busy.
func put(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	syscall.ForkLock.RLock()
	defer syscall.ForkLock.RUnlock()
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteString(text)
	if err = errors.Join(err, f.Close()); err != nil {
		t.Fatal(err)
	}
}

// trial is one store several executables' sessions share, and the settings
// root they read.
type trial struct {
	dir, root, fleet string
}

func newTrial(t *testing.T) trial {
	t.Helper()
	tr := trial{dir: filepath.Join(t.TempDir(), "store"), root: questionRoot(t), fleet: t.TempDir()}
	noTurn(t, tr.dir)
	// A minute for every duration: a loaded host must not spend the hook's
	// limit before the check has read its rules.
	body := "case \"$*\" in *duration*) echo 60s ;; *) echo 7 ;; esac\n"
	if err := os.WriteFile(filepath.Join(tr.root, "scripts", "resolve-config-knob.sh"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return tr
}

// call runs one hook call of a headless worker's session on bin and returns
// what it answered the harness.
func (tr trial) call(t *testing.T, bin, payload string) string {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), bin, "hook", "pretooluse", "--store", tr.dir, "--root", tr.root)
	cmd.Env = append(os.Environ(), "PLANWRIGHT_SESSION_BACKEND=stream-json", "PLANWRIGHT_FLEET_STATE_DIR="+tr.fleet)
	cmd.Stdin = strings.NewReader(payload)
	var errw strings.Builder
	cmd.Stderr = &errw
	out, err := cmd.Output()
	// An executable outside a plugin install says so once per store.
	if err != nil || (errw.Len() != 0 && !strings.HasPrefix(errw.String(), "planwright: not running from a plugin install")) {
		t.Fatalf("%s: %v\n%s", bin, err, errw.String())
	}
	return string(out)
}

// with runs f over the store at now and the executable's registered slices, on
// an hour's window.
func (tr trial) with(t *testing.T, now time.Time, f func(*store.Store, *liveswitch.Mechanism) error) {
	t.Helper()
	tr.over(t, registered, now, f)
}

// over is with over the slices given.
func (tr trial) over(t *testing.T, own []liveswitch.Slice, now time.Time, f func(*store.Store, *liveswitch.Mechanism) error) {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: tr.dir, BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: clock.NewFake(now)})
	if err != nil {
		t.Fatal(err)
	}
	m, err := liveswitch.New(s, liveswitch.Options{
		Slices:      own,
		Window:      func(context.Context, string) (time.Duration, error) { return time.Hour, nil },
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyOff, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       rulesInForce(tr.root),
	})
	if err == nil {
		err = f(s, m)
	}
	if err = errors.Join(err, s.Close()); err != nil {
		t.Fatal(err)
	}
}

func (tr trial) read(t *testing.T, slice string) (sw store.Switch) {
	t.Helper()
	tr.with(t, fixed.Now(), func(s *store.Store, _ *liveswitch.Mechanism) (err error) {
		sw, err = s.ReadSwitch(t.Context(), slice)
		return err
	})
	return sw
}

// age moves the question check's open window back past its length.
func (tr trial) age(t *testing.T) {
	t.Helper()
	if _, err := switchDB(t, tr.dir).ExecContext(t.Context(),
		"UPDATE shadow_windows SET opened=opened-7200 WHERE slice=? AND ended IS NULL", question.Slice); err != nil {
		t.Fatal(err)
	}
}

// goLive has the core judge the question check as its window closes, clean,
// on the executable whose check was recorded: no other turns it on.
func (tr trial) goLive(t *testing.T) {
	t.Helper()
	sw := tr.read(t, question.Slice)
	code, _, _ := strings.Cut(strings.TrimPrefix(sw.Version, "code "), ";")
	own := slices.Clone(registered)
	for i := range own {
		if own[i].Name == question.Slice {
			own[i].Code = code
		}
	}
	tr.over(t, own, sw.Window.Opened.Add(time.Hour), func(_ *store.Store, m *liveswitch.Mechanism) error {
		out, err := m.Evaluate(t.Context(), question.Slice)
		if err == nil && len(out.Flips) != 1 {
			err = fmt.Errorf("the closed clean window turned nothing on: %+v", out)
		}
		return err
	})
}

// seen counts the open window's inputs that differed the way given.
func seen(sw store.Switch, differs string) (n int64) {
	if sw.Window == nil {
		return 0
	}
	for _, tally := range sw.Window.Tallies {
		if tally.Differs == differs {
			n += tally.Seen
		}
	}
	return n
}

const shellCall = `{"session_id":"0ad12689-b3de-45f7-9020-92a59831d172","hook_event_name":"PreToolUse","tool_name":"Bash",` +
	`"tool_use_id":"toolu_s","cwd":"/work","tool_input":{"command":"ls"}}`

// REQ-H1.13: a slice's window and its switch follow the slice's own code and
// its rules, never the executable's build. Each fixture is built from a
// source tree by the release's build, and the question check's sessions run
// it over one store.
func TestAWindowFollowsItsSlicesOwnCode(t *testing.T) {
	t.Parallel()
	const pkg = "core/internal/question/"
	trees := t.TempDir()
	base := released(t, filepath.Join(trees, "a"), "1.2.3", nil)

	t.Run("a release that leaves the check alone", func(t *testing.T) {
		t.Parallel()
		other := released(t, filepath.Join(trees, "elsewhere", "b"), "2.0.0", map[string]string{
			"core/internal/shadow/shadow.go":             "\n// Another release changed this package.\nvar _ = \"changed\"\n",
			"core/internal/floor/more_test.go":           "package floor\n",
			"core/internal/questioncommands/commands.go": "\n// Another release changed how the engine reads a question's commands.\n",
			"core/cmd/planwright/new.go":                 "package main\n",
			pkg + "question_test.go":                     "\n// Another release changed this test.\n",
			pkg + "more_test.go":                         "package question\n",
			pkg + "testdata/case.txt":                    "a fixture\n",
		})
		tr := newTrial(t)
		tr.call(t, base, twoAsks)
		first := tr.read(t, question.Slice)
		if first.Version == "" || seen(first, "") != 1 {
			t.Fatalf("the first question left %+v, want its version and one input", first)
		}
		for _, bin := range []string{other, base, other} {
			tr.call(t, bin, twoAsks)
		}
		open := tr.read(t, question.Slice)
		if open.Version != first.Version || !open.Window.Opened.Equal(first.Window.Opened) || seen(open, "") != 4 {
			t.Fatalf("an open clean window became %+v (window %+v), want %q kept with all 4 inputs", open, open.Window, first.Version)
		}
		tr.age(t)
		aged := tr.read(t, question.Slice)
		tr.call(t, other, twoAsks)
		tr.call(t, base, twoAsks)
		closed := tr.read(t, question.Slice)
		if closed.Version != first.Version || closed.Window == nil || !closed.Window.Opened.Equal(aged.Window.Opened) || seen(closed, "") != 6 {
			t.Fatalf("a closed clean window became %+v (window %+v), want it kept with all 6 inputs", closed, closed.Window)
		}
		tr.goLive(t)
		for _, bin := range []string{other, base, other} {
			if out := tr.call(t, bin, twoAsks); !strings.Contains(out, question.OneAsk) {
				t.Errorf("%s: the live check answered %q, want two asks returned", bin, out)
			}
		}
		if sw := tr.read(t, question.Slice); sw.State != store.SwitchOn {
			t.Errorf("the live switch became %s", sw.State)
		}
		for _, bin := range []string{base, other, base} {
			tr.call(t, bin, shellCall)
		}
		if sw := tr.read(t, sandbox.Slice.Name); sw.Version == "" || seen(sw, "") != 3 {
			t.Errorf("the sandbox profile's window became %+v (window %+v), want all 3 inputs under one version", sw, sw.Window)
		}
	})

	t.Run("a development build of the same tree", func(t *testing.T) {
		t.Parallel()
		dev, rel := newTrial(t), newTrial(t)
		dev.call(t, compile(t, ""), twoAsks)
		rel.call(t, base, twoAsks)
		if d, r := dev.read(t, question.Slice).Version, rel.read(t, question.Slice).Version; d == "" || d != r {
			t.Errorf("a development build recorded %q, a release build %q", d, r)
		}
	})

	t.Run("a release that changes only a judging package", func(t *testing.T) {
		t.Parallel()
		judge := released(t, filepath.Join(trees, "j"), "1.2.3", map[string]string{"core/internal/floor/floor.go": "\n// A comment.\n"})
		tr := newTrial(t)
		tr.call(t, base, twoAsks)
		tr.call(t, base, shellCall)
		first, asked := tr.read(t, sandbox.Slice.Name), tr.read(t, question.Slice)
		tr.call(t, judge, twoAsks)
		tr.call(t, judge, shellCall)
		sw := tr.read(t, sandbox.Slice.Name)
		if sw.Version != first.Version || sw.Judging == first.Judging || seen(sw, "") != 1 || len(sw.Ended) != 1 {
			t.Errorf("the profile's window became %+v after %+v, want a new one under the same version", sw.Window, sw.Ended)
		}
		if q := tr.read(t, question.Slice); q.Version != asked.Version || seen(q, "") != 2 || len(q.Ended) != 0 {
			t.Errorf("the question check, which no such package judges, became %+v after %+v", q.Window, q.Ended)
		}
		tr.with(t, fixed.Now(), func(s *store.Store, _ *liveswitch.Mechanism) error {
			return s.UpdateSwitch(t.Context(), sandbox.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
				return &store.SwitchWrite{State: store.SwitchOn, EndWindow: true}, nil
			})
		})
		tr.call(t, base, shellCall)
		if sw := tr.read(t, sandbox.Slice.Name); sw.State != store.SwitchOn || sw.Window != nil {
			t.Errorf("a live switch became %s with the window %+v, want it on and no window", sw.State, sw.Window)
		}
	})

	comment := released(t, filepath.Join(trees, "c"), "1.2.3", map[string]string{pkg + "question.go": "\n// A comment.\n"})
	added := released(t, filepath.Join(trees, "d"), "1.2.3", map[string]string{pkg + "more.go": "package question\n"})
	for _, change := range []struct {
		name, before, after string
		rules               bool
	}{
		{"a comment in its package", base, comment, false},
		{"a file added to its package", base, added, false},
		{"a file removed from its package", added, base, false},
		{"its rules with its code unchanged", base, base, true},
	} {
		// begin is a trial whose first question the unchanged check saw, and
		// then a question under the changed one.
		begin := func(t *testing.T) (tr trial, then func() (string, store.Switch)) {
			t.Helper()
			tr = newTrial(t)
			tr.call(t, change.before, twoAsks)
			was := tr.read(t, question.Slice).Version
			return tr, func() (string, store.Switch) {
				t.Helper()
				if change.rules {
					reword(t, filepath.Join(tr.root, question.RulesFile))
				}
				out := tr.call(t, change.after, twoAsks)
				sw := tr.read(t, question.Slice)
				if sw.Version == "" || sw.Version == was {
					t.Errorf("the changed check records %q after %q, want another version", sw.Version, was)
				}
				return out, sw
			}
		}
		t.Run(change.name, func(t *testing.T) {
			t.Parallel()
			t.Run("restarts an open clean window", func(t *testing.T) {
				tr, then := begin(t)
				tr.call(t, change.before, twoAsks)
				_, sw := then()
				if seen(sw, "") != 1 || !strings.Contains(strings.Join(logLines(t, tr.dir), "\n"), "its window restarts") {
					t.Errorf("the window holds %d inputs, want a new one holding the changed check's, the restart logged", seen(sw, ""))
				}
			})
			t.Run("turns a live switch off", func(t *testing.T) {
				tr, then := begin(t)
				tr.goLive(t)
				out, sw := then()
				if out != "" || sw.State != store.SwitchOff || sw.Held || seen(sw, "") != 1 {
					t.Errorf("answered %q, the switch %+v; want silence, the switch off and a new window", out, sw)
				}
			})
			t.Run("restarts an unclean window", func(t *testing.T) {
				tr, then := begin(t)
				tr.with(t, fixed.Now(), func(_ *store.Store, m *liveswitch.Mechanism) error {
					return m.Observe(t.Context(), question.Slice, liveswitch.Observation{Differs: liveswitch.MustAllowRefusal})
				})
				_, sw := then()
				if seen(sw, liveswitch.MustAllowRefusal) != 0 || seen(sw, "") != 1 || len(sw.Ended) != 1 {
					t.Fatalf("the unclean window became %+v after %+v, want a new one", sw.Window, sw.Ended)
				}
				if was := (store.Switch{Window: &sw.Ended[0]}); seen(was, liveswitch.MustAllowRefusal) != 1 || seen(was, "") != 1 {
					t.Errorf("the ended window is kept as %+v, want what it counted", sw.Ended[0])
				}
			})
			t.Run("leaves the operator's switch off", func(t *testing.T) {
				tr, then := begin(t)
				tr.with(t, fixed.Now(), func(s *store.Store, _ *liveswitch.Mechanism) error {
					return s.UpdateSwitch(t.Context(), question.Slice, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
						return &store.SwitchWrite{State: store.SwitchOff, Held: true, EndWindow: true}, nil
					})
				})
				if _, sw := then(); sw.State != store.SwitchOff || !sw.Held || sw.Window != nil {
					t.Errorf("the switch the operator turned off became %+v", sw)
				}
			})
		})
	}
}

// reword changes what one of the check's rules says it checks.
func reword(t *testing.T, block string) {
	t.Helper()
	b, err := os.ReadFile(block)
	if err != nil {
		t.Fatal(err)
	}
	const checks = "checks: a question holds one ask"
	changed := strings.Replace(string(b), checks, checks+" and no more", 1)
	if changed == string(b) {
		t.Fatalf("%s does not say %q", block, checks)
	}
	if err := os.WriteFile(block, []byte(changed), 0o644); err != nil {
		t.Fatal(err)
	}
}
