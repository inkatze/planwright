package service

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// scopeLimit bounds one call on the user's service manager.
const scopeLimit = 10 * time.Second

// verbatimSince is the systemd whose systemd-run first takes
// --expand-environment. Without it a variable reference in a worker's
// arguments is replaced by its value.
const verbatimSince = 254

// release is the version systemd's own programs give on their first line.
var release = regexp.MustCompile(`^systemd ([0-9]+)`)

const scopePrefix = "planwright-worker-"

// scopeName is the unit name of a session's control group scope.
func scopeName(session string) string { return scopePrefix + session }

// scopedTo are the sessions whose worker scopes a control group's path runs
// through. The kernel marks the path of a group that is gone.
func scopedTo(group string) []string {
	var out []string
	for _, unit := range strings.FieldsFunc(group, func(r rune) bool { return r == '/' || r == '\n' }) {
		if session, ok := strings.CutPrefix(strings.TrimSuffix(unit, " (deleted)"), scopePrefix); ok {
			if session, ok = strings.CutSuffix(session, ".scope"); ok {
				out = append(out, session)
			}
		}
	}
	return out
}

// Systemd is the user's systemd manager, which holds each worker in a scope
// of its own: a process the worker started stays in it when it leaves its
// parent or its process group, and leaves it only when its user moves it out.
type Systemd struct {
	Clock clock.Clock
	// Run and Control are systemd-run and systemctl.
	Run, Control string
}

func (s Systemd) control(args ...string) (string, error) {
	out, err := s.ask(s.Control, append([]string{"--user"}, args...)...)
	if err != nil {
		return "", fmt.Errorf("systemctl --user %s: %w", args[0], err)
	}
	return out, nil
}

func (s Systemd) ask(name string, args ...string) (string, error) {
	ctx, cancel := clock.Within(context.Background(), s.Clock, scopeLimit)
	defer cancel()
	//nolint:gosec // G204: the host's own systemctl or systemd-run, with a unit name built here.
	out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	said := strings.TrimSpace(string(out))
	if err != nil {
		return "", fmt.Errorf("%w: %s", err, said)
	}
	return said, nil
}

// Answers reports whether the manager takes calls and its launcher passes a
// worker's arguments on as they are, and why not.
func (s Systemd) Answers() error {
	if _, err := s.control("show", "--property=Version", "--value"); err != nil {
		return err
	}
	said, err := s.ask(s.Run, "--version")
	if err != nil {
		return fmt.Errorf("systemd-run --version: %w", err)
	}
	v := release.FindStringSubmatch(said)
	if v == nil {
		return errors.New("systemd-run does not say its version, so workers get no scope")
	}
	if n, err := strconv.Atoi(v[1]); err != nil || n < verbatimSince {
		return fmt.Errorf("systemd %s is older than %d, whose systemd-run is the first that can leave a worker's arguments as they are, so workers get no scope", v[1], verbatimSince)
	}
	return nil
}

// Scope is the scope of one session's worker.
func (s Systemd) Scope(session string) supervisor.Scope { return scope{s, scopeName(session)} }

type scope struct {
	s    Systemd
	name string
}

// Wrap starts the command in the scope. systemd-run makes the scope around
// itself and becomes the command, so the process keeps its id and its pipes.
func (c scope) Wrap(name string, args []string) (string, []string) {
	return c.s.Run, append([]string{"--user", "--scope", "--quiet", "--collect", "--expand-environment=no", "--unit=" + c.name, "--", name}, args...)
}

// Kill ends what is left in the scope. An empty scope is gone, and ending it
// is no failure.
func (c scope) Kill() error {
	state, err := c.s.control("show", "--property=ActiveState", "--value", c.name+".scope")
	if err != nil || state != "active" {
		return err
	}
	if _, err := c.s.control("kill", "--signal=SIGKILL", c.name+".scope"); err != nil {
		if state, serr := c.s.control("show", "--property=ActiveState", "--value", c.name+".scope"); serr == nil && state != "active" {
			return nil
		}
		return err
	}
	return nil
}
