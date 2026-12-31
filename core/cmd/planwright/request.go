package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/store"
)

const requestUsage = `usage: planwright request <verb> [--store <dir>] [--root <dir>]
  list [--most <n>]                          the program's open requests
  wake --program <p>                         the same, as a wake carries them; nothing while the ledger is off
  counts [--most <n>]                        what the ledger did on each of the last days
  show <request>                             its words and its thread
  asks <request> --ask <span>...             record the asks it holds
  attach <request> --to <request>            it belongs to an earlier one
  own <request>                              it is an ask of its own
  close <ask> --outcome <text> --evidence <ref> [--image <file>] [--visible] [--problem --fix <record>]
                                             the ref is pull:<owner/repo>#<n>, check:<owner/repo>#<n>:<name>,
                                             artifact:<file> or image:<file>; the record a pull, rule:<id> or follow-up:<id>,
                                             and for a request over a refusal decision:<n> or approval:<id>
  over <request> --entry <n>                 it is about that refusal in the decision log
  refusals [--entry <n>] [--most <n>]        the program's refused calls, or what allowed one of them since
  follow-ups                                 the program's open follow-ups
  follow-up --text <text> [--at <time> | --event <kind>] [--entry <n>]
                                             open one, due then, over a refusal
  retime <follow-up> --at <time> | --event <kind>
                                             change when it is due
  done <follow-up> --evidence <ref>          close it; over a refusal, on decision:<n> or approval:<id>
  question <request>                         it is a question this turn answers
  nothing <request> --reason <text>          it asks for nothing
  answered <request> --message <id>          the message that answered another session's
  reopen <request> --changed <text>          what was shown under it was wrong
  due <request> --at <time>                  the date it is due, RFC 3339
  commit --text <text> [--request <request> --at <time>]
                                             a commitment to the operator
  kept <commitment> --evidence <ref>         close it, on evidence as an ask's
  wait --text <why> --at <time> | --event <kind>
                                             end this worker for a wait longer than the prompt cache lives, and
                                             go on in a new one from a generated brief when it is over
  relay --to <session> --text-file <file> [--about <request>]
                                             a message, with the words of each request it names set in
  withdraw <question>                        take back a question put to the operator`

// requestForge is the forge evidence is read from; a test stands in for it.
var requestForge = func() ledger.Forge { return forge.NewGH(gh) }

// spans collects each --ask.
type spans []string

func (s *spans) String() string     { return strings.Join(*s, ", ") }
func (s *spans) Set(v string) error { *s = append(*s, v); return nil }

// requestArgs are what the verbs take.
type requestArgs struct {
	id                                string
	asks                              spans
	to, outcome, evidence, image, fix string
	reason, message, changed, text    string
	about, event                      string
	entry                             int64
	file                              string
	at                                time.Time
	visible, problem                  bool
	most                              int
}

// requestVerb is one verb: the flags it takes, those it cannot do without,
// whether it names a request, and what it does as the session by.
type requestVerb struct {
	takes, needs []string
	names        bool
	run          func(ctx context.Context, c requestCall, a requestArgs) error
}

type requestCall struct {
	s       *store.Store
	set     ledger.Settings
	aside   ledger.Aside
	by      string
	program string
	now     time.Time
	out     io.Writer
}

var requestVerbs = map[string]requestVerb{
	"list": {takes: []string{"most"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		open, err := c.s.OpenRequests(ctx, c.program)
		if err != nil {
			return err
		}
		if c.program == "" {
			// Sessions of no program share nothing.
			open = slices.DeleteFunc(open, func(r store.OpenRequest) bool { return r.Session != c.by })
		}
		aside, err := c.aside.Waiting()
		if _, wrote := io.WriteString(c.out, ledger.List(open, len(aside), a.most)); wrote != nil {
			err = errors.Join(err, wrote)
		}
		return err
	}},
	"counts": {takes: []string{"most"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		//nolint:gosmopolitan // the days are the operator's own
		zone := time.Local
		today := c.now.In(zone)
		since := time.Date(today.Year(), today.Month(), today.Day()-max(a.most, 1)+1, 0, 0, 0, 0, zone)
		days, err := c.s.LedgerDays(ctx, c.program, since, zone)
		if err == nil {
			_, err = io.WriteString(c.out, ledger.Days(days, c.set))
		}
		return err
	}},
	"show": {names: true, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		whole, err := c.s.SetWords(ctx, c.program, a.id)
		if err == nil {
			_, err = fmt.Fprintln(c.out, whole)
		}
		return err
	}},
	"asks": {names: true, takes: []string{"ask"}, needs: []string{"ask"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		ids, err := c.s.RecordAsks(ctx, c.set.Routing, a.id, c.by, a.asks)
		for _, id := range ids {
			fmt.Fprintln(c.out, id)
		}
		return err
	}},
	"attach": {names: true, takes: []string{"to"}, needs: []string{"to"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.Attach(ctx, c.set.Routing, a.id, a.to, c.by)
	}},
	"own": {names: true, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.MarkOwn(ctx, c.set.Routing, a.id, c.by)
	}},
	"close": {names: true, takes: []string{"outcome", "evidence", "image", "visible", "problem", "fix"}, needs: []string{"outcome", "evidence"}, run: closeAsk},
	"question": {names: true, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.CloseQuestion(ctx, c.set.Routing, a.id, c.by)
	}},
	"nothing": {names: true, takes: []string{"reason"}, needs: []string{"reason"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.CloseNothing(ctx, c.set.Routing, a.id, c.by, a.reason)
	}},
	"answered": {names: true, takes: []string{"message"}, needs: []string{"message"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.CloseAnswered(ctx, c.set.Routing, a.id, c.by, a.message)
	}},
	"reopen": {names: true, takes: []string{"changed"}, needs: []string{"changed"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.Reopen(ctx, c.set.Routing, a.id, c.by, a.changed)
	}},
	"due": {names: true, takes: []string{"at"}, needs: []string{"at"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.SetDue(ctx, c.set.Routing, a.id, c.by, a.at)
	}},
	"commit": {takes: []string{"text", "request", "at"}, needs: []string{"text"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		id, err := newID("commitment")
		if err != nil {
			return err
		}
		if err := c.s.Commit(ctx, store.Commitment{ID: id, Program: c.program, Request: a.about, Text: a.text, Due: a.at}); err != nil {
			return err
		}
		_, err = fmt.Fprintln(c.out, id)
		return err
	}},
	"relay": {takes: []string{"to", "text-file", "about"}, needs: []string{"to", "text-file"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		text, err := os.ReadFile(a.file)
		if err != nil {
			return err
		}
		if a.about != "" && !ledger.Names(string(text), a.about) {
			return fmt.Errorf("%w: %s", ledger.ErrNotNamed, a.about)
		}
		id, err := newID("relay")
		if err != nil {
			return err
		}
		if _, err := c.s.Relay(ctx, id, c.by, a.to, string(text)); err != nil {
			return err
		}
		_, err = fmt.Fprintln(c.out, id)
		return err
	}},
	"over": {names: true, takes: []string{"entry"}, needs: []string{"entry"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.OpenOver(ctx, c.set.Routing, a.id, c.by, a.entry)
	}},
	"refusals": {takes: []string{"entry", "most"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		calls, err := c.s.Refusals(ctx, c.program, a.entry, a.most)
		for _, l := range calls {
			fmt.Fprintf(c.out, "decision:%d\t%s\t%s\t%s\t%s\t%s\n", l.ID, l.At.Format(time.RFC3339), l.Session, l.Outcome, l.Tier, l.Class)
		}
		return err
	}},
	"follow-ups": {run: func(ctx context.Context, c requestCall, _ requestArgs) error {
		open, err := c.s.FollowUps(ctx, c.program)
		for _, f := range open {
			fmt.Fprintln(c.out, ledger.FollowUp(f))
		}
		return err
	}},
	"follow-up": {takes: []string{"text", "at", "event", "entry"}, needs: []string{"text"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		id, err := newID("f")
		if err != nil {
			return err
		}
		if !a.at.IsZero() && a.event != "" {
			return errors.New("a follow-up is due on a day or on an event, not both")
		}
		if err := c.s.OpenProduct(ctx, store.WorkProduct{Kind: store.FollowUp, ID: id, Program: c.program, Text: a.text, Day: a.at, Event: a.event,
			Over: a.entry}); err != nil {
			return err
		}
		_, err = fmt.Fprintln(c.out, id)
		return err
	}},
	"retime": {names: true, takes: []string{"at", "event"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		if err := c.holdsFollowUp(ctx, a.id); err != nil {
			return err
		}
		return c.s.SetTrigger(ctx, a.id, a.at, a.event)
	}},
	"kept": {names: true, takes: []string{"evidence"}, needs: []string{"evidence"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		p := ledger.Proof{Forge: requestForge(), Has: c.s.HasRecord}
		e, err := p.Read(ctx, a.evidence, "")
		if err != nil {
			return err
		}
		return c.s.CloseCommitment(ctx, c.program, a.id, a.evidence+" "+e.Found)
	}},
	"wait": {takes: []string{"text", "at", "event"}, needs: []string{"text"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		if !a.at.IsZero() && a.at.Sub(c.now) <= c.set.Cached {
			return fmt.Errorf("the wait ends within the %s a prompt cache lives, so wait for it in the turn", c.set.Cached)
		}
		if err := c.s.BeginWait(ctx, store.Wait{Session: c.by, Until: a.at, Event: a.event, Reason: a.text}); err != nil {
			return err
		}
		_, err := fmt.Fprintln(c.out, "The wait is recorded. End the turn now: this worker ends with it, and a new one goes on when the wait is over.")
		return err
	}},
	"done": {names: true, takes: []string{"evidence"}, needs: []string{"evidence"}, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		if err := c.holdsFollowUp(ctx, a.id); err != nil {
			return err
		}
		found := a.evidence
		if kind, _, _ := strings.Cut(a.evidence, ":"); kind != "decision" && kind != "approval" {
			p := ledger.Proof{Forge: requestForge(), Has: c.s.HasRecord}
			e, err := p.Read(ctx, a.evidence, "")
			if err != nil {
				return err
			}
			found += " " + e.Found
		}
		return c.s.CloseProduct(ctx, store.FollowUp, a.id, found)
	}},
	"withdraw": {names: true, run: func(ctx context.Context, c requestCall, a requestArgs) error {
		return c.s.WithdrawAsk(ctx, a.id, c.by)
	}},
}

// holdsFollowUp refuses a follow-up that is not of the session's program.
func (c requestCall) holdsFollowUp(ctx context.Context, id string) error {
	has, err := c.s.HasRecord(ctx, c.program, store.FollowUp+":"+id)
	if err == nil && !has {
		err = fmt.Errorf("the program has no follow-up %q", id)
	}
	return err
}

func newID(kind string) (string, error) {
	b := make([]byte, 8)
	_, err := rand.Read(b)
	return kind + "-" + hex.EncodeToString(b), err
}

func closeAsk(ctx context.Context, c requestCall, a requestArgs) error {
	p := ledger.Proof{Forge: requestForge(), Has: c.s.HasRecord}
	found, err := p.Read(ctx, a.evidence, a.image)
	if err != nil {
		return err
	}
	if a.problem || a.fix != "" {
		if err := p.Fix(ctx, c.program, a.fix); err != nil {
			return err
		}
	}
	return c.s.CloseAsk(ctx, c.set.Routing, c.set.Ledger, store.Outcome{Ask: a.id, By: c.by, Text: a.outcome, Evidence: found,
		Visible: a.visible, Problem: a.problem, Fix: a.fix})
}

// requestCmd is a session's work on the request ledger. The session is the
// one the harness runs the call in, never one it names.
func requestCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	usage := func() int {
		fmt.Fprintln(errw, requestUsage)
		return exitUsage
	}
	if len(args) == 0 {
		return usage()
	}
	if args[0] == "wake" {
		return requestWake(ctx, args[1:], clk, out, errw)
	}
	v, known := requestVerbs[args[0]]
	rest := args[1:]
	var a requestArgs
	if v.names && len(rest) > 0 {
		a.id, rest = rest[0], rest[1:]
	}
	if !known || v.names && (a.id == "" || strings.HasPrefix(a.id, "-")) {
		return usage()
	}
	flags := flag.NewFlagSet("request", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "")
	dir := flags.String("store", "", "")
	flags.Var(&a.asks, "ask", "")
	for name, into := range map[string]*string{"to": &a.to, "outcome": &a.outcome, "evidence": &a.evidence, "image": &a.image, "fix": &a.fix,
		"reason": &a.reason, "message": &a.message, "changed": &a.changed, "text": &a.text, "request": &a.about, "text-file": &a.file,
		"event": &a.event} {
		flags.StringVar(into, name, "", "")
	}
	flags.StringVar(&a.about, "about", "", "")
	flags.TextVar(&a.at, "at", time.Time{}, "")
	flags.BoolVar(&a.visible, "visible", false, "")
	flags.BoolVar(&a.problem, "problem", false, "")
	flags.IntVar(&a.most, "most", 20, "")
	flags.Int64Var(&a.entry, "entry", 0, "")
	if flags.Parse(rest) != nil || flags.NArg() > 0 {
		return usage()
	}
	given := map[string]bool{}
	flags.Visit(func(f *flag.Flag) { given[f.Name] = true })
	for name := range given {
		if name != "root" && name != "store" && !slices.Contains(v.takes, name) {
			return usage()
		}
	}
	for _, name := range v.needs {
		if !given[name] {
			return usage()
		}
	}
	err := func() (err error) {
		c, done, err := requestSession(ctx, clk, *root, *dir, out)
		if err != nil {
			return err
		}
		defer func() { err = errors.Join(err, done()) }()
		return v.run(ctx, c, a)
	}()
	if err != nil {
		fmt.Fprintf(errw, "planwright: request %s: %v\n", args[0], err)
		return exitFailed
	}
	return exitOK
}

// wakeLines is how many open requests a wake names.
const wakeLines = 20

// requestWake prints what a wake to a program's mission control carries of its
// open requests: the list, or its count alone under a thrown kill switch. It
// says so where the ledger cannot be read, which is never none open.
func requestWake(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("request wake", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "")
	dir := flags.String("store", "", "")
	program := flags.String("program", "", "")
	if flags.Parse(args) != nil || flags.NArg() > 0 || *program == "" {
		fmt.Fprintln(errw, requestUsage)
		return exitUsage
	}
	if *dir == "" {
		*dir, _ = installedStore()
	}
	// With no store there is no ledger to be on.
	if *dir == "" || store.Present(*dir) != nil {
		return exitOK
	}
	text, err := func() (text string, err error) {
		p, s, m, err := openLedger(ctx, clk, *root, *dir)
		if err != nil {
			return "", err
		}
		defer func() { err = errors.Join(err, s.Close()) }()
		if current, err := m.Current(ctx, ledger.Slice.Name, ""); err != nil || !current || !m.Live(ctx, ledger.Slice.Name, *program) {
			return "", err
		}
		open, err := s.OpenRequests(ctx, *program)
		if err != nil {
			return "", err
		}
		aside, err := asideOf(p.dir).Waiting()
		if err != nil {
			return "", err
		}
		most := wakeLines
		thrown, err := s.KillSwitchThrown(ctx)
		if thrown {
			most = 0
		}
		return "Requests: " + ledger.List(open, len(aside), most), err
	}()
	if err != nil {
		fmt.Fprintln(errw, "planwright: request wake:", err)
		text = "Requests: the ledger cannot be read.\n"
	}
	if _, err := io.WriteString(out, text); err != nil {
		return exitFailed
	}
	return exitOK
}

// requestSession is a call of the session the harness runs, once the ledger
// is live.
func requestSession(ctx context.Context, clk clock.Clock, root, dir string, out io.Writer) (requestCall, func() error, error) {
	c := requestCall{by: os.Getenv("CLAUDE_CODE_SESSION_ID"), now: clk.Now(), out: out}
	if c.by == "" {
		return c, nil, errors.New("no harness session is asking")
	}
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return c, nil, err
		}
	}
	if err := store.Present(dir); err != nil {
		return c, nil, err
	}
	p, s, m, err := openLedger(ctx, clk, root, dir)
	if err != nil {
		return c, nil, err
	}
	c.s, c.aside = s, asideOf(p.dir)
	err = func() error {
		row, err := s.Session(ctx, c.by)
		if err != nil {
			return err
		}
		if row == nil {
			return fmt.Errorf("the session %s has no live row", c.by)
		}
		c.program = row.Program
		current, err := m.Current(ctx, ledger.Slice.Name, "")
		if err != nil {
			return err
		}
		if !current || !m.Live(ctx, ledger.Slice.Name, c.program) {
			return errors.New("the request ledger is not on")
		}
		c.set, err = readLedger(ctx, clk, root, p.dir)
		return err
	}()
	if err != nil {
		return c, nil, errors.Join(err, s.Close())
	}
	return c, s.Close, nil
}
