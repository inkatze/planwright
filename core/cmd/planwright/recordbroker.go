package main

import (
	"bytes"
	"context"
	"flag"
	"fmt"
	"io"
	"os"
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

// brokerReady is the mark a serving broker leaves in its spool.
const brokerReady = ".ready"

const brokerUsage = "usage: planwright record-broker --spool <dir> --worktree <dir> --scratch <dir> --session <pid>"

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
	var res broker.Response
	// A signal ends the wait through its context, so the request is taken
	// back rather than left for the broker to run after a retry.
	if sig := interrupted(ctx, func(c context.Context) {
		res, err = broker.Send(c, bodyClock, spool, broker.Request{Args: args, Env: env, Cwd: cwd}, brokerPoll, requestLimit)
	}); sig != nil {
		fmt.Fprintln(errw, "step-record.sh: interrupted while the record broker held the call")
		if sig == syscall.SIGHUP {
			return exitHangup
		}
		return exitInterrupted
	}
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

// sessionParent is the process the broker was started by, which it serves
// while that process lives; brokerWatch is how often it looks.
var (
	sessionParent = os.Getppid
	brokerWatch   = 100 * time.Millisecond
)

// recordBrokerCmd serves a session's spool for as long as the session
// lives. The session's own process starts it in the background and then
// becomes the session, so the launcher's record of the session's pid, and
// any signal sent to it, reach the session itself. The broker runs outside
// the session's sandbox, in the launcher's environment, and answers each
// request through the recorder in this process.
func recordBrokerCmd(ctx context.Context, args []string, clk clock.Clock, errw io.Writer) int {
	flags := flag.NewFlagSet("record-broker", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	spool := flags.String("spool", "", "the spool directory, inside the scratch")
	worktree := flags.String("worktree", "", "the session's work tree")
	scratch := flags.String("scratch", "", "the session's scratch")
	session := flags.Int("session", 0, "the session's pid, the broker's parent")
	if err := flags.Parse(args); err != nil || flags.NArg() != 0 || *spool == "" || *worktree == "" || *scratch == "" || *session <= 1 {
		fmt.Fprintln(errw, brokerUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: record-broker:", err)
		return exitFailed
	}
	if sessionParent() != *session {
		return fail(fmt.Errorf("process %d did not start this broker, so it is not the session's", *session))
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

	ctx, unsignal := signal.NotifyContext(ctx, notIgnored(os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)...)
	defer unsignal()
	serving, stop := context.WithCancel(ctx)
	watched := make(chan struct{})
	defer func() {
		stop()
		<-watched
	}()
	go func() {
		defer close(watched)
		for {
			select {
			case <-serving.Done():
				return
			case <-bodyClock.After(brokerWatch):
				if sessionParent() != *session {
					stop()
					return
				}
			}
		}
	}()
	warn := func(err error) { fmt.Fprintln(errw, "planwright: record-broker:", err) }
	// The session's process waits for this mark before it becomes the
	// session, so a broker that failed to start stops the launch at once
	// rather than every record call waiting out its limit.
	ready := func() error { return os.WriteFile(filepath.Join(sp, brokerReady), nil, 0o600) }
	err = broker.Serve(serving, sp, sc, tmp, broker.Serving{Poll: brokerPoll, Idle: brokerIdle, Warn: warn, Ready: ready, Clock: bodyClock, Limit: requestLimit}, func(ctx context.Context, c broker.Call) broker.Response {
		return runRecord(ctx, clk, c)
	})
	if serving.Err() != nil {
		return exitOK
	}
	return fail(fmt.Errorf("the spool is no longer served: %w", err))
}

// notIgnored is those of sigs the process does not ignore. A broker started
// in the background inherits an ignored interrupt, and asking to be told of
// a signal would undo that, so a terminal's interrupt would end it.
func notIgnored(sigs ...os.Signal) []os.Signal {
	return slices.DeleteFunc(sigs, signal.Ignored)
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
		Group:  true,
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
