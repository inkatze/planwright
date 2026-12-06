package knobs

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func TestParseDuration(t *testing.T) {
	for in, want := range map[string]time.Duration{
		"7d": 7 * 24 * time.Hour, "1.5h": 90 * time.Minute, "250ms": 250 * time.Millisecond, "30": 30 * time.Second, "5m": 5 * time.Minute,
	} {
		if got, err := ParseDuration(in); err != nil || got != want {
			t.Errorf("%s: %v, %v", in, got, err)
		}
	}
	for _, in := range []string{"", "0", "0s", "-1s", "1w", "1h30m", " 1s", "01s", "1e9d", "99999999999999d"} {
		if got, err := ParseDuration(in); err == nil {
			t.Errorf("%q parsed as %v", in, got)
		}
	}
}

func root(t *testing.T, body string) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "scripts", "resolve-config-knob.sh"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

// A setting that cannot be read refuses; no default stands in for it.
func TestUnreadableSettingsRefuse(t *testing.T) {
	for name, body := range map[string]string{
		"the resolver fails":      "echo 7d; exit 4",
		"the value is empty":      "echo",
		"the value is malformed":  "echo soon",
		"the value is several":    "echo 7d; echo 8d",
		"the resolver is missing": "",
	} {
		dir := root(t, body)
		if body == "" {
			os.Remove(filepath.Join(dir, "scripts", "resolve-config-knob.sh"))
		}
		if d, err := Duration(t.Context(), dir, "core_replay_window", ""); err == nil {
			t.Errorf("%s: resolved to %v", name, d)
		}
		if n, err := Count(t.Context(), dir, "core_snapshot_keep"); err == nil {
			t.Errorf("%s: counted %d", name, n)
		}
	}
	if _, err := Duration(t.Context(), root(t, "echo 7d"), "Core; rm", ""); err == nil {
		t.Error("a malformed name reached the resolver")
	}
}

// A cancelled lookup returns even while a command the resolver started still
// holds its output open.
func TestACancelledLookupDoesNotWaitOnTheResolversChildren(t *testing.T) {
	dir := root(t, "sleep 5; echo 7d")
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	start := time.Now()
	if d, err := Duration(ctx, dir, "core_replay_window", ""); err == nil {
		t.Errorf("a cancelled lookup resolved to %v", d)
	}
	if took := time.Since(start); took > 4*time.Second {
		t.Errorf("the cancelled lookup took %v", took)
	}
}

// A cancelled lookup leaves nothing the resolver started running.
func TestACancelledLookupEndsTheResolversChildren(t *testing.T) {
	pidfile := filepath.Join(t.TempDir(), "pid")
	dir := root(t, "sleep 30 &\necho $! > '"+pidfile+"'\nwait\n")
	ctx, cancel := context.WithCancel(t.Context())
	go func() {
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
			if b, err := os.ReadFile(pidfile); err == nil && strings.HasSuffix(string(b), "\n") {
				break
			}
		}
		cancel()
	}()
	if d, err := Duration(ctx, dir, "core_replay_window", ""); err == nil {
		t.Fatalf("a cancelled lookup resolved to %v", d)
	}
	b, err := os.ReadFile(pidfile)
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(5 * time.Second); !ended(pid); time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("the resolver's child %d outlived the cancelled lookup", pid)
		}
	}
}

// ended reports whether the process is gone or killed. A killed process that
// nothing has reaped yet still takes a signal, as an orphan does where no
// init collects it, so its state is read where the system shows one.
func ended(pid int) bool {
	if syscall.Kill(pid, 0) != nil {
		return true
	}
	b, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/stat")
	if err != nil {
		return false
	}
	// The state follows the command name, which may hold a parenthesis itself.
	return bytes.HasPrefix(b[bytes.LastIndexByte(b, ')')+1:], []byte(" Z"))
}

// A killed child its parent has not waited on counts as ended.
func TestEndedCountsAKilledProcessNothingReaped(t *testing.T) {
	if _, err := os.Stat("/proc/self/stat"); err != nil {
		t.Skip("no process states to read here")
	}
	cmd := exec.CommandContext(t.Context(), "sleep", "30")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	pid := cmd.Process.Pid
	if ended(pid) {
		t.Fatalf("the running child %d reads as ended", pid)
	}
	if err := cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(5 * time.Second); !ended(pid); time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("the killed child %d, not yet waited on, never read as ended", pid)
		}
	}
	if syscall.Kill(pid, 0) != nil {
		t.Errorf("the killed child %d was reaped before the wait", pid)
	}
	_ = cmd.Wait()
}

// A resolver asked for the key, its type and no degraded value is read; an
// override is taken without running it.
func TestValueReadsTheResolverOrTheOverride(t *testing.T) {
	asked := root(t, `[ "$1 $2 $3 $4 $5" = "--key core_replay_window --type duration --no-degrade" ] && echo 7d`)
	if v, from, err := Value(t.Context(), asked, "core_replay_window", "duration", ""); v != "7d" || from != "config" || err != nil {
		t.Errorf("read %q from %q, %v", v, from, err)
	}
	if v, from, err := Value(t.Context(), root(t, "exit 9"), "core_replay_window", "duration", "2d"); v != "2d" || from != "flag" || err != nil {
		t.Errorf("override read as %q from %q, %v", v, from, err)
	}
}

// The caller's environment chooses neither the root nor a config file.
func TestTheCallersEnvironmentCannotChooseSettings(t *testing.T) {
	elsewhere := filepath.Join(t.TempDir(), "defaults.yml")
	if err := os.WriteFile(elsewhere, []byte("core_replay_window: 1s\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_LOCAL_CONFIG"} {
		t.Setenv(name, elsewhere)
	}
	t.Setenv("PLANWRIGHT_ROOT", t.TempDir())
	t.Setenv("CLAUDE_PLUGIN_ROOT", t.TempDir())
	repo := shippedOnly(t)
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
		t.Errorf("%v, %v", d, err)
	}
}

// shippedOnly returns the repository root. The resolver's environment drops
// every overlay and root variable (TestTheCallersOverlaysCannotChooseSettings),
// so no machine's overlay or plugin data reaches the test.
func shippedOnly(t *testing.T) string {
	t.Helper()
	repo, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	return repo
}

func TestShippedSettingsResolve(t *testing.T) {
	repo := shippedOnly(t)
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
		t.Errorf("core_replay_window resolved to %v, %v; the shipped default is 7d", d, err)
	}
	for _, key := range []string{"core_replay_window", "core_store_busy_timeout", "core_hook_time_limit",
		"core_snapshot_interval", "core_decision_log_max_age", "core_prompts_max_age", "core_events_max_age"} {
		if d, err := Duration(t.Context(), repo, key, ""); err != nil || d <= 0 {
			t.Errorf("%s: %v, %v", key, d, err)
		}
	}
	for _, key := range []string{"core_snapshot_keep", "core_retention_max_rows"} {
		if n, err := Count(t.Context(), repo, key); err != nil || n < 1 {
			t.Errorf("%s: %d, %v", key, n, err)
		}
	}
}

// Neither an adopter overlay, plugin data nor a repository root the caller
// names chooses the core's settings.
func TestTheCallersOverlaysCannotChooseSettings(t *testing.T) {
	repo := shippedOnly(t)
	fast := []byte("core_replay_window: 1s\n")
	adopter := t.TempDir()
	data := t.TempDir()
	other := t.TempDir()
	for _, p := range []string{filepath.Join(adopter, "planwright.yml"), filepath.Join(data, "overlay", "planwright.yml"),
		filepath.Join(other, ".claude", "planwright.yml")} {
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, fast, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", other).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", adopter)
	t.Setenv("CLAUDE_PLUGIN_DATA", data)
	t.Setenv("PLANWRIGHT_REPO_ROOT", other)
	t.Setenv("PLANWRIGHT_CONFIG_STRICT_OVERLAYS", "1")
	for _, name := range []string{"PLANWRIGHT_ADOPTER_OVERLAY", "CLAUDE_PLUGIN_DATA", "PLANWRIGHT_REPO_ROOT", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS"} {
		for _, kept := range environment(repo) {
			if strings.HasPrefix(kept, name+"=") {
				t.Errorf("%s reaches the resolver", name)
			}
		}
	}
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
		t.Errorf("an overlay the caller named chose %v, %v", d, err)
	}
}

// CLAUDE_DIR steers the resolver's writer-mode overlay; the caller does not
// choose it either.
func TestTheCallersClaudeDirCannotChooseSettings(t *testing.T) {
	repo := shippedOnly(t)
	dir := t.TempDir()
	for p, body := range map[string]string{
		filepath.Join(dir, "planwright", "plugin.json"):                      `{"name": "foo"}`,
		filepath.Join(dir, "planwright", "foo", "overlay", "planwright.yml"): "core_replay_window: 1s\n",
	} {
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("CLAUDE_DIR", dir)
	t.Setenv("PLANWRIGHT_REPO_ROOT_CHECKED", dir)
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
		t.Errorf("CLAUDE_DIR chose %v, %v", d, err)
	}
}

// installedAt stands in for the running executable's resolved path, and
// captures the fallback notice.
func installedAt(t *testing.T, exe string) *bytes.Buffer {
	t.Helper()
	executable = func() (string, error) { return exe, nil }
	var b bytes.Buffer
	notice, noticed = &b, &sync.Once{}
	t.Cleanup(func() { executable, notice, noticed = installedExecutable, os.Stderr, &sync.Once{} })
	return &b
}

// The personal layer is found from where the executable is installed, whatever
// the marketplace or Claude folder; any other path finds none.
func TestPersonalLayerFromTheInstallPath(t *testing.T) {
	for exe, want := range map[string]string{
		"/home/u/.claude/plugins/cache/planwright/planwright/0.87.0/bin/planwright":             "/home/u/.claude/plugins/data/planwright-planwright/overlay",
		"/home/u/.claude/plugins/cache/acme/planwright/1.2.3/core/planwright":                   "/home/u/.claude/plugins/data/planwright-acme/overlay",
		"/srv/claude-config/plugins/cache/inline/planwright/0.1.0/planwright":                   "/srv/claude-config/plugins/data/planwright-inline/overlay",
		"plugins/cache/acme/planwright/1.2.3/bin/planwright":                                    "plugins/data/planwright-acme/overlay",
		"/home/u/.claude/plugins/data/planwright-planwright/core/0.87.0/linux-amd64/planwright": "/home/u/.claude/plugins/data/planwright-planwright/overlay",
		"/srv/c/plugins/data/planwright-acme/core/1.2.3/darwin-arm64/planwright":                "/srv/c/plugins/data/planwright-acme/overlay",
		"/home/u/.claude/plugins/data/other-acme/core/1.0.0/linux-amd64/planwright":             "",
		"/home/u/.claude/plugins/data/planwright-/core/1.0.0/linux-amd64/planwright":            "",
		"/home/u/.claude/plugins/data/planwright-acme/bin/planwright":                           "",
		// A writer-mode install's data home names no adopter layer.
		"/home/u/.claude/planwright/planwright/core/1.2.3/linux-amd64/planwright": "",
		"/home/u/dev/planwright/core/planwright":                                  "",
		"/home/u/.claude/plugins/cache/acme/other/1.0.0/bin/planwright":           "",
		"/home/u/.claude/plugins/cache/acme/planwright":                           "",
	} {
		if got, ok := personalLayer(exe); got != want || ok != (want != "") {
			t.Errorf("%s: got %q %v, want %q", exe, got, ok, want)
		}
	}
}

// An install reads its personal layer, and a redirect the caller sets is
// ignored.
func TestAnInstallReadsItsPersonalLayer(t *testing.T) {
	repo := shippedOnly(t)
	claude := t.TempDir()
	installedAt(t, filepath.Join(claude, "plugins", "cache", "acme", "planwright", "9.9.9", "bin", "planwright"))
	overlay := filepath.Join(claude, "plugins", "data", "planwright-acme", "overlay")
	elsewhere := t.TempDir()
	for dir, value := range map[string]string{overlay: "2d", elsewhere: "1s"} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "planwright.yml"), []byte("core_replay_window: "+value+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", elsewhere)
	t.Setenv("CLAUDE_PLUGIN_DATA", elsewhere)
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 48*time.Hour {
		t.Errorf("read %v, %v; want the install's personal layer, 2d", d, err)
	}
}

// A build that is not a plugin install falls back to the defaults and the
// repository's layers, and says so once.
func TestADevBuildFallsBackOnce(t *testing.T) {
	repo := shippedOnly(t)
	b := installedAt(t, "/home/u/dev/planwright/core/planwright")
	for range 2 {
		if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
			t.Errorf("read %v, %v", d, err)
		}
	}
	if n := strings.Count(b.String(), "\n"); n != 1 || !strings.Contains(b.String(), "personal") {
		t.Errorf("want one notice naming the personal layer, got %q", b.String())
	}
}
