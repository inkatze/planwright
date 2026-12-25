package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/recorder"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/tiers"
)

// storeOverride names a store directory for a build that is not a release:
// a test's, never the operator's, which only a release build opens.
const storeOverride = "PLANWRIGHT_CORE_STORE"

// The store's lock wait and snapshot count as config/defaults.yml ships
// them. A recorder call opens the store to read one switch, and reading the
// two settings costs more than the call; nothing reads them yet.
const (
	storeBusyTimeout = 5 * time.Second
	storeSnapshots   = 7
)

// The seams a test stands in for: the running executable, the host's clock
// (what the shell bodies read, and what the record broker's and the sandbox
// probe's waits run on), and the replacing of this process by one of them.
var (
	executable                 = os.Executable
	bodyClock      clock.Clock = clock.Real{}
	replaceProcess             = syscall.Exec
)

var errNoStore = recorder.ErrNoStore

// storeDir is where this executable keeps its store. The launcher installs a
// release build at <data home>/<version>/<os>-<arch>/planwright, and the
// store sits beside the versions, so no environment a session sets moves it;
// an executable anywhere else has none.
func storeDir() (string, error) {
	if !store.Release() {
		if dir := os.Getenv(storeOverride); dir != "" {
			return dir, nil
		}
		return "", errNoStore
	}
	exe, err := executable()
	if err == nil {
		exe, err = filepath.EvalSymlinks(exe)
	}
	if err != nil {
		return "", err
	}
	return releaseStore(exe)
}

// releaseStore is the store of a release executable at exe.
func releaseStore(exe string) (string, error) {
	platform := filepath.Dir(exe)
	if filepath.Base(platform) != runtime.GOOS+"-"+runtime.GOARCH || filepath.Base(filepath.Dir(platform)) != version {
		return "", errNoStore
	}
	return filepath.Join(filepath.Dir(filepath.Dir(platform)), "store"), nil
}

func openRecorderStore(ctx context.Context, clk clock.Clock) (*store.Store, error) {
	dir, err := storeDir()
	if err != nil {
		return nil, err
	}
	return store.Open(ctx, store.Options{Dir: dir, BusyTimeout: storeBusyTimeout, Snapshots: storeSnapshots, Clock: clk})
}

// mustAllowHolds runs the must-allow set over the engine as built.
func mustAllowHolds(root string) error {
	e, fixtures, err := build(root)
	if err != nil {
		return err
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		return err
	}
	if why := mustallow.Check(e, cases, fixtures).Failure(); why != "" {
		return errors.New(why)
	}
	return nil
}

// switches builds the live-switch mechanism over a store, with every slice
// this executable holds.
func switches(root string) func(*store.Store) (*liveswitch.Mechanism, error) {
	return func(st *store.Store) (*liveswitch.Mechanism, error) {
		return liveswitch.New(st, liveswitch.Options{
			Slices:      append(recorder.Slices(), readiness.Slice, sessions.Slice, admission.Slice, tiers.Slice),
			Window:      liveswitch.ConfigWindow(root),
			EarlyGoLive: liveswitch.ConfigEarlyGoLive(root),
			MustAllow:   func() (string, error) { return "", mustAllowHolds(root) },
			Rules:       liveswitch.NoRules,
		})
	}
}

// recorderCmd answers a call of scripts/step-record.sh or scripts/step-run.sh.
// With the record spool named, a step-record call is a sandboxed session's
// and goes to the broker beside it, never written here.
func recorderCmd(ctx context.Context, script string, args []string, clk clock.Clock, out, errw io.Writer) int {
	if spool := os.Getenv(recordSpool); spool != "" && script == recorder.StepRecord {
		return recordRequest(ctx, spool, args, out, errw)
	}
	dir, err := os.Getwd()
	if err != nil {
		fmt.Fprintf(errw, "%s.sh: %v\n", script, err)
		return exitFailed
	}
	root := os.Getenv("PLANWRIGHT_ROOT")
	r := &recorder.Recorder{
		Clock: clk, BodyClock: bodyClock, Root: root, Dir: dir, Env: os.Environ(),
		In: os.Stdin, Out: out, Err: errw,
		Store:   func(ctx context.Context) (*store.Store, error) { return openRecorderStore(ctx, clk) },
		Switch:  switches(root),
		Replace: replaceProcess,
	}
	return r.Run(ctx, script, args)
}
