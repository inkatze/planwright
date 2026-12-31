package knobs

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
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
// holds its output open. A lookup that waited on it would hang the test
// rather than fail it, as a test may not bound the wait on the real clock.
func TestACancelledLookupDoesNotWaitOnTheResolversChildren(t *testing.T) {
	started := fifo(t, "started")
	dir := root(t, "echo > '"+started+"'\nsleep 3600\necho 7d\n")
	ctx := cancelOnRead(t, started)
	if d, err := Duration(ctx, dir, "core_replay_window", ""); err == nil {
		t.Errorf("a cancelled lookup resolved to %v", d)
	}
	if ctx.Err() == nil {
		t.Error("the lookup ended before the resolver started")
	}
}

// A cancelled lookup returns even while a command that left the resolver's
// process group, which the cancel cannot kill, holds its output open. The
// command waits on release, which the test opens once the lookup has returned;
// a lookup that waited on the command hangs the test rather than fail it.
func TestACancelledLookupDoesNotWaitOnAChildOutsideItsGroup(t *testing.T) {
	setsid, err := exec.LookPath("setsid")
	if err != nil {
		t.Skip("no setsid to start a command outside the group")
	}
	started, release := fifo(t, "started"), fifo(t, "release")
	// The command says it has started only once it is outside the group.
	dir := root(t, "'"+setsid+"' /bin/sh -c 'echo > \"$1\"; read x < \"$2\"' sh '"+started+"' '"+release+"' &\nexec sleep 3600\n")
	t.Cleanup(func() {
		f, err := os.OpenFile(release, os.O_WRONLY, 0)
		if err != nil {
			t.Error(err)
			return
		}
		if err := f.Close(); err != nil {
			t.Error(err)
		}
	})
	ctx := cancelOnRead(t, started)
	if d, err := Duration(ctx, dir, "core_replay_window", ""); err == nil {
		t.Errorf("a cancelled lookup resolved to %v", d)
	}
	if ctx.Err() == nil {
		t.Error("the lookup ended before the resolver started")
	}
}

// A cancelled lookup leaves nothing the resolver started running: the
// resolver and its child each hold alive's write end, which reads to its end
// only once both are gone. One left running hangs the test rather than fail
// it, as a test may not bound the wait on the real clock.
func TestACancelledLookupEndsTheResolversChildren(t *testing.T) {
	alive, started := fifo(t, "alive"), fifo(t, "started")
	dir := root(t, "exec 3>'"+alive+"'\nsleep 3600 &\necho > '"+started+"'\nwait\n")
	held := make(chan *os.File, 1)
	go func() {
		f, err := os.Open(alive)
		if err != nil {
			t.Error(err)
		}
		held <- f
	}()
	ctx := cancelOnRead(t, started)
	if d, err := Duration(ctx, dir, "core_replay_window", ""); err == nil {
		t.Fatalf("a cancelled lookup resolved to %v", d)
	}
	if ctx.Err() == nil {
		t.Fatal("the lookup ended before the resolver started")
	}
	f := <-held
	if f == nil {
		t.FailNow()
	}
	defer f.Close()
	if _, err := io.ReadAll(f); err != nil {
		t.Fatal(err)
	}
}

// fifo makes a named pipe: opening one end blocks until the other is open,
// and reading it ends once every writer has closed it, so a test waits on a
// process without reading the clock.
func fifo(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := syscall.Mkfifo(p, 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

// cancelOnRead is a context cancelled once something has written to the named
// pipe p and closed it.
func cancelOnRead(t *testing.T, p string) context.Context {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)
	go func() {
		if _, err := os.ReadFile(p); err == nil {
			cancel()
		}
	}()
	return ctx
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

// A choice is asked for with its values, and one that cannot be a value never
// reaches the resolver.
func TestChoiceNamesItsValues(t *testing.T) {
	asked := root(t, `[ "$1 $2 $3 $4 $5 $6 $7" = "--key core_early_go_live --type enum --values approval-record off --no-degrade" ] && echo off`)
	if v, err := Choice(t.Context(), asked, "core_early_go_live", "approval-record", "off"); v != "off" || err != nil {
		t.Errorf("read %q, %v", v, err)
	}
	for _, bad := range []string{"", "a b", "--no-degrade;x"} {
		if _, err := Choice(t.Context(), root(t, "echo off"), "core_early_go_live", "off", bad); err == nil {
			t.Errorf("%q was offered as a value", bad)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if v, err := Choice(ctx, root(t, "echo off"), "core_early_go_live", "approval-record", "off"); err == nil {
		t.Errorf("a cancelled choice read %q", v)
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
// and the test runs outside any repository, so neither a machine's overlay or
// plugin data nor a checkout's machine-local layer reaches it.
func shippedOnly(t *testing.T) string {
	t.Helper()
	repo, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(t.TempDir())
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
	// A git hook exports these; inherited, they would point the init, and the
	// resolver's own git calls, at the repository running the suite.
	for _, name := range []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE",
		"GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE",
		"GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT"} {
		t.Setenv(name, "")
		if err := os.Unsetenv(name); err != nil {
			t.Fatal(err)
		}
	}
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", other).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	if _, err := os.Stat(filepath.Join(other, ".git")); err != nil {
		t.Fatalf("git init made no repository at %s: %v", other, err)
	}
	t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", adopter)
	t.Setenv("CLAUDE_PLUGIN_DATA", data)
	t.Setenv("PLANWRIGHT_REPO_ROOT", other)
	t.Setenv("PLANWRIGHT_CONFIG_STRICT_OVERLAYS", "1")
	for _, name := range []string{"PLANWRIGHT_ADOPTER_OVERLAY", "CLAUDE_PLUGIN_DATA", "PLANWRIGHT_REPO_ROOT", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS"} {
		for _, kept := range environment(repo) {
			if kept == name+"="+os.Getenv(name) {
				t.Errorf("the caller's %s reaches the resolver", name)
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

// A build that is not a plugin install reads no personal layer the caller's
// HOME holds: not an installed plugin's data overlay, not a writer-mode one.
func TestADevBuildReadsNoPersonalLayerUnderHome(t *testing.T) {
	repo := shippedOnly(t)
	installedAt(t, "/home/u/dev/planwright/core/planwright")
	home := t.TempDir()
	claude := filepath.Join(home, ".claude")
	install := filepath.Join(claude, "plugins", "cache", "acme", "planwright", "1.0.0")
	record := `{"plugins": {"planwright@acme": [{"installPath": "` + install + `", "scope": "user"}]}}`
	for p, body := range map[string]string{
		filepath.Join(install, "scripts", ".keep"):                                               "",
		filepath.Join(claude, "plugins", "installed_plugins.json"):                               record,
		filepath.Join(claude, "plugins", "data", "planwright-acme", "overlay", "planwright.yml"): "core_replay_window: 1s\n",
		filepath.Join(claude, "planwright", "plugin.json"):                                       `{"name": "foo"}`,
		filepath.Join(claude, "planwright", "foo", "overlay", "planwright.yml"):                  "core_replay_window: 2s\n",
	} {
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	if d, err := Duration(t.Context(), repo, "core_replay_window", ""); err != nil || d != 7*24*time.Hour {
		t.Errorf("a dev build under HOME %s read %v, %v; want the shipped default, 7d", home, d, err)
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
		"/home/u/.claude/plugins/cache/planwright/planwright/0.87.0/libexec/planwright":         "/home/u/.claude/plugins/data/planwright-planwright/overlay",
		"/home/u/.claude/plugins/cache/planwright/planwright/0.86.0/bin/planwright":             "/home/u/.claude/plugins/data/planwright-planwright/overlay",
		"/home/u/.claude/plugins/cache/acme/planwright/1.2.3/core/planwright":                   "/home/u/.claude/plugins/data/planwright-acme/overlay",
		"/srv/claude-config/plugins/cache/inline/planwright/0.1.0/planwright":                   "/srv/claude-config/plugins/data/planwright-inline/overlay",
		"/home/u/.claude/plugins/cache/acme.io/planwright/1.2.3/libexec/planwright":             "/home/u/.claude/plugins/data/planwright-acme-io/overlay",
		"/home/u/.claude/plugins/cache/Acme_X+y/planwright/1.2.3/libexec/planwright":            "/home/u/.claude/plugins/data/planwright-Acme_X-y/overlay",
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
	installedAt(t, filepath.Join(claude, "plugins", "cache", "acme", "planwright", "9.9.9", "libexec", "planwright"))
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

// ChoiceOr keeps the resolver's own policy for a malformed or missing value:
// its warning beside the value, and its exit code on a refusal.
func TestChoiceOrGivesTheResolversWarningAndExit(t *testing.T) {
	v, said, err := ChoiceOr(t.Context(), root(t, `echo "$*" >&2; echo low`), "allocation_effort_drain", "unset", "low", "high")
	if err != nil || v != "low" || !strings.Contains(said, "--type enum --values low high --fallback unset") || strings.Contains(said, "--no-degrade") {
		t.Errorf("%q, %q, %v", v, said, err)
	}
	_, _, err = ChoiceOr(t.Context(), root(t, "echo torn >&2; exit 4"), "allocation_effort_drain", "unset", "low")
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 4 || !strings.Contains(err.Error(), "torn") {
		t.Errorf("a refusal: %v", err)
	}
	if _, _, err := ChoiceOr(t.Context(), root(t, "echo low"), "allocation_effort_drain", "a b", "low"); err == nil {
		t.Error("a fallback of two words reached the resolver")
	}
}

func TestTheSettingsFilesTheEnvironmentNamesAreListed(t *testing.T) {
	root := t.TempDir()
	names := []string{"PLANWRIGHT_LOCAL_CONFIG", "PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_ADOPTER_OVERLAY"}
	// The resolver sets this one itself on every read that is compared.
	t.Setenv("PLANWRIGHT_CONFIG_STRICT_OVERLAYS", "1")
	for _, name := range names {
		t.Setenv(name, "")
		if err := os.Unsetenv(name); err != nil {
			t.Fatal(err)
		}
	}
	if got := Overridden(root); len(got) != 0 {
		t.Errorf("none named: %q", got)
	}
	for _, name := range names {
		t.Setenv(name, "")
	}
	if got := Overridden(root); len(got) != 0 {
		t.Errorf("each empty, which the scripts read as unset: %q", got)
	}
	for _, name := range names {
		t.Setenv(name, "/elsewhere")
	}
	if got := Overridden(root); !slices.Equal(got, names) {
		t.Errorf("listed %q, want %q", got, names)
	}
	for _, v := range environment(root) {
		if own, ok := strings.CutPrefix(v, "PLANWRIGHT_ADOPTER_OVERLAY="); ok {
			t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", own)
		}
	}
	if got := Overridden(root); slices.Contains(got, "PLANWRIGHT_ADOPTER_OVERLAY") {
		t.Errorf("the layer the core reads itself is listed: %q", got)
	}
}

// The core reads the settings of the repository it runs in, so a caller that
// names another one is answered from other settings by the scripts.
func TestAnotherRepositoryIsTold(t *testing.T) {
	here, other, link := t.TempDir(), t.TempDir(), filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(here, link); err != nil {
		t.Fatal(err)
	}
	install := t.TempDir()
	resolver := filepath.Join(install, "scripts", "resolve-root.sh")
	if err := os.Mkdir(filepath.Dir(resolver), 0o700); err != nil {
		t.Fatal(err)
	}
	says := func(text string) {
		t.Helper()
		if err := os.WriteFile(resolver, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	says(`[ "$*" = "repo --primary" ] && [ -z "$PLANWRIGHT_REPO_ROOT" ] || exit 3; echo "` + here + `"`)
	for named, want := range map[string]bool{"": false, here: false, link: false, other: true, "none": true, "relative": true, filepath.Join(other, "gone"): true} {
		t.Setenv("PLANWRIGHT_REPO_ROOT", named)
		if got := OtherRepository(t.Context(), install); got != want {
			t.Errorf("%q: %v", named, got)
		}
	}
	t.Setenv("PLANWRIGHT_REPO_ROOT", here)
	says("exit 3")
	if !OtherRepository(t.Context(), install) {
		t.Error("a caller in no repository names none of its own")
	}
	t.Setenv("PLANWRIGHT_REPO_ROOT", "")
	if OtherRepository(t.Context(), install) {
		t.Error("nothing is named, and the resolver was asked")
	}
}
