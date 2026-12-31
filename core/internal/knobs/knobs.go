// Package knobs reads the core's settings through planwright's own four-layer
// resolver, so the core adds no second reading of the layers.
package knobs

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	keyShape      = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
	choiceShape   = regexp.MustCompile(`^[A-Za-z0-9._-]{1,64}$`)
	durationShape = regexp.MustCompile(`^(0|[1-9][0-9]*)(\.[0-9]{1,6})?(ms|s|m|h|d)?$`)
	// Claude Code names a plugin's data directory after its identifier with
	// each character outside A-Za-z0-9_- hyphenated, as the launcher does.
	notDataIDChar = regexp.MustCompile(`[^A-Za-z0-9_-]`)
)

// resolve asks the shared resolver for one setting, refusing every degraded
// or missing value.
func resolve(ctx context.Context, root, key, kind string, typeArgs ...string) (string, error) {
	return resolveAt(ctx, root, layers{}, key, kind, typeArgs...)
}

// layers says where a lookup reads the repository's layers from: the
// working directory's checkout, unless none leaves them out, reading the core
// and adopter layers alone, or repo names a directory holding the one
// repository-tracked layer to read beside them.
type layers struct {
	none bool
	repo string
}

func resolveAt(ctx context.Context, root string, at layers, key, kind string, typeArgs ...string) (string, error) {
	strict := []string{"--no-degrade"}
	// The resolver takes no strict arm for a path, which is unset by default:
	// unset reads as empty.
	if kind == "path" {
		strict = []string{"--fallback", ""}
	}
	v, _, err := ask(ctx, root, at, key, kind, append(typeArgs, strict...)...)
	return v, err
}

// ask runs the resolver, giving the value and what it said beside it.
func ask(ctx context.Context, root string, at layers, key, kind string, typeArgs ...string) (value, said string, err error) {
	if !keyShape.MatchString(key) {
		return "", "", fmt.Errorf("setting name %q is malformed", key)
	}
	args := append([]string{filepath.Join(root, "scripts", "resolve-config-knob.sh"), "--key", key, "--type", kind}, typeArgs...)
	//nolint:gosec // G204: the resolver under the root the operator named, with a key checked against keyShape and type arguments its caller checked.
	cmd := exec.CommandContext(ctx, "/bin/sh", args...)
	cmd.Env = environment(root)
	switch {
	case at.none:
		cmd.Env = append(cmd.Env, "PLANWRIGHT_REPO_ROOT=none", "PLANWRIGHT_LOCAL_CONFIG=")
	case at.repo != "":
		// Pinned as already checked: the directory is no git checkout, and
		// its machine-local file never exists.
		cmd.Dir = at.repo
		cmd.Env = append(cmd.Env, "PLANWRIGHT_REPO_ROOT="+at.repo, "PLANWRIGHT_REPO_ROOT_CHECKED="+at.repo, "PLANWRIGHT_LOCAL_CONFIG=")
	}
	alone(cmd)
	var out, errw bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errw
	if err := cmd.Run(); err != nil {
		return "", "", fmt.Errorf("setting %s: %w: %s", key, err, strings.TrimSpace(errw.String()))
	}
	return strings.TrimSpace(out.String()), errw.String(), nil
}

// alone runs a resolver in its own process group, which a cancel kills whole,
// so nothing it started outlives a cancelled lookup, and a terminal's Ctrl-C
// reaches only this process, which decides what an interrupt means. A child
// that left the group can still hold the output pipes open, and Run would wait
// on it without the bound.
func alone(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
}

// environment pins the resolver to root and to the personal layer this
// executable's install names. Each variable it drops would let the caller
// choose the settings: its own root, a defaults or local config file, an
// adopter overlay (directly, through plugin data, or through the Claude
// directory a writer-mode install reads), a repository root, or how strictly
// overlays are read.
func environment(root string) []string {
	var env []string
	for _, v := range os.Environ() {
		name, _, _ := strings.Cut(v, "=")
		switch name {
		case "PLANWRIGHT_ROOT", "CLAUDE_PLUGIN_ROOT", "PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_LOCAL_CONFIG",
			"PLANWRIGHT_ADOPTER_OVERLAY", "CLAUDE_PLUGIN_DATA", "CLAUDE_DIR", "PLANWRIGHT_REPO_ROOT",
			"PLANWRIGHT_REPO_ROOT_CHECKED", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS":
		default:
			env = append(env, v)
		}
	}
	env = append(env, "PLANWRIGHT_ROOT="+root)
	// The personal layer comes from where this executable is installed, never
	// from the caller's environment.
	if exe, err := executable(); err == nil {
		if layer, ok := personalLayer(exe); ok {
			return append(env, "PLANWRIGHT_ADOPTER_OVERLAY="+layer)
		}
	}
	noticed.Do(func() {
		fmt.Fprintln(notice, "planwright: not running from a plugin install, so core settings read no personal layer: the defaults and the repository's layers only")
	})
	// Left unset, the resolver would derive a personal layer from HOME (an
	// installed plugin's data overlay, or writer mode's). A path under a
	// regular file can never exist, so the layer stays absent.
	return append(env, "PLANWRIGHT_ADOPTER_OVERLAY="+filepath.Join(root, "scripts", "resolve-config-knob.sh", "no-personal-layer"))
}

// Overridden lists the variables of the caller's environment that name
// settings files and that this package drops: planwright's scripts follow
// them. One naming the personal layer the core reads itself changes nothing and
// is left out, as is an empty one, which the scripts read as unset.
func Overridden(root string) []string {
	own := map[string]string{}
	for _, v := range environment(root) {
		name, value, _ := strings.Cut(v, "=")
		own[name] = value
	}
	var names []string
	for _, name := range []string{"PLANWRIGHT_LOCAL_CONFIG", "PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_ADOPTER_OVERLAY"} {
		if v := os.Getenv(name); v != "" && v != own[name] {
			names = append(names, name)
		}
	}
	return names
}

// OtherRepository says whether the caller's environment names a repository
// other than the one this package reads settings from, the primary tree of the
// working directory's: planwright's scripts read the one named. A name that
// cannot be shown to be the same repository is of another.
func OtherRepository(ctx context.Context, root string) bool {
	named := os.Getenv("PLANWRIGHT_REPO_ROOT")
	if named == "" {
		return false
	}
	//nolint:gosec // G204: the resolver under the root the operator named, with fixed arguments.
	cmd := exec.CommandContext(ctx, "/bin/sh", filepath.Join(root, "scripts", "resolve-root.sh"), "repo", "--primary")
	cmd.Env = environment(root)
	alone(cmd)
	out, err := cmd.Output()
	if err != nil || !filepath.IsAbs(named) {
		return true
	}
	own, err := os.Stat(strings.TrimSuffix(string(out), "\n"))
	if err != nil {
		return true
	}
	other, err := os.Stat(named) //nolint:gosec // G703: only which directory it is, is read.
	return err != nil || !os.SameFile(own, other)
}

// Environment is what a script reading settings for the core runs with, so the
// layers it reads are the ones this package reads.
func Environment(root string) []string { return environment(root) }

// Value returns override when it is given, else the setting as the resolver
// reads it, and says which of the two it is: "flag" or "config".
func Value(ctx context.Context, root, key, kind, override string) (value, from string, err error) {
	if override != "" {
		return override, "flag", nil
	}
	v, err := resolve(ctx, root, key, kind)
	return v, "config", err
}

// Duration reads a duration setting, or parses override when it is given.
func Duration(ctx context.Context, root, key, override string) (time.Duration, error) {
	v, _, err := Value(ctx, root, key, "duration", override)
	if err != nil {
		return 0, err
	}
	return ParseDuration(v)
}

// ParseDuration reads the resolver's duration form: a positive number with an
// optional ms, s, m, h or d unit, seconds when there is none.
func ParseDuration(v string) (time.Duration, error) {
	m := durationShape.FindStringSubmatch(v)
	if m == nil {
		return 0, fmt.Errorf("%q is not a duration", v)
	}
	unit := map[string]time.Duration{"": time.Second, "ms": time.Millisecond, "s": time.Second,
		"m": time.Minute, "h": time.Hour, "d": 24 * time.Hour}[m[3]]
	n, err := strconv.ParseFloat(m[1]+m[2], 64)
	if err != nil {
		return 0, err
	}
	f := n * float64(unit)
	if f < 1 || f > float64(1<<62) {
		return 0, errors.New("a duration must be positive and representable")
	}
	return time.Duration(f), nil
}

// Count reads a positive integer setting.
func Count(ctx context.Context, root, key string) (int, error) {
	v, err := resolve(ctx, root, key, "posint")
	if err != nil {
		return 0, err
	}
	return posInt(key, v)
}

func posInt(key, v string) (int, error) {
	n, err := strconv.Atoi(v)
	if err != nil || n < 1 {
		return 0, fmt.Errorf("setting %s is not a positive integer", key)
	}
	return n, nil
}

// ListsCommitted reads list settings from the core and adopter layers and
// layer, a repository-tracked settings file as a ref commits it, every
// layer's entries joined so no layer drops another's. No checkout's working
// tree or machine-local file is read; a nil layer is a ref committing none.
func ListsCommitted(ctx context.Context, root string, layer []byte, keys ...string) (map[string][]string, error) {
	at, done, err := committedLayer(layer)
	if err != nil {
		return nil, err
	}
	defer done()
	lists := make(map[string][]string, len(keys))
	for _, key := range keys {
		v, err := resolveAt(ctx, root, at, key, "globlist", "--union")
		if err != nil {
			return nil, err
		}
		lists[key] = strings.Fields(v)
	}
	return lists, nil
}

// PathCommitted reads a path setting from the same layers as ListsCommitted,
// empty when none sets it. The value is as written: what it names is the
// caller's to judge.
func PathCommitted(ctx context.Context, root string, layer []byte, key string) (string, error) {
	at, done, err := committedLayer(layer)
	if err != nil {
		return "", err
	}
	defer done()
	return resolveAt(ctx, root, at, key, "path")
}

// committedLayer writes layer where the resolver reads a repository layer, in
// a directory done removes. A nil layer leaves the repository's layers out.
func committedLayer(layer []byte) (at layers, done func(), err error) {
	if layer == nil {
		return layers{none: true}, func() {}, nil
	}
	dir, err := os.MkdirTemp("", "planwright-layer-")
	if err != nil {
		return layers{}, nil, err
	}
	done = func() { _ = os.RemoveAll(dir) }
	if err = os.Mkdir(filepath.Join(dir, ".claude"), 0o700); err == nil {
		err = os.WriteFile(filepath.Join(dir, ".claude", "planwright.yml"), layer, 0o600)
	}
	if err != nil {
		done()
		return layers{}, nil, err
	}
	return layers{repo: dir}, done, nil
}

// BaseList reads a list setting from the core and adopter layers alone, so
// nothing in a checkout a session can edit changes it.
func BaseList(ctx context.Context, root, key string) ([]string, error) {
	v, err := resolveAt(ctx, root, layers{none: true}, key, "globlist")
	return strings.Fields(v), err
}

// Choice reads a setting that takes one of values.
func Choice(ctx context.Context, root, key string, values ...string) (string, error) {
	if err := choices(key, values); err != nil {
		return "", err
	}
	return resolve(ctx, root, key, "enum", "--values", strings.Join(values, " "))
}

// ChoiceOr reads a setting that takes one of values the way the shell scripts
// do: a malformed value in a personal layer degrades to what ships, a setting
// no layer sets is fallback, and said is the resolver's warning of either. A
// malformed value the repository tracks is still an error, which carries the
// resolver's exit code as an *exec.ExitError.
func ChoiceOr(ctx context.Context, root, key, fallback string, values ...string) (value, said string, err error) {
	if err := choices(key, append([]string{fallback}, values...)); err != nil {
		return "", "", err
	}
	return ask(ctx, root, layers{}, key, "enum", "--values", strings.Join(values, " "), "--fallback", fallback)
}

func choices(key string, values []string) error {
	for _, v := range values {
		if !choiceShape.MatchString(v) {
			return fmt.Errorf("setting %s: %q cannot be a value", key, v)
		}
	}
	return nil
}

// installedExecutable is the running executable's path, links resolved.
func installedExecutable() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.EvalSymlinks(exe)
}

// executable, notice and noticed are seams a test stands in for.
var (
	executable           = installedExecutable
	notice     io.Writer = os.Stderr
	noticed              = &sync.Once{}
)

// personalLayer finds the operator's personal layer from the executable's
// install path, the way Claude Code lays a plugin out: an executable under
// <claude dir>/plugins/cache/<marketplace>/planwright/<version>/ keeps its
// data, the overlay included, under
// <claude dir>/plugins/data/planwright-<marketplace>/, with each character of
// <marketplace> outside A-Za-z0-9_- hyphenated. The launcher installs
// the executable under that data home, in its core/ directory, which names
// the same layer. Any other path is not a plugin install, and names none.
func personalLayer(exe string) (string, bool) {
	parts := strings.Split(filepath.Clean(exe), string(filepath.Separator))
	layer := func(i int, id string) (string, bool) {
		prefix := strings.Join(parts[:i], string(filepath.Separator))
		if i > 0 && prefix == "" {
			prefix = string(filepath.Separator)
		}
		return filepath.Join(prefix, "plugins", "data", id, "overlay"), true
	}
	for i := 0; i+5 < len(parts); i++ {
		if parts[i] == "plugins" && parts[i+1] == "cache" && parts[i+2] != "" && parts[i+3] == "planwright" && parts[i+4] != "" {
			return layer(i, notDataIDChar.ReplaceAllString("planwright-"+parts[i+2], "-"))
		}
		if parts[i] == "plugins" && parts[i+1] == "data" && len(parts[i+2]) > len("planwright-") &&
			strings.HasPrefix(parts[i+2], "planwright-") && parts[i+3] == "core" {
			return layer(i, parts[i+2])
		}
	}
	return "", false
}
