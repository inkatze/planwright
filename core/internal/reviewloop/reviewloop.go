// Package reviewloop decides a review loop's passes: which files a pass
// reviews and under which lens sets, when the project's gates run, and when
// the loop ends. It holds no state of its own; its caller keeps the Loop.
package reviewloop

import (
	"errors"
	"fmt"
	"path"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// The lens sets doctrine/artifact-lenses.md names, by artifact class.
const (
	ClassCode = "code"
	ClassSpec = "spec"
)

// How a loop ended by the core's own rule.
const (
	OutcomeConverged = "converged"
	OutcomeCap       = "cap"
	OutcomeBudget    = "budget"
)

// ReplacedCap is the polish skill's own iteration cap, which the replaced
// rule keeps whatever the round-cap setting says.
const ReplacedCap = 10

// The result fields a loop the replaced rule ran is compared on.
const (
	FieldEndHead = "end-head"
	FieldScope   = "scope"
)

// Slice is the review-loop rule's live switch.
var Slice = liveswitch.Slice{
	Name:      "review-loop",
	GoLive:    "14.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{FieldEndHead, FieldScope},
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/reviewloop",
	Code:      Code,
	Intended:  intended,
}

var (
	// ErrRefused is a move the loop's state does not allow.
	ErrRefused = errors.New("the review loop refused")
	// ErrGateFailed is an end asked for on the head its gate failed at.
	ErrGateFailed = errors.New("the gate failed at this head")
)

// Config is the new rule's limits.
type Config struct {
	Cap    int
	Budget time.Duration
}

// GateRun is one run of the project's gates.
type GateRun struct {
	Head  string    `json:"head"`
	Exit  int       `json:"exit"`
	Began time.Time `json:"began"`
	Ended time.Time `json:"ended"`
}

// Tree is what the core read of the work tree as a pass ended. A tree that
// could not be read is not Clean and lists nothing.
type Tree struct {
	Clean bool `json:"clean,omitempty"`
	// Uncommitted are the files whose changes no commit holds, untracked ones
	// included.
	Uncommitted []string `json:"uncommitted,omitempty"`
}

// ReadTree reads a work tree with git, which runs in it. It is here, in the
// digest of the rule, because what counts as clean decides where a loop stops.
func ReadTree(git func(args ...string) ([]byte, error)) (Tree, error) {
	// A submodule's own files are left out, since reading them runs git in it.
	b, err := git("--no-optional-locks", "status", "--porcelain", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty")
	if err != nil {
		return Tree{}, err
	}
	var files []string
	for e := range strings.SplitSeq(string(b), "\x00") {
		// Two status letters and a space come before each name.
		if len(e) > 3 {
			files = append(files, e[3:])
		}
	}
	return Tree{Clean: len(files) == 0, Uncommitted: files}, nil
}

// Pass is one review pass.
type Pass struct {
	StartHead string    `json:"start_head"`
	EndHead   string    `json:"end_head,omitempty"`
	Began     time.Time `json:"began"`
	Ended     time.Time `json:"ended,omitzero"`
	// Files and Classes are what the pass reviews.
	Files   []string `json:"files"`
	Classes []string `json:"classes"`
	// New is the count of new dispositions the session reported, which the
	// replaced rule converges on; Changed the files the pass's commits touched.
	New     int      `json:"new"`
	Changed []string `json:"changed"`
	Tree
	Gates []GateRun `json:"gates,omitempty"`
	// Between is, on a loop the replaced rule decides, the files commits made
	// since the pass before ended touched: the new rule would review them here.
	Between []string `json:"between,omitempty"`
}

// Loop is one review loop. Live says which rule decides it, fixed at its
// start: the new rule, or the polish skill's that it replaces.
type Loop struct {
	Base string `json:"base"`
	// StartHead is the head the core read as the loop started.
	StartHead string    `json:"start_head,omitempty"`
	Gate      string    `json:"gate,omitempty"`
	Live      bool      `json:"live"`
	Started   time.Time `json:"started"`
	Passes    []Pass    `json:"passes"`
	Outcome   string    `json:"outcome,omitempty"`
	Ended     time.Time `json:"ended,omitzero"`
}

// Decision is what Begin decided: a pass to run, or the loop's end.
type Decision struct {
	Stop    bool
	Outcome string
	Pass    int
	Files   []string
	Classes []string
}

// Action is what ending the pass under way takes next.
type Action int

const (
	// Close ends the pass.
	Close Action = iota
	// RunGates runs the project's gates first.
	RunGates
)

// proseExt are the extensions of prose, which the spec lens set reviews.
// .txt is left out: build inputs (requirements.txt, CMakeLists.txt) use it.
var proseExt = map[string]bool{".md": true, ".markdown": true, ".mdx": true, ".rst": true, ".adoc": true}

// outcomeWord is the shape of an outcome the skill names for its own stop.
var outcomeWord = regexp.MustCompile(`^[a-z][a-z0-9-]{0,63}$`)

func refuse(format string, args ...any) error {
	return fmt.Errorf("%w: %s", ErrRefused, fmt.Sprintf(format, args...))
}

// Classes is the lens sets a review of files takes: the spec set for prose,
// the code set for anything else, in that order, none for no file.
func Classes(files []string) []string {
	var code, spec bool
	for _, f := range files {
		if proseExt[strings.ToLower(path.Ext(f))] {
			spec = true
		} else {
			code = true
		}
	}
	var out []string
	if code {
		out = append(out, ClassCode)
	}
	if spec {
		out = append(out, ClassSpec)
	}
	return out
}

// Scope is the range whose changed files the next pass reviews: the branch
// for the first pass, and for every pass the replaced rule decides; under
// the new rule, a later pass reviews only the range the previous pass moved
// and any commit made since it ended, to which Begin adds what that pass left
// uncommitted.
func Scope(l *Loop, head string) (from, to string) {
	if !l.Live || len(l.Passes) == 0 {
		return l.Base, head
	}
	return l.Passes[len(l.Passes)-1].StartHead, head
}

// still reports whether the pass left the head where it started.
func (p Pass) still() bool { return p.StartHead == p.EndHead }

// unread reports whether the work tree the pass left could not be read.
func (t Tree) unread() bool { return !t.Clean && len(t.Uncommitted) == 0 }

func (l *Loop) open() *Pass {
	if n := len(l.Passes); n > 0 && l.Passes[n-1].Ended.IsZero() {
		return &l.Passes[n-1]
	}
	return nil
}

// Begin decides the next pass at head, files being the diff of Scope's
// range: a pass to run, or the loop's end with its outcome recorded.
func Begin(l *Loop, cfg Config, now time.Time, head string, files []string) (Decision, error) {
	if l.Outcome != "" {
		return Decision{}, refuse("the loop ended (%s); no further pass runs", l.Outcome)
	}
	if l.open() != nil {
		return Decision{}, refuse("pass %d is under way; end it first", len(l.Passes))
	}
	if l.Live && (cfg.Cap < 1 || cfg.Budget <= 0) {
		return Decision{}, refuse("the round cap and the wall-clock budget must both be set")
	}
	// What a pass left uncommitted it changed too, and no commit range shows it.
	if n := len(l.Passes); l.Live && n > 0 {
		files = slices.Concat(files, l.Passes[n-1].Uncommitted)
	}
	if outcome := stopBefore(l, cfg, now, head, files); outcome != "" {
		l.Outcome, l.Ended = outcome, now
		return Decision{Stop: true, Outcome: outcome}, nil
	}
	files = slices.Clone(files)
	slices.Sort(files)
	files = slices.Compact(files)
	// Under the new rule a pass starts where the last one ended, so a commit
	// made between them is the pass's own: its gate runs over it.
	start := head
	if n := len(l.Passes); l.Live && n > 0 {
		start = l.Passes[n-1].EndHead
	}
	p := Pass{StartHead: start, Began: now, Files: files, Classes: Classes(files)}
	l.Passes = append(l.Passes, p)
	return Decision{Pass: len(l.Passes), Files: p.Files, Classes: p.Classes}, nil
}

// stopBefore is the outcome that ends the loop before its next pass, or
// empty when that pass runs.
func stopBefore(l *Loop, cfg Config, now time.Time, head string, files []string) string {
	n := len(l.Passes)
	if !l.Live {
		switch {
		case n > 0 && l.Passes[n-1].New == 0:
			return OutcomeConverged
		case n >= ReplacedCap:
			return OutcomeCap
		}
		return ""
	}
	// A head moved since the last pass was never gated, even when its tree
	// matches one reviewed before, so only an unmoved head converges, and only
	// over a pass that left nothing uncommitted.
	settled, still := n == 0, false
	if n > 0 {
		last := l.Passes[n-1]
		settled, still = last.EndHead == head && last.Clean, last.still()
	}
	switch {
	case settled && (len(files) == 0 || still):
		return OutcomeConverged
	case n >= cfg.Cap:
		return OutcomeCap
	case now.Sub(l.Started) >= cfg.Budget:
		return OutcomeBudget
	}
	return ""
}

// Next says what ending the pass under way at head takes: the gates, once
// the pass has moved the head and they have not passed there, or the close.
// A gate that failed at head refuses until a fix moves the head.
func Next(l *Loop, head string) (Action, error) {
	p := l.open()
	if p == nil {
		return Close, refuse("no pass is under way")
	}
	if !l.Live || l.Gate == "" || head == p.StartHead {
		return Close, nil
	}
	if n := len(p.Gates); n > 0 && p.Gates[n-1].Head == head {
		if p.Gates[n-1].Exit != 0 {
			return Close, fmt.Errorf("%w (%s, exit %d): put it right, commit the fix and end the pass again", ErrGateFailed, head, p.Gates[n-1].Exit)
		}
		return Close, nil
	}
	return RunGates, nil
}

// RecordGate adds a gate run to the pass under way, only when one was due
// at its head.
func RecordGate(l *Loop, g GateRun) error {
	if a, err := Next(l, g.Head); err != nil || a != RunGates {
		return refuse("no gate is due at %s", g.Head)
	}
	p := l.open()
	p.Gates = append(p.Gates, g)
	return nil
}

// End closes the pass under way at head, once Next allows it, with the new
// dispositions the session counted, the files the pass's commits changed and
// the work tree it leaves.
func End(l *Loop, now time.Time, head string, newFound int, changed []string, left Tree) error {
	a, err := Next(l, head)
	if err != nil {
		return err
	}
	if a != Close {
		return refuse("the gates have not run at %s", head)
	}
	if newFound < 0 {
		return refuse("a count of new dispositions is never negative")
	}
	closePass(l.open(), now, head, newFound, changed, left)
	return nil
}

func closePass(p *Pass, now time.Time, head string, newFound int, changed []string, left Tree) {
	changed = slices.Clone(changed)
	slices.Sort(changed)
	p.EndHead, p.Ended, p.New, p.Changed, p.Tree = head, now, newFound, slices.Compact(changed), left
}

// Finish ends the loop on the skill's own stop (a safety condition), named
// by a word that is none of the core's own outcomes; a pass under way ends
// at head, changed being the files its commits touched and left the work tree
// it leaves.
func Finish(l *Loop, now time.Time, head, outcome string, changed []string, left Tree) error {
	if l.Outcome != "" {
		return refuse("the loop ended (%s)", l.Outcome)
	}
	if !outcomeWord.MatchString(outcome) || outcome == OutcomeConverged || outcome == OutcomeCap || outcome == OutcomeBudget {
		return refuse("%q cannot name the skill's own stop", outcome)
	}
	if p := l.open(); p != nil {
		closePass(p, now, head, p.New, changed, left)
	}
	l.Outcome, l.Ended = outcome, now
	return nil
}

// Fix is what one pass changed outside the files the new rule would have had
// it review.
type Fix struct {
	Pass  int
	Files []string
}

// Comparison is a finished loop the replaced rule ran, beside where the new
// rule, under Config, would have ended it.
type Comparison struct {
	Loop   Loop
	Config Config
	// Differs is the field the two differ on, the head they end at before the
	// scope, or empty where they agree.
	Differs string
	// Outside are the later passes' fixes, up to the new rule's stop, that lay
	// outside what it would have had them review.
	Outside []Fix
}

// Shadow judges a finished loop the replaced rule ran against where the new
// rule, under cfg, would have ended it: on the head it ends at, and on
// whether each later pass's fixes lay in the files the new rule would have
// had it review (those of the range the pass before moved, commits made
// before it included, those it left uncommitted, and those of commits made
// since). A loop still running, one the new rule decided, one with no pass, or
// limits not set are not judged.
func Shadow(l Loop, cfg Config) (c Comparison, judged bool) {
	c = Comparison{Loop: l, Config: cfg}
	if l.Live || l.Outcome == "" || len(l.Passes) == 0 || cfg.Cap < 1 || cfg.Budget <= 0 {
		return c, false
	}
	// The new rule starts a pass where the one before ended, so the commits
	// made before a pass are part of the range it moved.
	scope := func(i int) []string {
		if i == 0 {
			return l.Passes[0].Files
		}
		prev := l.Passes[i-1]
		return slices.Concat(prev.Between, prev.Changed, prev.Uncommitted, l.Passes[i].Between)
	}
	newStart := func(i int) string {
		if i == 0 {
			return l.Passes[0].StartHead
		}
		return l.Passes[i-1].EndHead
	}
	stop := len(l.Passes)
	for i, p := range l.Passes {
		files := scope(i)
		if i >= cfg.Cap || p.Began.Sub(l.Started) >= cfg.Budget || (i == 0 && len(files) == 0) {
			stop = i
			break
		}
		if i == 0 {
			continue
		}
		prev := l.Passes[i-1]
		if prev.EndHead != p.StartHead || len(files) > 0 && newStart(i-1) != prev.EndHead {
			continue
		}
		// Live, the rule goes on over a tree it could not read. A loop with no
		// start head began before trees were read: a pass of it with no reading is
		// taken as clean, which hides no difference.
		if prev.Clean || l.StartHead == "" && prev.unread() {
			stop = i
			break
		}
	}
	end := l.Passes[0].StartHead
	if stop > 0 {
		end = l.Passes[stop-1].EndHead
	}
	for i := 1; i < stop; i++ {
		in := scope(i)
		if files := slices.DeleteFunc(slices.Clone(l.Passes[i].Changed), func(f string) bool { return slices.Contains(in, f) }); len(files) > 0 {
			c.Outside = append(c.Outside, Fix{Pass: i + 1, Files: files})
		}
	}
	switch {
	case end != l.Passes[len(l.Passes)-1].EndHead:
		c.Differs = FieldEndHead
	case len(c.Outside) > 0:
		c.Differs = FieldScope
	}
	return c, true
}
