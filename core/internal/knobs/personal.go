package knobs

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"
)

// PersonalPath reads a setting that is a path from the operator's personal
// layer alone: no repository's layer and no file the caller's environment names
// can give it. It is "" when that layer sets none, and an error when the layer
// or its value cannot be read, which resolve-config-knob.sh would pass over.
func PersonalPath(ctx context.Context, root, key string) (string, error) {
	if !keyShape.MatchString(key) {
		return "", fmt.Errorf("setting name %q is malformed", key)
	}
	env := append(environment(root), "PLANWRIGHT_REPO_ROOT=none", "PLANWRIGHT_LOCAL_CONFIG=", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1")
	for _, v := range env {
		// The reader takes a layer it may not look at for one that is not there.
		if layer, ok := strings.CutPrefix(v, "PLANWRIGHT_ADOPTER_OVERLAY="); ok {
			_, err := os.Stat(filepath.Join(layer, "planwright.yml"))
			if err != nil && !errors.Is(err, os.ErrNotExist) && !errors.Is(err, syscall.ENOTDIR) {
				return "", fmt.Errorf("setting %s: %w", key, err)
			}
		}
	}
	//nolint:gosec // G204: the reader under the root the operator named, with a key checked against keyShape.
	cmd := exec.CommandContext(ctx, "/bin/sh", filepath.Join(root, "scripts", "config-get.sh"), "--layers", key)
	cmd.Env = env
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	var out, errw bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errw
	err := cmd.Run()
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() == unset {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("setting %s: %w: %s", key, err, strings.TrimSpace(errw.String()))
	}
	for line := range strings.Lines(out.String()) {
		if v, ok := strings.CutPrefix(strings.TrimSuffix(line, "\n"), "adopter\t"); ok {
			return absolute(key, v)
		}
	}
	return "", nil
}

// unset is config-get.sh's exit for a setting no layer gives.
const unset = 3

func absolute(key, v string) (string, error) {
	if !utf8.ValidString(v) || strings.ContainsFunc(v, unicode.IsControl) {
		return "", fmt.Errorf("setting %s holds a control character", key)
	}
	if rest, ok := strings.CutPrefix(v, "~/"); ok {
		home := os.Getenv("HOME")
		if !filepath.IsAbs(home) {
			return "", fmt.Errorf("setting %s: HOME names no directory", key)
		}
		return filepath.Join(home, rest), nil
	}
	if v != "" && !filepath.IsAbs(v) {
		return "", fmt.Errorf("setting %s is neither an absolute path nor one opening with ~/", key)
	}
	return v, nil
}
