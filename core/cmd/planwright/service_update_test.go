package main

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// handoverFixture, in the environment, makes this test binary the daemon of
// the version before an update, with one worker running.
const handoverFixture = "PLANWRIGHT_CMD_FIXTURE_HANDOVER"

// plugins is a Claude directory with planwright installed at two versions,
// each behind the shipped launcher and settings.
type plugins struct {
	dir, home, store string
	roots            map[string]string
	env              []string
}

func newPlugins(t *testing.T) plugins {
	t.Helper()
	if _, err := exec.LookPath("jq"); err != nil {
		t.Fatalf("the installed version is read through jq: %v", err)
	}
	//nolint:usetesting // a socket's path must be short, which t.TempDir's is not on macOS
	base, err := os.MkdirTemp("/tmp", "pw-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(base) })
	base = resolved(t, base)
	p := plugins{dir: filepath.Join(base, "c"), roots: map[string]string{}}
	data := filepath.Join(p.dir, "plugins", "data", "planwright-mkt")
	p.home = filepath.Join(data, "core")
	p.store = filepath.Join(p.home, "store")
	for _, v := range []string{"1.0.0", "2.0.0"} {
		p.install(t, v)
	}
	mkdir(t, filepath.Join(data, "overlay"))
	writeFile(t, filepath.Join(data, "overlay", "planwright.yml"), "core_delivery_bound: 200ms\ncore_service_update_interval: 100ms\n")
	bin := filepath.Join(base, "bin")
	mkdir(t, bin)
	// It asks one permission prompt, and once answered keeps what it read and
	// ends its turn.
	script(t, filepath.Join(bin, "claude"), `#!/bin/sh
IFS= read -r said
printf '%s\n' '{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool"}}'
IFS= read -r answer
printf '%s' "$answer" >"$FIXTURE_ANSWER"
printf '%s\n' '{"type":"result","subtype":"success","result":"done"}'
while IFS= read -r said; do :; done
`)
	p.env = []string{"HOME=" + base, "PATH=" + bin + string(os.PathListSeparator) + os.Getenv("PATH"), "TMPDIR=" + base,
		"FIXTURE_ANSWER=" + filepath.Join(base, "answer")}
	p.record(t, "1.0.0")
	freshStore(t, p.store, fixed, 1)
	s := p.open(t)
	if err := s.LaunchSession(t.Context(), store.Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}, store.Launch{}); err != nil {
		t.Fatal(err)
	}
	approval(t, p.store, "yes", store.ActHostEnable, store.CapabilityService, "c0ffee", fixed.Now())
	return p
}

func mkdir(t *testing.T, dir string) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
}

func script(t *testing.T, path, body string) {
	t.Helper()
	writeFile(t, path, body)
	if err := os.Chmod(path, 0o700); err != nil {
		t.Fatal(err)
	}
}

func (p plugins) open(t *testing.T) *store.Store {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: p.store, BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

// install lays a version down as Claude Code and the launcher's fetch do.
func (p plugins) install(t *testing.T, v string) {
	t.Helper()
	root := filepath.Join(p.dir, "plugins", "cache", "mkt", "planwright", v)
	p.roots[v] = root
	for _, dir := range []string{".claude-plugin", "libexec", "core"} {
		mkdir(t, filepath.Join(root, dir))
	}
	for _, dir := range []string{"scripts", "config"} {
		if err := os.Symlink(filepath.Join(repo(t), dir), filepath.Join(root, dir)); err != nil {
			t.Fatal(err)
		}
	}
	writeFile(t, filepath.Join(root, ".claude-plugin", "plugin.json"),
		"{\n  \"name\": \"planwright\",\n  \"version\": \""+v+"\",\n  \"repository\": \"https://github.com/acme/planwright\"\n}\n")
	launcher, err := os.ReadFile(filepath.Join(repo(t), "libexec", "planwright"))
	if err != nil {
		t.Fatal(err)
	}
	script(t, filepath.Join(root, "libexec", "planwright"), string(launcher))
	exe, err := os.ReadFile(stamped(t, v))
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(exe)
	sum, platform := hex.EncodeToString(digest[:]), runtime.GOOS+"-"+runtime.GOARCH
	writeFile(t, filepath.Join(root, "core", "release.sha256"), "version "+v+"\n"+sum+"  planwright-"+v+"-"+platform+"\n")
	at := filepath.Join(p.home, v, platform)
	mkdir(t, at)
	script(t, filepath.Join(at, "planwright"), string(exe))
	writeFile(t, filepath.Join(at, "planwright.sha256"), sum+"\n"+strconv.Itoa(len(exe))+"\nsource release\n")
}

// stamped builds the executable as version v's release does.
func stamped(t *testing.T, v string) string {
	t.Helper()
	builds.Lock()
	defer builds.Unlock()
	key := "version " + v
	if bin, ok := builds.bins[key]; ok {
		return bin
	}
	bin := filepath.Join(builds.dir, "planwright-"+v)
	cmd := exec.CommandContext(t.Context(), "go", "build", "-ldflags", "-X main.version="+v, "-o", bin, ".")
	cmd.Env = builds.env
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build %s: %v\n%s", v, err, out)
	}
	builds.bins[key] = bin
	return bin
}

// record is Claude Code's own record of the version installed now.
func (p plugins) record(t *testing.T, v string) {
	t.Helper()
	b, err := json.Marshal(map[string]any{"plugins": map[string]any{
		"planwright@mkt": []map[string]string{{"scope": "user", "installPath": p.roots[v]}}}})
	if err != nil {
		t.Fatal(err)
	}
	next := filepath.Join(p.dir, "plugins", "next.json")
	writeFile(t, next, string(b))
	if err := os.Rename(next, filepath.Join(p.dir, "plugins", "installed_plugins.json")); err != nil {
		t.Fatal(err)
	}
}

// process is a daemon in a process of its own, and the lines it says.
type process struct {
	cmd   *exec.Cmd
	lines *bufio.Reader
	errw  *strings.Builder
	over  bool
}

func (p plugins) start(t *testing.T, env []string, name string, args ...string) *process {
	t.Helper()
	d := &process{cmd: exec.CommandContext(context.WithoutCancel(t.Context()), name, args...), errw: &strings.Builder{}}
	d.cmd.Env, d.cmd.Dir, d.cmd.Stderr = append(slices.Clone(p.env), env...), p.dir, d.errw
	out, err := d.cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	d.lines = bufio.NewReader(out)
	if err := d.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = d.stop() })
	return d
}

// stop ends the daemon as a service manager does.
func (d *process) stop() error {
	if d.over {
		return nil
	}
	d.over = true
	err := d.cmd.Process.Signal(syscall.SIGTERM)
	_, rerr := io.Copy(io.Discard, d.lines)
	return errors.Join(err, rerr, d.cmd.Wait())
}

func (d *process) says(t *testing.T, want string) {
	t.Helper()
	line, err := d.lines.ReadString('\n')
	if err != nil {
		d.over = true
		t.Fatalf("the daemon ended before it said %q: %v, %v\n%s", want, err, d.cmd.Wait(), d.errw)
	}
	if line != want+"\n" {
		t.Fatalf("the daemon said %q, want %q", line, want)
	}
}

func (p plugins) status(t *testing.T) service.Status {
	t.Helper()
	res, err := service.Ask(t.Context(), fixed, p.store, time.Minute, service.Request{Op: service.OpStatus})
	if err != nil {
		t.Fatal(err)
	}
	return *res.Status
}

func (p plugins) enable(t *testing.T) {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), launcherOf(p.roots["1.0.0"]), "host", "enable", "service", "--approval", "yes", "--commit", "c0ffee")
	cmd.Env = p.env
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("host enable: %v\n%s", err, out)
	}
}

// REQ-F1.4: an update moves the running daemon onto the installed version in
// the process the service manager started, and with it the link the unit
// starts from.
func TestAnUpdateMovesTheRunningDaemon(t *testing.T) {
	p := newPlugins(t)
	p.enable(t)
	current := filepath.Join(p.home, currentName)
	d := p.start(t, nil, launcherOf(current), "service", "run")
	d.says(t, "serving\t1.0.0\t"+p.roots["1.0.0"])
	pid := p.status(t).PID
	if pid != d.cmd.Process.Pid {
		t.Errorf("process %d serves, and %d was started", pid, d.cmd.Process.Pid)
	}
	p.record(t, "2.0.0")
	d.says(t, "serving\t2.0.0\t"+p.roots["2.0.0"])
	if st := p.status(t); st.PID != pid || st.Root != p.roots["2.0.0"] || st.Version != "2.0.0" {
		t.Errorf("after the update the daemon is %+v, want 2.0.0 in process %d", st, pid)
	}
	if at, err := os.Readlink(current); err != nil || at != p.roots["2.0.0"] {
		t.Errorf("the unit's link names %q, %v", at, err)
	}
	if _, err := os.Lstat(filepath.Join(p.store, handoverName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the handover was left behind: %v", err)
	}
	if err := d.stop(); err != nil {
		t.Errorf("the daemon did not stop cleanly: %v\n%s", err, d.errw)
	}
}

// REQ-F1.4, REQ-E1.9: a worker lives through the update, and a prompt it
// asked before it is answered, whole, by the daemon after it.
func TestAWorkerLivesThroughAnUpdate(t *testing.T) {
	p := newPlugins(t)
	p.enable(t)
	p.record(t, "2.0.0")
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	d := p.start(t, []string{handoverFixture + "=" + p.roots["1.0.0"] + ":" + p.roots["2.0.0"] + ":" + p.store}, self)
	d.says(t, "worker\tw1")
	d.says(t, "serving\t2.0.0\t"+p.roots["2.0.0"])
	if st := p.status(t); st.PID != d.cmd.Process.Pid || !slices.Equal(st.Workers, []string{"w1"}) {
		t.Fatalf("after the update the daemon is %+v\n%s", st, d.errw)
	}
	answer := `{"behavior":"allow","updatedInput":{"command":"` + strings.Repeat("long ", 40_000) + `"}}`
	if _, err := service.Ask(t.Context(), fixed, p.store, time.Minute,
		service.Request{Op: service.OpAnswer, Hook: []byte(`{"session_id":"mc"}`), Item: "w1:req-1", Text: answer}); err != nil {
		t.Fatal(err)
	}
	s := p.open(t)
	for done := false; !done; {
		if !service.Reachable(t.Context(), p.store) {
			t.Fatalf("the daemon is gone:\n%s", d.errw)
		}
		ls, err := s.Listing(t.Context(), store.Routing{}, "mc")
		if err != nil {
			t.Fatal(err)
		}
		done = slices.ContainsFunc(ls, func(l store.Listed) bool { return l.Item.Source == "w1" && l.Item.Body == "done" })
	}
	var got struct {
		Response struct {
			Response json.RawMessage `json:"response"`
		} `json:"response"`
	}
	b, err := os.ReadFile(filepath.Join(filepath.Dir(p.dir), "answer"))
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(b, &got); err != nil || string(got.Response.Response) != answer {
		t.Errorf("the worker read %d bytes of answer, %v; want the %d sent", len(got.Response.Response), err, len(answer))
	}
	if err := d.stop(); err != nil {
		t.Errorf("the daemon did not stop cleanly: %v\n%s", err, d.errw)
	}
}

// handOver is a daemon of the version before the update: it starts a worker,
// waits for its prompt and moves onto the next version as an update does.
func handOver(spec string) error {
	f := strings.Split(spec, ":")
	from, to, dir := f[0], f[1], f[2]
	ctx := context.Background()
	version = "1.0.0"
	hostScopes = func(clock.Clock) (func(string) supervisor.Scope, error) { return nil, errors.New("a fixture host") }
	p, err := readPlace(ctx, fixed, from, dir)
	if err != nil {
		return err
	}
	s, err := p.open(ctx, fixed)
	if err != nil {
		return err
	}
	defer s.Close()
	err = s.UpdateSwitch(ctx, service.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn, Version: "code " + service.Code}, nil
	})
	if err != nil {
		return err
	}
	d, err := newDaemon(fixed, p, s, from, dir, os.Stderr)
	if err != nil {
		return err
	}
	if _, err := d.Launch(ctx, service.Launch{Row: store.Session{ID: "w1", Type: call.HeadlessWorker, Program: "alpha"},
		Launcher: "mc", Env: os.Environ(), Prompt: "go"}); err != nil {
		return err
	}
	for {
		if _, err := s.Item(ctx, "w1:req-1"); err == nil {
			break
		}
	}
	fmt.Println("worker\tw1")
	return moveTo(ctx, d, dir, "", service.Install{Root: to, Version: "2.0.0"})
}
