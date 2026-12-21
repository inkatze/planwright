// Package broker carries a sandboxed session's step-record calls to a
// process outside its sandbox, which writes the records the sandbox denies
// the session. The two meet in a spool directory inside the session's
// scratch: the Linux sandbox opens no Unix socket to the session and gives
// it no host loopback, so a file the session writes is the one way in. The
// broker treats every request as untrusted: it runs the record verbs alone,
// in the session's own worktree, with only the session's step context, and
// reads a file for the session only from inside its worktree or scratch.
package broker

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// ExitRefused is the exit of a request the broker refused: the record
// verbs' usage exit, since their 3 means a lookup found no record.
const ExitRefused = 2

// The most bytes of a request read, and of one stream of an answer kept.
const (
	MaxRequest = 1 << 20
	MaxOutput  = 16 << 20
)

// ErrRefused is returned for a request the broker will not run.
var ErrRefused = errors.New("the record broker refused the request")

// Scope is the session the broker serves: its worktree and scratch.
type Scope struct {
	Worktree, Scratch string
}

// Request is one step-record call as the session made it: its arguments,
// its step context, the directory it ran in, and when the call stops
// waiting for its answer.
type Request struct {
	Args     []string          `json:"args"`
	Env      map[string]string `json:"env,omitempty"`
	Cwd      string            `json:"cwd"`
	Deadline time.Time         `json:"deadline"`
}

// Response is what the call printed and how it exited.
type Response struct {
	Stdout []byte `json:"stdout"`
	Stderr []byte `json:"stderr"`
	Code   int    `json:"code"`
}

// Call is a request the broker accepted, as the recorder runs it.
type Call struct {
	Args []string
	// Env is the step context as NAME=value entries, to add to the broker's
	// own environment.
	Env []string
	Dir string
}

// verbs are the record verbs the broker runs. status posts a commit status
// to the forge, an outward act no sandboxed session makes.
var verbs = []string{
	"new-run", "begin", "write", "supersede", "list", "render", "regenerate", "fingerprint", "lookup",
	"heads", "untrue", "args-digest", "excerpt",
}

// worktreeless are the record verbs that read no worktree, which the body
// refuses a --worktree for.
var worktreeless = []string{"excerpt", "args-digest"}

var (
	stepName = regexp.MustCompile(`^PLANWRIGHT_STEP_[A-Z][A-Z_]*$`)
	idShape  = regexp.MustCompile(`^[0-9a-f]{32}$`)
)

func refused(format string, args ...any) error {
	return fmt.Errorf("%w: "+format, append([]any{ErrRefused}, args...)...)
}

// Accept holds a request to what the broker runs, copying each file it is
// asked to read into tmp, a directory the session cannot write.
func Accept(r Request, sc Scope, tmp string) (Call, error) {
	dir, err := inside(r.Cwd, "", sc.Worktree)
	if err != nil {
		return Call{}, refused("the call's directory: %v", err)
	}
	for _, a := range r.Args {
		if strings.ContainsRune(a, 0) {
			return Call{}, refused("an argument holds a NUL")
		}
	}
	args := slices.Clone(r.Args)
	if len(args) >= 2 && args[0] == "--worktree" {
		if _, err := inside(args[1], dir, sc.Worktree); err != nil || resolve(args[1], dir) != sc.Worktree {
			return Call{}, refused("--worktree names another work tree than the session's")
		}
		args = args[2:]
	}
	at := 0
	if len(args) == 0 || !slices.Contains(worktreeless, args[0]) {
		// The call runs on the worktree as resolved here, never re-resolved
		// by the body from a path the session can swap for a link meanwhile.
		args = append([]string{"--worktree", sc.Worktree}, args...)
		at = 2
	} else if len(r.Args) > 0 && r.Args[0] == "--worktree" {
		return Call{}, refused("%s reads no worktree, so it takes no --worktree", args[0])
	}
	if at >= len(args) || !slices.Contains(verbs, args[at]) {
		if at < len(args) && args[at] == "status" {
			return Call{}, refused("status posts to the forge, which a sandboxed session does not reach")
		}
		return Call{}, refused("not a record verb the broker runs")
	}
	for i := at + 1; i < len(args); i++ {
		// excerpt takes exactly one operand, so even one that reads as an
		// option is the file the body would read.
		read := args[at] == "excerpt" && i == at+1
		if args[i] == "--excerpt-file" && i+1 < len(args) {
			i++
			read = true
		}
		if !read {
			continue
		}
		copied, err := copyIn(args[i], dir, sc, tmp)
		if err != nil {
			return Call{}, refused("the file %s: %v", args[i], err)
		}
		args[i] = copied
	}
	var env []string
	for _, name := range slices.Sorted(mapsKeys(r.Env)) {
		v := r.Env[name]
		switch {
		case !stepName.MatchString(name):
			return Call{}, refused("%s is not a step context variable", name)
		case strings.ContainsAny(v, "\x00\n\r") || len(v) > 4096:
			return Call{}, refused("%s holds a value no step context holds", name)
		case name == "PLANWRIGHT_STEP_WORKTREE" && resolve(v, dir) != sc.Worktree:
			return Call{}, refused("PLANWRIGHT_STEP_WORKTREE names another work tree than the session's")
		}
		if name == "PLANWRIGHT_STEP_WORKTREE" {
			v = sc.Worktree
		}
		env = append(env, name+"="+v)
	}
	return Call{Args: args, Env: env, Dir: sc.Worktree}, nil
}

func mapsKeys(m map[string]string) func(func(string) bool) {
	return func(yield func(string) bool) {
		for k := range m {
			if !yield(k) {
				return
			}
		}
	}
}

// resolve is p, relative to dir when not absolute, through its links; "" when
// it cannot be followed.
func resolve(p, dir string) string {
	if !filepath.IsAbs(p) {
		p = filepath.Join(dir, p)
	}
	r, err := filepath.EvalSymlinks(p)
	if err != nil {
		return ""
	}
	return r
}

// inside resolves p and holds it to one of roots, or below it.
func inside(p, dir string, roots ...string) (string, error) {
	r := resolve(p, dir)
	if r == "" {
		return "", errors.New("it cannot be followed")
	}
	for _, root := range roots {
		if root != "" && (r == root || strings.HasPrefix(r, root+string(filepath.Separator))) {
			return r, nil
		}
	}
	return "", errors.New("it lies outside the session's worktree and scratch")
}

// copyIn copies a file the session asks the broker to read, from inside its
// worktree or scratch, into tmp, opened through a root that refuses any link
// out of it, so a link swapped in after the check leads nowhere else.
func copyIn(p, dir string, sc Scope, tmp string) (string, error) {
	r, err := inside(p, dir, sc.Worktree, sc.Scratch)
	if err != nil {
		return "", err
	}
	base := sc.Worktree
	if !strings.HasPrefix(r, sc.Worktree+string(filepath.Separator)) {
		base = sc.Scratch
	}
	root, err := os.OpenRoot(base)
	if err != nil {
		return "", err
	}
	defer root.Close()
	rel, err := filepath.Rel(base, r)
	if err != nil {
		return "", err
	}
	in, err := openRegular(root, rel)
	if err != nil {
		return "", err
	}
	defer in.Close()
	out, err := os.CreateTemp(tmp, "excerpt-*")
	if err != nil {
		return "", err
	}
	n, err := io.Copy(out, io.LimitReader(in, MaxOutput+1))
	if err == nil && n > MaxOutput {
		err = errors.New("longer than an excerpt file may be")
	}
	if err := errors.Join(err, out.Close()); err != nil {
		return "", errors.Join(err, os.Remove(out.Name()))
	}
	return out.Name(), nil
}

// Serving is how Serve runs: how often it looks for a request, and where it
// reports an answer it could not leave, which costs that one request alone.
type Serving struct {
	// Poll is the wait after a scan that found a request; each scan that
	// finds none doubles it, up to Idle.
	Poll, Idle time.Duration
	Warn       func(error)
	// Clock is what the waits and a request's deadline are read on.
	Clock clock.Clock
	// Limit is the longest one call runs, whatever deadline its request
	// names: the session writes that deadline. Zero sets no limit.
	Limit time.Duration
	// Ready names the mark Serve leaves in the spool once it holds it. It is
	// made new through the held spool, so a link the session planted under
	// that name fails the start rather than being followed. "" leaves none.
	Ready string
}

// warn reports err where the broker's warnings go, if anywhere.
func (sv Serving) warn(err error) {
	if sv.Warn != nil {
		sv.Warn(err)
	}
}

// next is the wait after a scan, from the last wait and whether the scan
// found a request.
func (sv Serving) next(last time.Duration, found bool) time.Duration {
	if found || last < sv.Poll {
		return sv.Poll
	}
	return min(2*last, max(sv.Idle, sv.Poll))
}

// Serve answers the requests the session leaves in spool until ctx ends,
// one at a time. It holds the spool directory it opened at the start, so a
// spool the session swaps for a link leads nowhere else, and it reads no
// request and writes no answer through a link.
func Serve(ctx context.Context, spool string, sc Scope, tmp string, sv Serving, run func(context.Context, Call) Response) error {
	root, err := os.OpenRoot(spool)
	if err != nil {
		return err
	}
	defer root.Close()
	if sv.Ready != "" {
		mark, err := root.OpenFile(sv.Ready, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
		if err != nil {
			return err
		}
		if err := mark.Close(); err != nil {
			return err
		}
	}
	wait := sv.Poll
	failing, stuck := false, false
	for {
		// A spool the session made unreadable, or readable but not
		// writable, stops nothing: the broker says so and looks again, as
		// it does after any idle scan. It says so once when the trouble
		// starts and once when it ends, so a session cannot fill the
		// broker's log by keeping its spool that way.
		took, blocked, err := serveOnce(ctx, root, sc, tmp, sv, run)
		switch {
		case err != nil && !failing:
			failing = true
			sv.warn(fmt.Errorf("the spool cannot be read: %w", err))
		case err == nil && failing:
			failing = false
			sv.warn(errors.New("the spool can be read again"))
		}
		switch {
		case blocked != nil && !stuck:
			stuck = true
			sv.warn(fmt.Errorf("a request cannot be taken or answered: %w", blocked))
		// Only a scan that took and answered a request shows the trouble
		// has ended; one that found nothing shows nothing.
		case took && blocked == nil && err == nil && stuck:
			stuck = false
			sv.warn(errors.New("requests can be taken and answered again"))
		}
		wait = sv.next(wait, took)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-sv.Clock.After(wait):
		}
	}
}

// serveOnce scans the spool once. took says whether it took any request;
// blocked is the first request it could not take or answer, if any. A scan
// that takes nothing reads as idle, so the broker backs off from requests
// it cannot take.
func serveOnce(ctx context.Context, root *os.Root, sc Scope, tmp string, sv Serving, run func(context.Context, Call) Response) (took bool, blocked, err error) {
	d, err := root.Open(".")
	if err != nil {
		return false, nil, err
	}
	entries, err := d.ReadDir(-1)
	if err := errors.Join(err, d.Close()); err != nil {
		return false, nil, err
	}
	for _, e := range entries {
		id, ok := strings.CutSuffix(e.Name(), ".req")
		if !ok || !idShape.MatchString(id) || !e.Type().IsRegular() {
			continue
		}
		res, err := answer(ctx, root, e.Name(), sc, tmp, sv, run)
		// A request its caller withdrew after the scan listed it is gone,
		// not blocked.
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err == nil {
			took = true
			err = reply(root, id, res)
		}
		if err != nil && blocked == nil {
			blocked = fmt.Errorf("request %s: %w", id, err)
		}
	}
	return took, blocked, nil
}

// answer reads one request, takes it from the spool, and runs it or says
// why not. A request it cannot take from the spool it neither runs nor
// answers: it would be found and run again on every scan.
func answer(ctx context.Context, root *os.Root, name string, sc Scope, tmp string, sv Serving, run func(context.Context, Call) Response) (Response, error) {
	clk := sv.Clock
	b, err := readRegular(root, name)
	if rerr := root.Remove(name); rerr != nil {
		return Response{}, rerr
	}
	var r Request
	if err == nil {
		err = json.Unmarshal(b, &r)
	}
	var c Call
	if err == nil && !clk.Now().Before(r.Deadline) {
		// The call gave up on this answer, and may be made again: running it
		// now would write its record twice.
		err = refused("the call stopped waiting for this answer")
	}
	if err == nil {
		work, werr := os.MkdirTemp(tmp, "call-")
		if werr != nil {
			return Response{Stderr: []byte("step-record.sh: the record broker cannot run the call: " + werr.Error() + "\n"), Code: 1}, nil
		}
		defer os.RemoveAll(work)
		c, err = Accept(r, sc, work)
	}
	if err != nil {
		if !errors.Is(err, ErrRefused) {
			err = refused("the request cannot be read: %v", err)
		}
		return Response{Stderr: []byte("step-record.sh: " + err.Error() + "\n"), Code: ExitRefused}, nil
	}
	// The call ends when its caller stops waiting, and at the broker's own
	// limit at the latest: a body stalled on a file the session planted holds
	// the serial broker no longer than that.
	left := r.Deadline.Sub(clk.Now())
	if sv.Limit > 0 {
		left = min(left, sv.Limit)
	}
	bounded, cancel := clock.Within(ctx, clk, left)
	defer cancel()
	return run(bounded, c), nil
}

// openRegular opens a regular file under root, never through a link at its
// last name. O_NONBLOCK makes a FIFO the session planted open at once, to be
// refused, rather than hold the broker until a writer comes.
func openRegular(root *os.Root, name string) (*os.File, error) {
	f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return nil, errors.Join(errors.New("not a regular file"), f.Close())
	}
	return f, nil
}

// readRegular reads a regular file of the spool, never through a link.
func readRegular(root *os.Root, name string) ([]byte, error) {
	f, err := openRegular(root, name)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, MaxRequest+1))
	if err == nil && len(b) > MaxRequest {
		err = errors.New("longer than a request may be")
	}
	return b, err
}

// reply writes an answer under a fresh name and moves it into place, so the
// session reads it whole or not at all.
func reply(root *os.Root, id string, res Response) error {
	b, err := json.Marshal(res)
	if err != nil {
		return err
	}
	tmp := id + "." + nonce() + ".tmp"
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	_, err = f.Write(b)
	if err = errors.Join(err, f.Close()); err != nil {
		return errors.Join(err, root.Remove(tmp))
	}
	return root.Rename(tmp, id+".res")
}

func nonce() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// Send leaves r in spool and waits, polling every poll, for its answer, at
// most limit.
func Send(ctx context.Context, clk clock.Clock, spool string, r Request, poll, limit time.Duration) (Response, error) {
	deadline := clk.Now().Add(limit)
	r.Deadline = deadline
	b, err := json.Marshal(r)
	if err != nil {
		return Response{}, err
	}
	id := nonce()
	tmp := filepath.Join(spool, id+".tmp")
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return Response{}, err
	}
	if err := os.Rename(tmp, filepath.Join(spool, id+".req")); err != nil {
		return Response{}, errors.Join(err, os.Remove(tmp))
	}
	res := filepath.Join(spool, id+".res")
	for {
		if b, err := os.ReadFile(res); err == nil { //nolint:gosec // G304: the answer to this request, in the session's own spool.
			_ = os.Remove(res)
			var out Response
			if err := json.Unmarshal(b, &out); err != nil {
				return Response{}, fmt.Errorf("the record broker's answer cannot be read: %w", err)
			}
			return out, nil
		}
		if clk.Now().After(deadline) {
			_ = os.Remove(filepath.Join(spool, id+".req"))
			return Response{}, fmt.Errorf("no record broker answered within %s; the session's launch starts one beside it", limit)
		}
		select {
		case <-ctx.Done():
			// A call that stops waiting takes its request back, so a retry
			// is never run beside it; one the broker took already is past
			// recall.
			_ = os.Remove(filepath.Join(spool, id+".req"))
			return Response{}, ctx.Err()
		case <-clk.After(poll):
		}
	}
}
