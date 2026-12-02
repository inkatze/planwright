// Package knobs reads the core's settings through planwright's own four-layer
// resolver, so the core adds no second reading of the layers.
package knobs

import (
	"bytes"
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
	"time"
)

var (
	keyShape      = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
	durationShape = regexp.MustCompile(`^(0|[1-9][0-9]*)(\.[0-9]{1,6})?(ms|s|m|h|d)?$`)
)

// resolve asks the shared resolver for one setting, refusing every degraded
// or missing value.
func resolve(root, key, kind string) (string, error) {
	if !keyShape.MatchString(key) {
		return "", fmt.Errorf("setting name %q is malformed", key)
	}
	cmd := exec.Command("/bin/sh", filepath.Join(root, "scripts", "resolve-config-knob.sh"), "--key", key, "--type", kind, "--no-degrade")
	cmd.Env = environment(root)
	var out, errw bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errw
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("setting %s: %w: %s", key, err, strings.TrimSpace(errw.String()))
	}
	return strings.TrimSpace(out.String()), nil
}

// environment pins the resolver to root. Each variable it drops would let the
// caller choose the settings: its own root, a defaults or local config file,
// an adopter overlay (directly, through plugin data, or through the Claude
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
	return append(env, "PLANWRIGHT_ROOT="+root)
}

// Value returns override when it is given, else the setting as the resolver
// reads it, and says which of the two it is: "flag" or "config".
func Value(root, key, kind, override string) (value, from string, err error) {
	if override != "" {
		return override, "flag", nil
	}
	v, err := resolve(root, key, kind)
	return v, "config", err
}

// Duration reads a duration setting, or parses override when it is given.
func Duration(root, key, override string) (time.Duration, error) {
	v, _, err := Value(root, key, "duration", override)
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
func Count(root, key string) (int, error) {
	v, err := resolve(root, key, "posint")
	if err != nil {
		return 0, err
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < 1 {
		return 0, fmt.Errorf("setting %s is not a positive integer", key)
	}
	return n, nil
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
// install path. It finds none yet.
func personalLayer(exe string) (string, bool) { return "", false }
