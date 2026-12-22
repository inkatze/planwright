package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/credsrc"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// exitOff is the exit of what the host has switched off: a launch the
// profile's switch leaves under the settings it had, with nothing written, and
// a daemon the operator has not enabled.
const exitOff = 3

// sandboxLaunchEvent is the event of a launch's admission or refusal in the
// decision log.
const sandboxLaunchEvent = "launch"

// probeLimit bounds the start of a trivial command under the host's sandbox.
const probeLimit = 10 * time.Second

const sandboxUsage = "usage: planwright sandbox profile --kind worker|mission-control --program <name> " +
	"--worktree <dir> --scratch <dir> --settings <file> --out <file> [--store <dir>] [--root <dir>]"

var programShape = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)

// The host's capability row and its sandbox's start, which a test stands in
// for.
var (
	sandboxHost  = detectHost
	sandboxProbe = probeSandbox
)

// detectHost reads what the host can run: Linux's sandbox needs bubblewrap
// and socat, macOS's is sandbox-exec. Any other host has none.
func detectHost() sandbox.Host {
	switch runtime.GOOS {
	case "linux":
		_, bwrap := exec.LookPath("bwrap")
		_, socat := exec.LookPath("socat")
		return sandbox.Host{SandboxCapable: bwrap == nil && socat == nil}
	case "darwin":
		_, err := os.Stat("/usr/bin/sandbox-exec")
		return sandbox.Host{SandboxCapable: err == nil}
	}
	return sandbox.Host{}
}

// probeSandbox starts a trivial command under the host's sandbox, so a host
// whose sandbox cannot start (a kernel or an AppArmor policy refusing user
// namespaces) is found before the session is launched.
func probeSandbox(ctx context.Context) error {
	ctx, cancel := clock.Within(ctx, bodyClock, probeLimit)
	defer cancel()
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "linux":
		cmd = exec.CommandContext(ctx, "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--unshare-all", "--die-with-parent", "--", "true")
	case "darwin":
		cmd = exec.CommandContext(ctx, "/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)", "/usr/bin/true")
	default:
		return errors.New("this host has no sandbox")
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// sandboxCmd is the launch path of the sandbox profile: for a session the
// profile's switch is on for, it renders the profile, admits the launch or
// refuses it, logs which, and writes the launch's settings with the profile
// merged in. With the switch off it writes nothing and exits exitOff.
func sandboxCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 || args[0] != "profile" {
		fmt.Fprintln(errw, sandboxUsage)
		return exitUsage
	}
	flags := flag.NewFlagSet("sandbox profile", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	kind := flags.String("kind", "", "worker or mission-control")
	program := flags.String("program", "", "the program the session runs for")
	worktree := flags.String("worktree", "", "the session's work tree")
	scratch := flags.String("scratch", "", "the session's scratch directory")
	base := flags.String("settings", "", "the settings the launch runs with")
	dest := flags.String("out", "", "where the merged settings are written")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	err := flags.Parse(args[1:])
	k := sandbox.Kind(*kind)
	if err != nil || flags.NArg() > 0 || (k != sandbox.Worker && k != sandbox.MissionControl) ||
		*worktree == "" || *scratch == "" || *base == "" || *dest == "" ||
		(*program != "" && !programShape.MatchString(*program)) {
		fmt.Fprintln(errw, sandboxUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: sandbox profile:", err)
		return exitFailed
	}
	p, err := readPlace(ctx, clk, *root, *dir)
	if err != nil {
		return fail(err)
	}
	st, err := p.open(ctx, clk)
	if err != nil {
		return fail(err)
	}
	rc, err := launch(ctx, st, launchRequest{
		kind: k, program: *program, worktree: *worktree, scratch: *scratch, base: *base, dest: *dest, coreHome: filepath.Dir(p.dir), root: *root,
	}, out)
	if err = errors.Join(err, st.Close()); err != nil {
		return fail(err)
	}
	return rc
}

type launchRequest struct {
	kind                                                   sandbox.Kind
	program, worktree, scratch, base, dest, coreHome, root string
}

func launch(ctx context.Context, st *store.Store, r launchRequest, out io.Writer) (int, error) {
	m, err := hookSwitches(r.root, st, nil)
	if err != nil {
		return exitFailed, err
	}
	// A launch the switch leaves off runs as before, so nothing about it is
	// judged first: a layout the profile would refuse must not refuse it.
	if !m.Live(ctx, sandbox.Slice.Name, r.program) {
		return exitOff, nil
	}
	s, err := launchSession(r)
	if err != nil {
		return exitFailed, err
	}
	h := sandboxHost()
	profile, on, err := sandbox.ForLaunch(ctx, m.Live, r.program, s, h)
	switch {
	case err != nil:
		return exitFailed, err
	case !on:
		return exitOff, nil
	}
	if findings := sandbox.Check(profile, s, h); len(findings) > 0 {
		return exitFailed, fmt.Errorf("the rendered profile fails its own check: %s", strings.Join(findings, "; "))
	}
	merged, err := mergeSettings(r.base, profile)
	if err != nil {
		return exitFailed, err
	}
	var probed error
	if h.SandboxCapable {
		probed = sandboxProbe(ctx)
	}
	sum := sha256.Sum256(profile)
	entry := store.DecisionEntry{Event: sandboxLaunchEvent, Tier: corehook.TierSandbox, Class: sandbox.Slice.Name,
		Program: r.program, Digest: "sha256:" + hex.EncodeToString(sum[:])}
	adm, err := sandbox.Admit(h, probed == nil)
	if err != nil {
		if probed != nil {
			err = fmt.Errorf("%w (%w)", err, probed)
		}
		entry.Outcome, entry.Reason = "deny", err.Error()
		return exitFailed, errors.Join(err, st.LogDecision(ctx, entry))
	}
	if err := writeNew(r.dest, merged); err != nil {
		return exitFailed, err
	}
	entry.Outcome, entry.Reason = "allow", adm.Log
	if err := st.LogDecision(ctx, entry); err != nil {
		// An admission the log does not hold is no admission.
		return exitFailed, errors.Join(err, os.Remove(r.dest))
	}
	fmt.Fprintf(out, "admitted\t%s\t%s\n", adm.Tier, adm.Log)
	return exitOK, nil
}

// launchSession is where the launched session lives: its work tree, which
// must be the top of one, read with its git directories as git keeps them,
// the scratch, the home, the core's data home and the variables that move a
// forge credential source.
func launchSession(r launchRequest) (sandbox.Session, error) {
	var resolved [2]string
	for i, p := range []string{r.worktree, r.scratch} {
		abs, err := filepath.Abs(p)
		if err == nil {
			abs, err = filepath.EvalSymlinks(abs)
		}
		if err != nil {
			return sandbox.Session{}, err
		}
		resolved[i] = abs
	}
	s := sandbox.Discover(resolved[0])
	if s.Worktree != resolved[0] {
		return sandbox.Session{}, fmt.Errorf("%s is not the top of a work tree", r.worktree)
	}
	home, err := os.UserHomeDir()
	if err == nil {
		home, err = filepath.EvalSymlinks(home)
	}
	if err != nil {
		return sandbox.Session{}, fmt.Errorf("the home cannot be read: %w", err)
	}
	s.Kind, s.Scratch, s.Home, s.CoreHome = r.kind, resolved[1], home, r.coreHome
	if landed, err := filepath.EvalSymlinks(r.coreHome); err == nil {
		s.CoreHome = landed
	}
	s.ConfigEnv = map[string]string{}
	for _, name := range credsrc.Movers() {
		if v, ok := os.LookupEnv(name); ok {
			s.ConfigEnv[name] = v
		}
	}
	return s, nil
}

// mergeSettings is the launch's settings with the profile's sandbox block
// added and its deny rules joined to the settings' own. Settings carrying a
// sandbox block of their own are refused, in any letter case: the profile's
// would not be the only one read.
func mergeSettings(path string, profile []byte) ([]byte, error) {
	b, err := os.ReadFile(path) //nolint:gosec // G304: the launch's own settings profile, which the launcher names.
	if err != nil {
		return nil, err
	}
	var settings map[string]json.RawMessage
	if err := json.Unmarshal(b, &settings); err != nil || settings == nil {
		return nil, fmt.Errorf("%s is not a settings object", path)
	}
	for key := range settings {
		if strings.EqualFold(key, "sandbox") {
			return nil, fmt.Errorf("%s carries a sandbox block of its own", path)
		}
	}
	var p struct {
		Sandbox     json.RawMessage `json:"sandbox"`
		Permissions struct {
			Deny []string `json:"deny"`
		} `json:"permissions"`
	}
	if err := json.Unmarshal(profile, &p); err != nil {
		return nil, err
	}
	perms := map[string]json.RawMessage{}
	if raw, ok := settings["permissions"]; ok {
		if err := json.Unmarshal(raw, &perms); err != nil || perms == nil {
			return nil, fmt.Errorf("%s holds permissions that are not an object", path)
		}
	}
	var deny []string
	if raw, ok := perms["deny"]; ok {
		if err := json.Unmarshal(raw, &deny); err != nil {
			return nil, fmt.Errorf("%s holds a deny list that is not a list of rules", path)
		}
	}
	for _, rule := range p.Permissions.Deny {
		if !slices.Contains(deny, rule) {
			deny = append(deny, rule)
		}
	}
	if perms["deny"], err = json.Marshal(deny); err != nil {
		return nil, err
	}
	if settings["permissions"], err = json.Marshal(perms); err != nil {
		return nil, err
	}
	settings["sandbox"] = p.Sandbox
	return json.MarshalIndent(settings, "", "  ")
}

// writeNew writes a file that must not exist yet, readable by its owner
// alone: a file already there, or a link, is never written through.
func writeNew(path string, b []byte) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600) //nolint:gosec // G304: the launch's own state file, which the launcher names.
	if err != nil {
		return err
	}
	_, err = f.Write(b)
	if err = errors.Join(err, f.Close()); err != nil {
		return errors.Join(err, os.Remove(path))
	}
	return nil
}
