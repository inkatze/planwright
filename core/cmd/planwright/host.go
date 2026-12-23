package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
)

const hostUsage = "usage: planwright host enable|disable service --approval <record> --commit <sha> [--store <dir>] [--root <dir>]"

// currentName is the link, in the core's data home, to the install the daemon
// starts from: a unit names it, so an update does not leave the unit pointing
// at an install that is gone. It exists only while service mode is enabled.
const currentName = "current"

// hostCmd records the operator's yes, or its withdrawal, for a host
// capability. It installs and starts nothing: the unit is the operator's own
// to install.
func hostCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	usage := func() int {
		fmt.Fprintln(errw, hostUsage)
		return exitUsage
	}
	if len(args) == 0 || (args[0] != "enable" && args[0] != "disable") {
		return usage()
	}
	flags := flag.NewFlagSet("host", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	approval := flags.String("approval", "", "the operator's approval record")
	commit := flags.String("commit", "", "the commit the record names")
	named, err := positionals(flags, args[1:])
	if err != nil || len(named) != 1 || named[0] != store.CapabilityService {
		return usage()
	}
	linked, err := setHost(ctx, clk, *root, *dir, args[0] == "enable", *approval, *commit)
	if err != nil {
		fmt.Fprintln(errw, "planwright: host:", err)
		return exitFailed
	}
	said := []string{"host", store.CapabilityService, args[0] + "d"}
	if linked != "" {
		said = append(said, oneLine(linked))
	}
	fmt.Fprintln(out, strings.Join(said, "\t"))
	return exitOK
}

// setHost enables or disables service mode, and gives the install it linked for
// the unit to start, "" when it disabled.
func setHost(ctx context.Context, clk clock.Clock, root, dir string, on bool, approval, commit string) (linked string, err error) {
	if root == "" {
		return "", errNoRoot
	}
	if dir == "" {
		if dir, err = installedStore(); err != nil {
			return "", err
		}
	}
	if err := store.Present(dir); err != nil {
		return "", err
	}
	s, err := openStore(ctx, clk, root, dir)
	if err != nil {
		return "", err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	home := filepath.Dir(dir)
	if !on {
		if err := s.SetCapability(ctx, store.CapabilityService, false, approval, commit); err != nil {
			return "", err
		}
		return "", dropCurrent(home)
	}
	if root, err = filepath.Abs(root); err != nil {
		return "", err
	}
	root = landed(root)
	// Made before the record is spent, since a record may be good for one use
	// only and the host may not take the link.
	next, err := readyCurrent(home, root)
	if err != nil {
		return "", err
	}
	if err := s.SetCapability(ctx, store.CapabilityService, true, approval, commit); err != nil {
		return "", errors.Join(err, os.Remove(next)) //nolint:gosec // G703: the link just made beside the store.
	}
	return root, placeCurrent(home, next)
}

// pointCurrent makes the link name root, in one step, so nothing reads it
// missing. Anything there that is no link is not the core's to replace.
func pointCurrent(home, root string) error {
	if at, err := os.Readlink(filepath.Join(home, currentName)); err == nil && at == root {
		return nil
	}
	next, err := readyCurrent(home, root)
	if err != nil {
		return err
	}
	return placeCurrent(home, next)
}

// readyCurrent makes the link to root beside its place, for placeCurrent to
// put there, and gives where it is.
func readyCurrent(home, root string) (string, error) {
	link := filepath.Join(home, currentName)
	if _, err := os.Readlink(link); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return "", fmt.Errorf("%s is not a link the core made: %w", link, err)
	}
	next := fmt.Sprintf("%s.%d", link, os.Getpid())
	return next, os.Symlink(root, next)
}

func placeCurrent(home, next string) error {
	//nolint:gosec // G703: fixed names beside the store.
	if err := os.Rename(next, filepath.Join(home, currentName)); err != nil {
		return errors.Join(err, os.Remove(next)) //nolint:gosec // G703: as above.
	}
	return nil
}

func dropCurrent(home string) error {
	link := filepath.Join(home, currentName)
	if _, err := os.Readlink(link); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		return fmt.Errorf("%s is not a link the core made: %w", link, err)
	}
	return os.Remove(link)
}

// capability is one thing service mode needs or uses of the host.
type capability struct {
	name   string
	detail string
	lacks  error
}

const doctorHostUsage = "usage: planwright doctor host [--store <dir>] [--root <dir>]"

// doctorHost prints each capability of this host for service mode and each
// lack: capability, its name, present or lacking, and what was found. A
// running daemon's failing duties follow, one line each. It makes no store, and
// opening one migrates it as every command does.
func doctorHost(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("doctor host", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if flags.Parse(args) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, doctorHostUsage)
		return exitUsage
	}
	if *root == "" {
		fmt.Fprintln(errw, "planwright: doctor host:", errNoRoot)
		return exitFailed
	}
	at := *dir
	var err error
	if at == "" {
		at, err = installedStore()
	}
	storeAt, yes := hostStore(ctx, clk, *root, at, err)
	daemon, status := hostDaemon(ctx, clk, at)
	scopes := capability{name: "control-groups", detail: "each worker runs in a scope of the user's service manager"}
	_, scopes.lacks = hostScopes(clk)
	claude := capability{name: "claude"}
	claude.detail, claude.lacks = exec.LookPath("claude")
	for _, c := range []capability{storeAt, yes, daemon, scopes, hostSandbox(ctx), hostChannel(ctx, clk, *root, filepath.Dir(at)), claude, hostUpdates(landed(*root))} {
		state, detail := "present", c.detail
		if c.lacks != nil {
			state, detail = "lacking", c.lacks.Error()
		}
		fmt.Fprintf(out, "capability\t%s\t%s\t%s\n", c.name, state, oneLine(detail))
	}
	for _, duty := range slices.Sorted(maps.Keys(status.Failing)) {
		fmt.Fprintf(out, "failing\t%s\t%s\n", oneLine(duty), oneLine(status.Failing[duty]))
	}
	return exitOK
}

// hostStore says whether the store opens, and whether it holds the operator's
// yes for service mode.
func hostStore(ctx context.Context, clk clock.Clock, root, dir string, err error) (storeAt, yes capability) {
	storeAt, yes = capability{name: "store", detail: dir}, capability{name: "service-mode"}
	var s *store.Store
	if err == nil {
		// Never made here: a store that is not there is the lack to show.
		if err = store.Present(dir); err == nil {
			s, err = openStore(ctx, clk, root, dir)
		}
	}
	if err != nil {
		storeAt.lacks = err
		yes.lacks = errors.New("the store cannot be read, so no operator's yes is known")
		return storeAt, yes
	}
	c, err := s.Capability(ctx, store.CapabilityService)
	storeAt.lacks = s.Close()
	switch {
	case err != nil:
		yes.lacks = err
	case !c.Enabled:
		yes.lacks = errors.New("the operator has not enabled it on this host, so timers run at core calls once it is live")
	default:
		yes.detail = "enabled by the operator at " + c.At.Format(time.RFC3339)
		link := filepath.Join(filepath.Dir(dir), currentName)
		if _, err := os.Stat(link); err != nil {
			yes.lacks = fmt.Errorf("enabled, but the link a unit starts from names no install (%w); planwright service run from the installed version renews it", err)
		}
	}
	return storeAt, yes
}

func hostDaemon(ctx context.Context, clk clock.Clock, dir string) (capability, service.Status) {
	c := capability{name: "daemon"}
	res, err := service.Ask(ctx, clk, dir, askLimit, service.Request{Op: service.OpStatus})
	if err == nil && res.Status == nil {
		err = errors.New("the daemon answered with no status")
	}
	if err != nil {
		c.lacks = err
		return c, service.Status{}
	}
	st := *res.Status
	switched := "its live switch is off"
	if st.Live {
		switched = "live"
	}
	c.detail = fmt.Sprintf("process %d serves %s from %s since %s, %s, %d worker(s)",
		st.PID, st.Version, st.Root, st.Since.UTC().Format(time.RFC3339), switched, len(st.Workers))
	return c, st
}

func hostSandbox(ctx context.Context) capability {
	c := capability{name: "sandbox", detail: "the host's sandbox starts"}
	if !sandboxHost().SandboxCapable {
		c.lacks = errors.New("the host has no sandbox the core can start")
		return c
	}
	c.lacks = sandboxProbe(ctx)
	return c
}

// hostChannel says whether a push reaches anyone: on the channels that lack
// here the seam takes it and shows no one.
func hostChannel(ctx context.Context, clk clock.Clock, root, home string) capability {
	c := capability{name: "notifications"}
	channel, err := installScript(ctx, clk, seamLimit, seamEnv(root, home), "/bin/sh", filepath.Join(root, "scripts", "resolve-notification-channel.sh"))
	c.detail, c.lacks = "pushes go to the "+channel+" channel", err
	if err == nil && (channel == "none" || channel == "statusline") {
		c.lacks = fmt.Errorf("notification_channel is %s, so a push reaches no one", channel)
	}
	return c
}

// pluginInstall reports whether root is an install Claude Code keeps, not a
// checkout.
func pluginInstall(root string) bool { return strings.Contains(root, "/plugins/cache/") }

// hostUpdates says whether the daemon can follow an update: it reads the
// install from Claude Code's own record, through jq.
func hostUpdates(root string) capability {
	c := capability{name: "updates", detail: "the daemon moves to the installed version"}
	if !pluginInstall(root) {
		c.lacks = fmt.Errorf("%s is not a plugin install, so the daemon stays on it", root)
		return c
	}
	if _, err := exec.LookPath("jq"); err != nil {
		c.lacks = fmt.Errorf("the installed version cannot be read: %w", err)
	}
	return c
}
