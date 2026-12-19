// Package recorder is the core's side of the two step recorders,
// scripts/step-record.sh and scripts/step-run.sh. Each script is a shim onto
// it, and the body the script held is kept beside it as the shell path.
//
// While the step machine's live switch is off the recorder hands a call to
// that retained body, stamping only a stamp-free begin and write, and
// watches: a completion the body accepted is replayed through the machine
// and the two verdicts compared into the slice's shadow record. Once the
// switch is on the machine decides. The store then holds every record, the
// record cache in the worktree is its export, the core stamps each record's
// times from its own clock and its heads from git, and a record file the
// store does not hold is set aside unless it was written between the call's
// last mark and its reconcile: such a record is another call's.
package recorder

import (
	"context"
	"errors"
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

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// The scripts the recorder stands behind.
const (
	StepRecord = "step-record"
	StepRun    = "step-run"
)

const (
	exitOK = 0
	// exitFailed is a failure of the recorder itself, exitRefused a request
	// it refuses: the codes the retained bodies give the same two.
	exitFailed  = 1
	exitRefused = 2
)

// leftBehind is how long a finished body's streams are read on for.
const leftBehind = 100 * time.Millisecond

// ErrNoStore is a Store answer for an executable that keeps no store at all,
// which is not a store that cannot be read.
var ErrNoStore = errors.New("this executable is not installed where a store is kept")

// Slices are the live-switch registrations the recorder reads.
func Slices() []liveswitch.Slice { return []liveswitch.Slice{steps.Slice} }

// Recorder holds what one call reads. Replace and In may be nil.
type Recorder struct {
	// Clock is the core's clock, which every stamp it records comes from.
	Clock clock.Clock
	// BodyClock is the clock the retained bodies read: the host's.
	BodyClock clock.Clock
	// Root is the planwright root holding the retained bodies.
	Root string
	// Dir is the working directory, and Env the environment, of the call.
	Dir string
	Env []string
	In  io.Reader
	Out io.Writer
	Err io.Writer
	// Store opens the store and Switch builds the live-switch mechanism over
	// it. A store or switch that cannot be read, ErrNoStore included, reads
	// as off, except in a worktree the machine has decided in, or any
	// directory below one, where the call is refused.
	Store  func(context.Context) (*store.Store, error)
	Switch func(*store.Store) (*liveswitch.Mechanism, error)
	// Replace replaces this process with a retained body, as execve does.
	// Without it the body runs as a child.
	Replace func(path string, argv, env []string) error
	// Group runs a child body in a process group of its own, ended whole
	// when the call's context ends, so nothing the body started outlives a
	// bounded call.
	Group bool

	// putFile writes a record file; a test replaces it to make it fail.
	putFile func(path string, body []byte) error
	// switchState reads the live switch; a test replaces it to count reads.
	switchState func(context.Context, *store.Store) (string, error)
	// dropBegin clears a step's begin reading; a test replaces it to make
	// it fail.
	dropBegin func(ctx context.Context, worktree, run, point, step string) error
}

// call is one invocation of a script.
type call struct {
	*Recorder
	script string
	// args are the script's arguments whole; lead is a leading --worktree
	// and its value, verb the word after it and rest what follows the verb.
	args []string
	lead []string
	verb string
	rest []string

	st       *store.Store
	worktree string
	gitDir   string
	// dir is the record cache, once cacheRoot opened it.
	dir *os.Root
	// since and until bound, by the filesystem's clock, the span in which a
	// changed cache entry is another call's: from the call's last mark to
	// the reconcile reading the entry.
	since, until time.Time
	// tree is the worktree directory as the call found it before any body
	// ran.
	tree os.FileInfo
}

// Run answers one call of a script and returns its exit code.
func (r *Recorder) Run(ctx context.Context, script string, args []string) int {
	c := &call{Recorder: r, script: script, args: args, rest: args}
	if len(c.rest) >= 2 && c.rest[0] == "--worktree" {
		c.lead, c.rest = c.rest[:2], c.rest[2:]
	}
	if len(c.rest) > 0 {
		c.verb, c.rest = c.rest[0], c.rest[1:]
	}
	if r.Root == "" {
		return c.fail(exitFailed, errors.New("PLANWRIGHT_ROOT names no planwright root, so the recorder's shell body cannot be found"))
	}
	st, mech, err := r.open(ctx)
	if st != nil {
		defer func() { _ = st.Close() }()
	}
	c.st = st
	defer func() {
		if c.dir != nil {
			_ = c.dir.Close()
		}
	}()
	unread := err != nil
	state := ""
	if mech != nil {
		read := r.switchState
		if read == nil {
			read = func(ctx context.Context, st *store.Store) (string, error) {
				return st.SwitchState(ctx, steps.Slice.Name)
			}
		}
		state, err = read(ctx, st)
		unread = err != nil
	}
	if unread && c.wasLive() {
		return c.fail(exitFailed, errors.New("the core's store or live switch cannot be read, and the machine decides this worktree's records; nothing was recorded"))
	}
	if unread || state != store.SwitchOn {
		return c.off(ctx, mech)
	}
	return c.live(ctx)
}

// liveMark is left in a worktree's record cache by its first live call.
const liveMark = ".core-live"

// wasLive reports whether the machine has decided in the call's worktree or
// in any directory above it, a worktree nested under a decided checkout
// included, found without git: in the directory the call names, or runs in,
// links followed, or any above it. A .git on the way is never taken as the top,
// since a body could plant one.
func (c *call) wasLive() bool {
	dir := c.Dir
	if len(c.lead) == 2 {
		dir = c.lead[1]
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(c.Dir, dir)
		}
	}
	if resolved, err := filepath.EvalSymlinks(dir); err == nil {
		dir = resolved
	}
	dir, err := filepath.Abs(dir)
	if err != nil {
		return false
	}
	for {
		if _, err := os.Lstat(filepath.Join(dir, ".claude", "steps", liveMark)); err == nil {
			return true
		}
		up := filepath.Dir(dir)
		if up == dir {
			return false
		}
		dir = up
	}
}

func (r *Recorder) open(ctx context.Context) (*store.Store, *liveswitch.Mechanism, error) {
	st, err := r.Store(ctx)
	if err != nil {
		return nil, nil, err
	}
	mech, err := r.Switch(st)
	if err != nil {
		return st, nil, err
	}
	return st, mech, nil
}

// body is the retained body of the script.
func (c *call) body() string {
	return filepath.Join(c.Root, "scripts", c.script+"-shell.sh")
}

// fail prints why under the name the script's body prints its own errors
// under, and returns code.
func (c *call) fail(code int, err error) int {
	prefix := c.script + ".sh"
	if c.script == StepRun {
		prefix = StepRun
	}
	fmt.Fprintf(c.Err, "%s: %v\n", prefix, err)
	return code
}

// refuse is fail for a request the recorder refuses.
func (c *call) refuse(format string, args ...any) int {
	return c.fail(exitRefused, fmt.Errorf(format, args...))
}

// off answers a call while the machine does not decide.
func (c *call) off(ctx context.Context, mech *liveswitch.Mechanism) int {
	if c.script == StepRecord {
		switch {
		case c.verb == "begin":
			return c.offBegin(ctx)
		case c.verb == "write" && c.stampFree():
			return c.offWrite(ctx)
		case c.verb == "write" && has(c.rest, "--completion") && mech != nil:
			rc := c.child(ctx, c.body(), c.args, c.Out)
			if rc == exitOK {
				c.observe(ctx, mech)
			}
			return rc
		}
	}
	return c.replace(ctx)
}

// replace hands the call to the retained body for good.
func (c *call) replace(ctx context.Context) int {
	if c.Replace == nil {
		return c.child(ctx, c.body(), c.args, c.Out)
	}
	path := c.body()
	err := c.Replace(path, append([]string{path}, c.args...), c.bodyEnv())
	return c.fail(exitFailed, fmt.Errorf("cannot run %s: %w", path, err))
}

// child runs a command to its end with the call's streams, passing on a
// signal that reaches the recorder, and returns the status a shell would
// report for it.
func (c *call) child(ctx context.Context, path string, args []string, stdout io.Writer) int {
	cmd := exec.CommandContext(ctx, path, args...) //nolint:gosec // G204: a retained body under the root the launcher names, with its caller's arguments as the script took them.
	cmd.Dir, cmd.Env, cmd.Stdin, cmd.Stdout, cmd.Stderr = c.Dir, c.bodyEnv(), c.In, stdout, c.Err
	// A body may leave a helper behind holding its streams; what the body
	// itself wrote is read by then, and the helper is not waited for.
	cmd.WaitDelay = leftBehind
	if c.Group {
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
		cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	}
	// Caught from before the start, so a signal arriving as the body starts
	// reaches it rather than ending the recorder alone.
	sig := make(chan os.Signal, 1)
	for _, s := range []os.Signal{os.Interrupt, syscall.SIGTERM, syscall.SIGHUP} {
		if !signal.Ignored(s) {
			signal.Notify(sig, s)
		}
	}
	if err := cmd.Start(); err != nil {
		signal.Stop(sig)
		return c.fail(exitFailed, fmt.Errorf("cannot run %s: %w", path, err))
	}
	done := make(chan struct{})
	go func() {
		for {
			select {
			case s := <-sig:
				_ = cmd.Process.Signal(s)
			case <-done:
				return
			}
		}
	}()
	err := cmd.Wait()
	signal.Stop(sig)
	close(done)
	return status(err)
}

func status(err error) int {
	var exit *exec.ExitError
	switch {
	case err == nil, errors.Is(err, exec.ErrWaitDelay):
		return exitOK
	case !errors.As(err, &exit):
		return exitFailed
	}
	if ws, ok := exit.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	return exit.ExitCode()
}

// locate finds the worktree of the call: the git work tree it runs in, which
// a --worktree may name but never replace. Its record cache is refused when
// reached through a link, which could carry the core's writes anywhere.
func (c *call) locate(ctx context.Context) error {
	top, err := c.gitIn(ctx, c.Dir, "rev-parse", "--show-toplevel")
	if err != nil {
		return errors.New("--worktree: not inside a git work tree")
	}
	dir, err := filepath.EvalSymlinks(top)
	if err != nil {
		return errors.New("--worktree: not a directory")
	}
	if len(c.lead) == 2 {
		given := c.lead[1]
		if !filepath.IsAbs(given) {
			given = filepath.Join(c.Dir, given)
		}
		if given, err = filepath.EvalSymlinks(given); err != nil {
			return errors.New("--worktree: not a directory")
		}
		if given != dir {
			return fmt.Errorf("--worktree: %s is not the work tree the call runs in", c.lead[1])
		}
	}
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return errors.New("--worktree: not a directory")
	}
	for _, p := range []string{filepath.Join(dir, ".claude"), filepath.Join(dir, ".claude", "steps")} {
		if info, err := os.Lstat(p); err == nil && info.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("%s is a link; the record cache is never reached through one", p)
		}
	}
	gitDir, err := c.gitIn(ctx, dir, "rev-parse", "--absolute-git-dir")
	if err != nil {
		return errors.New("--worktree: not a git work tree")
	}
	c.worktree, c.gitDir = dir, gitDir
	return nil
}

// gitIn runs git in dir. None of the caller's GIT_* variables reach it: they
// could point git at another repository, and the heads the core stamps are
// the worktree's own.
func (c *call) gitIn(ctx context.Context, dir string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", gitargs.Hardened(args...)...) //nolint:gosec // G204: git by name, with arguments this package fixes.
	cmd.Dir = dir
	cmd.Env = c.gitEnv()
	out, err := cmd.Output()
	return strings.TrimSuffix(string(out), "\n"), err
}

// gitHardening is what the core's git runs under in place of the caller's
// git settings: no hooks, monitor, transport, lazy fetch or replace refs.
var gitHardening = []string{
	"GIT_NO_REPLACE_OBJECTS=1", "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=none",
	"GIT_CONFIG_COUNT=3",
	"GIT_CONFIG_KEY_0=core.fsmonitor", "GIT_CONFIG_VALUE_0=false",
	"GIT_CONFIG_KEY_1=core.hooksPath", "GIT_CONFIG_VALUE_1=/dev/null",
	"GIT_CONFIG_KEY_2=protocol.allow", "GIT_CONFIG_VALUE_2=never",
}

// gitEnv is the environment of the core's git: the caller's, with none of
// its GIT_* variables and the hardening in their place.
func (c *call) gitEnv() []string {
	env := slices.DeleteFunc(slices.Clone(c.Env), func(e string) bool { return strings.HasPrefix(e, "GIT_") })
	return append(env, gitHardening...)
}

// gitLocation are the variables that point git at another repository.
var gitLocation = []string{
	"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
	"GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
}

// bodyEnv is the environment of a retained body the core runs and reads
// back: the caller's, less what would point the body's git at another
// repository than the one the core located.
func (c *call) bodyEnv() []string {
	return slices.DeleteFunc(slices.Clone(c.Env), func(e string) bool {
		name, _, _ := strings.Cut(e, "=")
		return slices.Contains(gitLocation, name)
	})
}

// gitAt runs git on the located worktree, its repository pinned.
func (c *call) gitAt(ctx context.Context, args ...string) (string, error) {
	return c.gitIn(ctx, c.worktree, append([]string{"--git-dir=" + c.gitDir, "--work-tree=" + c.worktree}, args...)...)
}

// head is the commit the worktree's HEAD names, as git reads it now.
func (c *call) head(ctx context.Context) (string, error) {
	h, err := c.gitAt(ctx, "rev-parse", "--verify", "--quiet", "HEAD^{commit}")
	if err != nil || !oid.MatchString(h) {
		return "", errors.New("git reads no commit at the worktree's HEAD")
	}
	return h, nil
}

// has reports whether args hold the word.
func has(args []string, word string) bool { return slices.Contains(args, word) }

// value is what follows the first name among args.
func value(args []string, name string) string {
	for i := 0; i+1 < len(args); i++ {
		if args[i] == name {
			return args[i+1]
		}
	}
	return ""
}

// The flags of step-record's write that take no value, and the ones that
// carry a stamp: the times and heads a caller once supplied.
var (
	writeSwitches = []string{"--completion", "--full-suite", "--unpooled"}
	stampFlags    = []string{"--start", "--end", "--head", "--end-head", "--start-source"}
)

// flags reads a write's arguments as its body does: a switch alone, any
// other flag with its value. It fails on arguments that body would not read
// that way.
func flags(args []string) (map[string]string, bool) {
	got := map[string]string{}
	for i := 0; i < len(args); i++ {
		switch {
		case !strings.HasPrefix(args[i], "--"):
			return nil, false
		case has(writeSwitches, args[i]):
			got[args[i]] = ""
		case i+1 < len(args):
			got[args[i]] = args[i+1]
			i++
		default:
			return nil, false
		}
	}
	return got, true
}

// stampFree reports whether a write is a step record that leaves its stamps
// to the core.
func (c *call) stampFree() bool {
	f, ok := flags(c.rest)
	if !ok {
		return false
	}
	for _, s := range append([]string{"--completion", "--full-suite"}, stampFlags...) {
		if _, given := f[s]; given {
			return false
		}
	}
	return true
}
