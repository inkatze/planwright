package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"unicode"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/store"
)

// exitRefused is a call the loop's state refuses.
const exitRefused = 3

// The settings holding the new rule's limits.
const (
	roundCapKey = "review_loop_round_cap"
	budgetKey   = "review_loop_budget"
)

// gateLimit bounds the gate file a loop takes: a command, not a program.
const gateLimit = 64 << 10

const loopUsage = `usage: planwright review-loop start --base <rev> [--gate-file <file>]
       planwright review-loop begin --loop <id>
       planwright review-loop end --loop <id> [--new <count>]
       planwright review-loop finish --loop <id> --outcome <word>`

var (
	loopID = regexp.MustCompile(`^[1-9][0-9]{0,17}$`)
	count  = regexp.MustCompile(`^[0-9]{1,9}$`)
)

// The seams a test stands in for: the new rule's settings, and whether the
// switch has it decide a loop that starts now.
var (
	loopConfig = func(ctx context.Context, root string) (reviewloop.Config, error) {
		n, err := knobs.Count(ctx, root, roundCapKey)
		if err != nil {
			return reviewloop.Config{}, err
		}
		d, err := knobs.Duration(ctx, root, budgetKey, "")
		return reviewloop.Config{Cap: n, Budget: d}, err
	}
	loopLive = func(ctx context.Context, m *liveswitch.Mechanism) bool {
		_, live, err := m.DecidingFor(ctx, reviewloop.Slice.Name, "", "")
		return err == nil && live
	}
)

// loopCall is one review-loop call: its flags, its work tree, the store and
// the switch.
type loopCall struct {
	clk       clock.Clock
	out, errw io.Writer
	root, wt  string
	flags     map[string]string
	st        *store.Store
	m         *liveswitch.Mechanism
}

// verbFlags are the flags each verb takes, and which of them it needs.
var verbFlags = map[string]map[string]bool{
	"start":  {"--base": true, "--gate-file": false},
	"begin":  {"--loop": true},
	"end":    {"--loop": true, "--new": false},
	"finish": {"--loop": true, "--outcome": true},
}

func reviewLoopCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 || verbFlags[args[0]] == nil {
		fmt.Fprintln(errw, loopUsage)
		return exitUsage
	}
	c := &loopCall{clk: clk, out: out, errw: errw, root: os.Getenv("PLANWRIGHT_ROOT"), flags: map[string]string{}}
	want := verbFlags[args[0]]
	rest := args[1:]
	for len(rest) > 0 {
		if _, ok := want[rest[0]]; !ok || len(rest) < 2 || c.flags[rest[0]] != "" || rest[1] == "" {
			fmt.Fprintln(errw, loopUsage)
			return exitUsage
		}
		c.flags[rest[0]] = rest[1]
		rest = rest[2:]
	}
	for f, needed := range want {
		if needed && c.flags[f] == "" {
			fmt.Fprintf(errw, "review-loop %s: %s is required\n%s\n", args[0], f, loopUsage)
			return exitUsage
		}
	}
	if c.root == "" {
		fmt.Fprintln(errw, "review-loop:", errNoRoot)
		return exitFailed
	}
	if id := c.flags["--loop"]; id != "" && !loopID.MatchString(id) {
		fmt.Fprintf(errw, "review-loop: %q is not a loop id\n", id)
		return exitUsage
	}
	return c.answer(ctx, args[0])
}

func (c *loopCall) answer(ctx context.Context, verb string) int {
	top, err := git(".", "rev-parse", "--show-toplevel")
	if err != nil {
		return c.fail(err)
	}
	c.wt = strings.TrimSpace(string(top))
	if c.st, err = openRecorderStore(ctx, c.clk); err != nil {
		return c.fail(err)
	}
	defer c.st.Close()
	if c.m, err = loopSwitch(c.root, c.st); err != nil {
		return c.fail(err)
	}
	switch verb {
	case "start":
		err = c.start(ctx)
	case "begin":
		err = c.begin(ctx)
	case "end":
		return c.end(ctx)
	case "finish":
		err = c.finish(ctx)
	}
	return c.fail(err)
}

// fail reports err: a refusal of the loop's own, or a fault.
func (c *loopCall) fail(err error) int {
	switch {
	case err == nil:
		return exitOK
	case errors.Is(err, reviewloop.ErrRefused), errors.Is(err, reviewloop.ErrGateFailed), errors.Is(err, store.ErrNoReviewLoop):
		fmt.Fprintln(c.errw, "review-loop:", err)
		return exitRefused
	}
	fmt.Fprintln(c.errw, "review-loop:", err)
	return exitFailed
}

// loopSwitch is the live-switch mechanism with every registered slice.
func loopSwitch(root string, st *store.Store) (*liveswitch.Mechanism, error) {
	return liveswitch.New(st, liveswitch.Options{
		Slices:      registered,
		Window:      liveswitch.ConfigWindow(root),
		EarlyGoLive: liveswitch.ConfigEarlyGoLive(root),
		MustAllow:   func() (string, error) { return "", mustAllowHolds(root) },
		Rules:       liveswitch.NoRules,
	})
}

func (c *loopCall) rev(rev string) (string, error) {
	if strings.HasPrefix(rev, "-") {
		return "", fmt.Errorf("%w: %q is not a revision", reviewloop.ErrRefused, rev)
	}
	b, err := git(c.wt, "rev-parse", "--verify", "--quiet", "--end-of-options", rev+"^{commit}")
	if err != nil {
		return "", fmt.Errorf("%w: %q names no commit", reviewloop.ErrRefused, rev)
	}
	return strings.TrimSpace(string(b)), nil
}

func (c *loopCall) head() (string, error) { return c.rev("HEAD") }

// changed lists the files that differ between two commits.
func (c *loopCall) changed(from, to string) ([]string, error) {
	if from == to {
		return nil, nil
	}
	b, err := git(c.wt, "diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", from, to, "--")
	if err != nil {
		return nil, err
	}
	var files []string
	for f := range strings.SplitSeq(string(b), "\x00") {
		if f != "" {
			files = append(files, f)
		}
	}
	return files, nil
}

// tree reads the work tree a pass leaves.
func (c *loopCall) tree() (reviewloop.Tree, error) {
	return reviewloop.ReadTree(func(args ...string) ([]byte, error) { return git(c.wt, args...) })
}

// unread says that the tree of the pass just ended could not be read, which
// never fails the call: the pass keeps no reading, and the new rule goes on.
func (c *loopCall) unread(err error) {
	if err != nil {
		fmt.Fprintln(c.errw, "review-loop: the work tree could not be read, so the pass is not taken as leaving it clean:", err)
	}
}

func (c *loopCall) start(ctx context.Context) error {
	base, err := c.rev(c.flags["--base"])
	if err != nil {
		return err
	}
	head, err := c.head()
	if err != nil {
		return err
	}
	mb, err := git(c.wt, "merge-base", base, head)
	if err != nil {
		return fmt.Errorf("%w: the base shares no history with HEAD", reviewloop.ErrRefused)
	}
	l := reviewloop.Loop{Base: strings.TrimSpace(string(mb)), StartHead: head, Live: loopLive(ctx, c.m), Started: c.clk.Now()}
	if f := c.flags["--gate-file"]; f != "" {
		if l.Gate, err = readGate(f); err != nil {
			return err
		}
	} else if l.Live {
		return fmt.Errorf("%w: a loop the new rule decides runs its gates; give --gate-file", reviewloop.ErrRefused)
	}
	body, err := json.Marshal(l)
	if err != nil {
		return err
	}
	id, err := c.st.NewReviewLoop(ctx, c.wt, string(body))
	if err != nil {
		return err
	}
	rule := "replaced"
	if l.Live {
		rule = "live"
	}
	fmt.Fprintf(c.out, "loop %d\nrule %s\n", id, rule)
	return nil
}

// readGate reads the gate command from a regular file of bounded size.
func readGate(path string) (string, error) {
	// Non-blocking, so a FIFO is refused below rather than waiting on a writer.
	//nolint:gosec // G304: the caller's own gate file, read only as text the caller could run itself.
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", fmt.Errorf("%w: the gate file: %w", reviewloop.ErrRefused, err)
	}
	defer f.Close()
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return "", fmt.Errorf("%w: the gate file is not a regular file", reviewloop.ErrRefused)
	}
	b, err := io.ReadAll(io.LimitReader(f, gateLimit+1))
	if err != nil {
		return "", err
	}
	if len(b) > gateLimit || len(bytes.TrimSpace(b)) == 0 || bytes.IndexByte(b, 0) >= 0 {
		return "", fmt.Errorf("%w: the gate file must hold a command of at most %d bytes", reviewloop.ErrRefused, gateLimit)
	}
	return string(b), nil
}

// update loads the loop, hands it to change and stores it, in one
// transaction; change's error stores nothing.
func (c *loopCall) update(ctx context.Context, change func(*reviewloop.Loop) error) (reviewloop.Loop, error) {
	id, _ := strconv.ParseInt(c.flags["--loop"], 10, 64)
	var l reviewloop.Loop
	err := c.st.UpdateReviewLoop(ctx, id, c.wt, func(body string) (string, error) {
		l = reviewloop.Loop{}
		if err := json.Unmarshal([]byte(body), &l); err != nil {
			return "", fmt.Errorf("the stored loop cannot be read: %w", err)
		}
		if err := change(&l); err != nil {
			return "", err
		}
		b, err := json.Marshal(l)
		return string(b), err
	})
	return l, err
}

func (c *loopCall) begin(ctx context.Context) error {
	head, err := c.head()
	if err != nil {
		return err
	}
	// The limits are read before the store is held: a read runs the resolver.
	cfg, cfgErr := loopConfig(ctx, c.root)
	var d reviewloop.Decision
	l, err := c.update(ctx, func(l *reviewloop.Loop) error {
		if l.Live && cfgErr != nil {
			return cfgErr
		}
		files, err := c.changed(reviewloop.Scope(l, head))
		if err != nil {
			return err
		}
		// The shadow comparison needs what the new rule would also have
		// reviewed: commits made since the last pass of a replaced loop ended.
		var between []string
		if n := len(l.Passes); !l.Live && n > 0 && l.Passes[n-1].EndHead != "" {
			if between, err = c.changed(l.Passes[n-1].EndHead, head); err != nil {
				return err
			}
		}
		if d, err = reviewloop.Begin(l, cfg, c.clk.Now(), head, files); err != nil || d.Stop {
			return err
		}
		l.Passes[len(l.Passes)-1].Between = between
		return nil
	})
	if err != nil {
		return err
	}
	if d.Stop {
		fmt.Fprintln(c.out, "stop", d.Outcome)
		c.observe(ctx, l, cfg, cfgErr)
		return nil
	}
	fmt.Fprintln(c.out, "pass", d.Pass)
	for _, cl := range d.Classes {
		fmt.Fprintln(c.out, "class", cl)
	}
	for _, f := range d.Files {
		fmt.Fprintln(c.out, "file", printable(f))
	}
	return nil
}

// printable is a name the reviewed branch supplies as one line of text the
// skill reads: as it is, or Go-quoted when it holds anything unprintable
// (or opens with a quote), so it never forges a line yet still names its file.
func printable(s string) string {
	if strings.HasPrefix(s, `"`) || !utf8.ValidString(s) || strings.IndexFunc(s, func(r rune) bool { return !unicode.IsPrint(r) }) >= 0 {
		return strconv.Quote(s)
	}
	return s
}

func (c *loopCall) end(ctx context.Context) int {
	head, err := c.head()
	if err != nil {
		return c.fail(err)
	}
	newFound := -1
	if v := c.flags["--new"]; v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || !count.MatchString(v) {
			fmt.Fprintf(c.errw, "review-loop: --new %q is not a count\n", v)
			return exitUsage
		}
		newFound = n
	}
	var action reviewloop.Action
	l, err := c.update(ctx, func(l *reviewloop.Loop) error {
		if !l.Live && newFound < 0 {
			return errNeedsNew
		}
		a, nerr := reviewloop.Next(l, head)
		action = a
		return nerr
	})
	if errors.Is(err, errNeedsNew) {
		fmt.Fprintf(c.errw, "review-loop end: %v\n%s\n", err, loopUsage)
		return exitUsage
	}
	if err != nil {
		return c.fail(err)
	}
	if action == reviewloop.RunGates {
		g, err := c.runGate(ctx, l.Gate, head)
		if err != nil {
			return c.fail(err)
		}
		if _, err := c.update(ctx, func(l *reviewloop.Loop) error { return reviewloop.RecordGate(l, g) }); err != nil {
			return c.fail(err)
		}
		if g.Exit != 0 {
			fmt.Fprintln(c.out, "gate failed", g.Exit)
			return exitFailed
		}
	}
	var pass int
	var applied bool
	left, treeErr := c.tree()
	_, err = c.update(ctx, func(l *reviewloop.Loop) error {
		p := l.Passes[len(l.Passes)-1]
		files, err := c.changed(p.StartHead, head)
		if err != nil {
			return err
		}
		pass, applied = len(l.Passes), p.StartHead != head || l.Live && !left.Clean
		return reviewloop.End(l, c.clk.Now(), head, max(newFound, 0), files, left)
	})
	if err != nil {
		return c.fail(err)
	}
	c.unread(treeErr)
	word := "unchanged"
	if applied {
		word = "applied"
	}
	fmt.Fprintln(c.out, "ended", pass, word)
	return exitOK
}

var errNeedsNew = errors.New("--new is required while the polish skill's rule decides the loop")

// runGate runs the loop's gate command in the work tree, its output on the
// call's error stream, and returns the run with the core's stamps.
func (c *loopCall) runGate(ctx context.Context, gate, head string) (reviewloop.GateRun, error) {
	g := reviewloop.GateRun{Head: head, Began: c.clk.Now()}
	//nolint:gosec // G204: the gate command the loop's starter gave, run as that caller could run it.
	cmd := exec.CommandContext(ctx, "/bin/sh", "-c", gate)
	cmd.Dir, cmd.Stdout, cmd.Stderr = c.wt, c.errw, c.errw
	err := cmd.Run()
	var exit *exec.ExitError
	switch {
	case errors.As(err, &exit):
		// A signalled gate reports -1; it failed all the same.
		g.Exit = max(exit.ExitCode(), 1)
	case err != nil:
		return g, fmt.Errorf("the gate could not run: %w", err)
	}
	g.Ended = c.clk.Now()
	return g, nil
}

func (c *loopCall) finish(ctx context.Context) error {
	head, err := c.head()
	if err != nil {
		return err
	}
	cfg, cfgErr := loopConfig(ctx, c.root)
	// Read before the store is held, whether or not a pass is under way: on a
	// large tree git takes longer than another session's write waits.
	left, treeErr := c.tree()
	var open bool
	l, err := c.update(ctx, func(l *reviewloop.Loop) error {
		var files []string
		if n := len(l.Passes); n > 0 && l.Passes[n-1].Ended.IsZero() {
			open = true
			var err error
			if files, err = c.changed(l.Passes[n-1].StartHead, head); err != nil {
				return err
			}
		}
		return reviewloop.Finish(l, c.clk.Now(), head, c.flags["--outcome"], files, left)
	})
	if err != nil {
		return err
	}
	if open {
		c.unread(treeErr)
	}
	fmt.Fprintln(c.out, "finished", l.Outcome)
	c.observe(ctx, l, cfg, cfgErr)
	return nil
}

// observe adds a finished loop the replaced rule ran to the slice's shadow
// window. A failure here changes nothing the caller sees beyond a line on
// its error stream.
func (c *loopCall) observe(ctx context.Context, l reviewloop.Loop, cfg reviewloop.Config, cfgErr error) {
	if l.Live {
		return
	}
	if cfgErr != nil {
		fmt.Fprintln(c.errw, "review-loop: the loop was not compared, its limits unread:", cfgErr)
		return
	}
	compared, judged := reviewloop.Shadow(l, cfg)
	if !judged {
		fmt.Fprintln(c.errw, "review-loop: the loop was not compared: it holds no pass, or its limits are not set")
		return
	}
	o := liveswitch.Observation{Differs: compared.Differs, Case: compared, Detail: compared.Detail()}
	if err := c.m.Trial(ctx, reviewloop.Slice.Name, "", o); err != nil {
		fmt.Fprintln(c.errw, "review-loop: the loop's comparison was not recorded:", err)
	}
}
