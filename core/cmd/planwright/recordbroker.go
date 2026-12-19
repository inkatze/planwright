package main

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/broker"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/recorder"
	"github.com/inkatze/planwright/core/internal/store"
)

// recordSpool names the spool a sandboxed session's step-record calls go
// through. A launch under the sandbox profile sets it, beside the broker.
const recordSpool = "PLANWRIGHT_RECORD_SPOOL"

// brokerPoll is how often a busy broker looks for a request and the call
// for its answer; brokerIdle is the longest an idle broker waits between
// looks; requestLimit is how long a call waits for its answer, a queue of
// record writes ahead of it included.
var (
	brokerPoll   = 20 * time.Millisecond
	brokerIdle   = 500 * time.Millisecond
	requestLimit = 10 * time.Minute
)

const brokerUsage = "usage: planwright record-broker --spool <dir> --worktree <dir> --scratch <dir> -- <session command...>"

// recordRequest hands one step-record call to the broker and passes back
// what it printed and its exit. It writes nothing itself: the sandbox denies
// the session its records and the core's store.
func recordRequest(ctx context.Context, spool string, args []string, out, errw io.Writer) int {
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(errw, "step-record.sh:", err)
		return exitFailed
	}
	env := map[string]string{}
	for _, e := range os.Environ() {
		if name, v, _ := strings.Cut(e, "="); strings.HasPrefix(name, "PLANWRIGHT_STEP_") {
			env[name] = v
		}
	}
	res, err := broker.Send(ctx, spool, broker.Request{Args: args, Env: env, Cwd: cwd}, brokerPoll, requestLimit)
	if err != nil {
		fmt.Fprintln(errw, "step-record.sh: the record broker:", err)
		return exitFailed
	}
	_, werr := out.Write(res.Stdout)
	_, eerr := errw.Write(res.Stderr)
	if werr != nil || eerr != nil {
		return exitFailed
	}
	return res.Code
}

// recordBrokerCmd runs a session's command beside the broker for its spool,
// and exits as the session did. It runs outside the session's sandbox, in
// the launcher's environment, and answers each request through the recorder
// in this process.
func recordBrokerCmd(ctx context.Context, args []string, clk clock.Clock, errw io.Writer) int {
	flags := flag.NewFlagSet("record-broker", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	spool := flags.String("spool", "", "the spool directory, inside the scratch")
	worktree := flags.String("worktree", "", "the session's work tree")
	scratch := flags.String("scratch", "", "the session's scratch")
	if err := flags.Parse(args); err != nil || flags.NArg() == 0 || *spool == "" || *worktree == "" || *scratch == "" {
		fmt.Fprintln(errw, brokerUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: record-broker:", err)
		return exitFailed
	}
	var sc broker.Scope
	for _, p := range []struct {
		dst  *string
		from string
	}{{&sc.Worktree, *worktree}, {&sc.Scratch, *scratch}} {
		abs, err := filepath.Abs(p.from)
		if err == nil {
			abs, err = filepath.EvalSymlinks(abs)
		}
		if err != nil {
			return fail(err)
		}
		*p.dst = abs
	}
	sp, err := filepath.EvalSymlinks(*spool)
	if err != nil {
		return fail(err)
	}
	if !strings.HasPrefix(sp, sc.Scratch+string(filepath.Separator)) {
		return fail(fmt.Errorf("the spool %s does not lie inside the scratch %s", *spool, *scratch))
	}
	tmp, err := os.MkdirTemp("", "planwright-record-broker-")
	if err != nil {
		return fail(err)
	}
	defer os.RemoveAll(tmp)

	session := exec.CommandContext(ctx, flags.Arg(0), flags.Args()[1:]...) //nolint:gosec // G204: the session command its launcher names.
	session.Stdin, session.Stdout, session.Stderr = os.Stdin, os.Stdout, os.Stderr
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer signal.Stop(sig)
	if err := session.Start(); err != nil {
		return fail(err)
	}
	serving, stop := context.WithCancel(ctx)
	served := make(chan error, 1)
	go func() {
		warn := func(err error) { fmt.Fprintln(errw, "planwright: record-broker:", err) }
		served <- broker.Serve(serving, sp, sc, tmp, broker.Serving{Poll: brokerPoll, Idle: brokerIdle, Warn: warn}, func(ctx context.Context, c broker.Call) broker.Response {
			return runRecord(ctx, clk, c)
		})
	}()
	ended := make(chan error, 1)
	go func() { ended <- session.Wait() }()
	var waited error
	for done := false; !done; {
		select {
		case s := <-sig:
			_ = session.Process.Signal(s)
		case waited = <-ended:
			done = true
		case err := <-served:
			// A broker that stopped serving leaves the session's records to
			// fail on their own; the session itself runs on.
			fmt.Fprintln(errw, "planwright: record-broker: the spool is no longer served:", err)
			served = nil
		}
	}
	stop()
	if served != nil {
		if err := <-served; err != nil && !errors.Is(err, context.Canceled) {
			fmt.Fprintln(errw, "planwright: record-broker: the spool is no longer served:", err)
		}
	}
	return exitStatus(waited)
}

// runRecord answers one accepted call through the recorder in this process,
// in the launcher's environment less the step context and the spool, with
// the call's step context added.
func runRecord(ctx context.Context, clk clock.Clock, c broker.Call) broker.Response {
	env := slices.DeleteFunc(os.Environ(), func(e string) bool {
		name, _, _ := strings.Cut(e, "=")
		return strings.HasPrefix(name, "PLANWRIGHT_STEP_") || name == recordSpool
	})
	var out, errw limited
	r := &recorder.Recorder{
		Clock: clk, BodyClock: bodyClock, Root: os.Getenv("PLANWRIGHT_ROOT"), Dir: c.Dir, Env: append(env, c.Env...),
		In: bytes.NewReader(nil), Out: &out, Err: &errw,
		Store:  func(ctx context.Context) (*store.Store, error) { return openRecorderStore(ctx, clk) },
		Switch: switches(os.Getenv("PLANWRIGHT_ROOT")),
	}
	code := r.Run(ctx, recorder.StepRecord, c.Args)
	return broker.Response{Stdout: out.Bytes(), Stderr: errw.Bytes(), Code: code}
}

// limited keeps at most broker.MaxOutput bytes of what is written to it.
type limited struct{ bytes.Buffer }

func (l *limited) Write(p []byte) (int, error) {
	if room := broker.MaxOutput - l.Len(); room < len(p) {
		if room > 0 {
			l.Buffer.Write(p[:room])
		}
		return len(p), nil
	}
	return l.Buffer.Write(p)
}

// exitStatus is the status a shell would report for the session's end.
func exitStatus(err error) int {
	var exit *exec.ExitError
	switch {
	case err == nil:
		return exitOK
	case !errors.As(err, &exit):
		return exitFailed
	}
	if ws, ok := exit.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	return exit.ExitCode()
}
