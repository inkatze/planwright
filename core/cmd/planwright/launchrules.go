package main

import (
	"cmp"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	launchRulesUsage = "usage: planwright launch-rules judge|watch --by launcher|flight|offload|queue --fleet <dir> --name <launch> [--program <p>] [--kind <kind>] [--scope <s>]" +
		" [--dir <dir> [--branch <b>]] [--pr <n>] [--brief <file>] [--goal <goal>] [--reason <words>] [--reason-held <launch>] [--carried] [--queued <id>] [--dispatched <host>:<owner>/<repository>] [--dry-run]" +
		" | launch-rules hold --name <launch> [--reason <words>] [--goal <goal>] [--program <p>] [--scope <s> --dir <dir>]" +
		" | launch-rules carry --fleet <dir> --name <launch> --scope <s> --dir <dir> [--program <p>] | launch-rules goals | launch-rules vouch|release --scope <s> --dir <dir> | launch-rules dispatch record|end ..."

	// goalsKey is the setting that names the goals list.
	goalsKey = "launch_goals_file"

	// rowLimit is the longest session row or queue entry read, in bytes.
	rowLimit = 64 << 10
)

// rulesMark is left in the fleet home once the rules have decided there, as
// launchMark is.
var rulesMark = filepath.Join("mission-control", "launch-rules-live")

// launchCases are the launches that must be let through; a test stands in for
// them.
var launchCases = launchrules.MustAllow

var (
	launchWord = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._=@:-]{0,127}$`)
	queueEntry = regexp.MustCompile(`^q[0-9]{1,12}\.[0-9a-f]{8}$`)
)

// rulesCall is one launch as the rules judge it.
type rulesCall struct {
	*launchCall
	// by is the script that launches: the launcher, the flight's, the
	// offload's, or the queue, which takes a launch for later.
	by     string
	scope  string
	given  launchrules.Purpose
	queued string
	// placed is the branch the session works on where ask.Branch names another
	// for the landing hold, a hyphen standing for none.
	placed string
	// brief is the file whose opening line may start a task: the brief, or the
	// caller's ask.
	brief string
	// word is what another host said of the task's dispatch, and taken the
	// record this host keeps of it.
	word  string
	sent  hostWord
	taken *launchrules.Dispatch
	dry   bool
	// launched says the launcher judged this launch already and hands it on.
	launched bool
	// brought is what the host a launch comes from took for it from its own
	// record. It stands behind this host's.
	carried bool
	brought launchrules.Purpose
	// handed says that given is what the launcher's row says of it.
	handed bool
	// started says the launch is made, and is only watched.
	started bool
	// queuedAs is the launch its queue entry must be of.
	queuedAs struct{ kind, scope string }
}

// flags are the arguments launch-check admit and launch-rules judge share.
func (r *rulesCall) flags(fs *flag.FlagSet) {
	fs.StringVar(&r.scope, "scope", "", "the launch's scope")
	fs.StringVar(&r.given.Goal, "goal", "", "the goal it moves")
	fs.StringVar(&r.given.Reason, "reason", "", "why it moves none")
	fs.StringVar(&r.given.HeldBy, "reason-held", "", "the launch that holds its reason on another host")
	fs.BoolVar(&r.carried, "carried", false, "the host it comes from took that goal or launch from its own record")
	fs.StringVar(&r.queued, "queued", "", "the queue entry it is replayed from")
	fs.StringVar(&r.word, "dispatched", "", "the host, and its repository, that dispatched the task its scope names")
	fs.StringVar(&r.brief, "brief", "", "the file its brief or the caller's ask is in")
}

// misgiven says that one of those arguments has no form a record can hold, and
// puts the purpose into the form one does.
func (r *rulesCall) misgiven() error {
	if err := r.given.Check(); err != nil {
		return err
	}
	if r.queued != "" && (!queueEntry.MatchString(r.queued) || !launchProgram.MatchString(r.ask.Program)) {
		return errors.New("--queued names an entry of the program's queue")
	}
	if r.word != "" {
		var ok bool
		if r.sent, ok = readWord(r.word); !ok {
			return errors.New("--dispatched takes <host>:<owner>/<repository>")
		}
	}
	r.given = stated(r.given)
	if r.carried {
		if r.given.None() || r.given.Reason != "" || r.queued != "" {
			return errors.New("--carried says where a --goal or a --reason-held was taken from")
		}
		r.brought, r.given = r.given, launchrules.Purpose{}
	}
	r.queuedAs.kind, r.queuedAs.scope = r.ask.Kind, r.scope
	return nil
}

// stands is what the launch was given, or else brought.
func (r *rulesCall) stands() launchrules.Purpose {
	if r.given.None() {
		return r.brought
	}
	return r.given
}

// stated is a purpose as it is recorded, told and compared: its reason masked,
// and within the limit where masking made it longer.
func stated(p launchrules.Purpose) launchrules.Purpose {
	p = p.Worded()
	if p.Reason = redact.Text(p.Reason); len(p.Reason) > launchrules.ReasonLimit {
		p.Reason = strings.ToValidUTF8(p.Reason[:launchrules.ReasonLimit], "")
	}
	return p
}

// launchRulesCmd answers the scripts that launch: judge says whether the
// rules let a launch start and keeps what it is for, watch has the trial see
// one they were switched off for, once it has started, and hold keeps the words
// of a reason here before the launch goes to another host without them, printing
// `none` where it holds none, and a goal where the list here holds it. carry
// says what a launch sent there with nothing given is for, by this host's
// record: `none`, or `carried` and a line for each part, a reason by the launch
// that holds its words here; it refuses one that cannot be written down. goals
// says whether the operator's list can be read: `none`, `read` or
// `unreadable<TAB><why>`. vouch says what this host's record holds of the task a
// launch for another host names: `dispatched<TAB><word>`, which that host takes
// as --dispatched, or `none`. release takes back the dispatch such a word was
// taken for when its launch did not start, and prints `ended` or `none`. dispatch
// is /orchestrate's verb.
func launchRulesCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	misused := func(why string) int {
		fmt.Fprintln(errw, launchRulesUsage)
		// Last, where the scripts look for what to repeat.
		if why != "" {
			fmt.Fprintln(errw, "planwright: launch-rules:", why)
		}
		return exitUsage
	}
	if len(args) > 0 && args[0] == "dispatch" {
		return dispatchCmd(ctx, args[1:], clk, out, errw)
	}
	if len(args) == 0 || !slices.Contains([]string{"judge", "watch", "hold", "carry", "goals", "vouch", "release"}, args[0]) {
		return misused("")
	}
	mode := args[0]
	r := &rulesCall{launchCall: &launchCall{root: os.Getenv("PLANWRIGHT_ROOT"), clk: clk, out: out, errw: errw}}
	if mode == "goals" {
		if len(args) > 1 {
			return misused("")
		}
		if r.root == "" {
			return r.failed(errNoRoot)
		}
		return r.goals(ctx)
	}
	fs := flag.NewFlagSet("launch-rules "+mode, flag.ContinueOnError)
	fs.SetOutput(errw)
	if mode == "vouch" || mode == "release" {
		fs.StringVar(&r.scope, "scope", "", "the launch's scope")
		fs.StringVar(&r.dir, "dir", "", "a checkout of the repository it works in")
		if fs.Parse(args[1:]) != nil || fs.NArg() > 0 || r.scope == "" || r.dir == "" {
			return misused("")
		}
		if mode == "release" {
			return r.release(ctx)
		}
		return r.vouch(ctx)
	}
	fs.StringVar(&r.ask.Program, "program", "", "the launching program")
	fs.StringVar(&r.ask.Name, "name", "", "the launch's name")
	switch mode {
	case "carry":
		fs.StringVar(&r.fleet, "fleet", "", "the fleet home")
		fs.StringVar(&r.scope, "scope", "", "the launch's scope")
		fs.StringVar(&r.dir, "dir", "", "a checkout of the repository it works in")
	case "hold":
		fs.StringVar(&r.given.Goal, "goal", "", "the goal it moves")
		fs.StringVar(&r.given.Reason, "reason", "", "why it moves none")
		fs.StringVar(&r.scope, "scope", "", "the launch's scope")
		fs.StringVar(&r.dir, "dir", "", "a checkout of the repository it works in")
	default:
		fs.StringVar(&r.fleet, "fleet", "", "the fleet home")
		fs.StringVar(&r.by, "by", "", "the script that launches")
		fs.StringVar(&r.ask.Kind, "kind", "", "the launch kind or settings profile")
		fs.StringVar(&r.ask.Pull, "pr", "", "the open pull request it works on")
		fs.StringVar(&r.ask.Branch, "branch", "", "the branch it starts on")
		fs.StringVar(&r.dir, "dir", "", "a checkout of the repository that branch is in")
		fs.BoolVar(&r.dry, "dry-run", false, "nothing starts, so nothing is recorded")
		r.flags(fs)
	}
	// unread answers for a launch that cannot be read. Its script holds it
	// where the rules' mark stands, so they leave it first where they decide.
	unread := func(why string) int {
		if fleet, err := filepath.Abs(r.fleet); mode == "judge" && err == nil && r.fleet != "" && r.root != "" {
			r.fleet = fleet
			if _, err := r.inForce(ctx); err != nil {
				return r.refused(err.Error())
			}
		}
		return misused(why)
	}
	if fs.Parse(args[1:]) != nil || fs.NArg() > 0 || !launchWord.MatchString(r.ask.Name) ||
		(r.ask.Program != "" && !launchProgram.MatchString(r.ask.Program)) || (r.ask.Pull != "" && !verb.WellFormed(verb.Pull, r.ask.Pull)) {
		return unread("")
	}
	if mode == "hold" && r.given.None() {
		return misused("it states nothing to hold")
	}
	if err := r.misgiven(); err != nil {
		return unread(err.Error())
	}
	if r.root == "" {
		return r.failed(errNoRoot)
	}
	if mode == "hold" {
		ctx, cancel := judgeWithin(ctx, clk, shadowDeadline)
		defer cancel()
		return r.hold(ctx)
	}
	fleet, err := filepath.Abs(r.fleet)
	if r.fleet == "" || err != nil || mode != "carry" && !slices.Contains([]string{"launcher", "flight", "offload", "queue"}, r.by) {
		return misused("")
	}
	r.fleet = fleet
	if mode == "carry" {
		return r.carry(ctx)
	}
	r.handedOn()
	if mode == "watch" {
		return r.watch(ctx)
	}
	return r.judge(ctx)
}

// handedOn reads the launch the launcher hands the offload's script to start:
// its row, still launching, says whose it is, what it is for and whether it is a
// replay. What the script itself says it starts is judged all the same.
func (r *rulesCall) handedOn() {
	if r.by != "offload" {
		return
	}
	row, err := r.row(r.ask.Name)
	if err != nil || row["state"] != "launching" {
		return
	}
	r.launched = true
	if p := rowPurpose(row); r.given.None() && p.Check() == nil {
		r.given = stated(p)
		r.handed = !r.given.None()
	}
	if launchProgram.MatchString(row["program"]) {
		r.ask.Program = row["program"]
	}
	if id := given(row["queued"]); queueEntry.MatchString(id) {
		r.queued, r.queuedAs.kind, r.queuedAs.scope = id, row["kind"], row["scope"]
	}
}

func (r *rulesCall) failed(err error) int {
	fmt.Fprintln(r.errw, "planwright: launch-rules:", err)
	return exitFailed
}

func (r *rulesCall) goals(ctx context.Context) int {
	ctx, cancel := judgeWithin(ctx, r.clk, launchDeadline)
	defer cancel()
	switch l := r.listing(ctx); l.State {
	case launchrules.NoList:
		fmt.Fprintln(r.out, "none")
	case launchrules.ListRead:
		fmt.Fprintln(r.out, "read")
	default:
		fmt.Fprintf(r.out, "unreadable\t%s\n", l.Why)
	}
	return exitOK
}

// hold records a goal only from the list here: the host the launch goes to
// checks one it is given, and not one a later launch takes from this record.
func (r *rulesCall) hold(ctx context.Context) int {
	p := r.given
	if p.Goal != "" {
		if l := r.listing(ctx); l.State != launchrules.ListRead || !slices.Contains(l.List.Names(), p.Goal) {
			p.Goal = ""
		}
	}
	if !p.None() {
		st, err := openRecorderStore(ctx, r.clk)
		if err != nil {
			return r.failed(err)
		}
		defer func() { _ = st.Close() }()
		r.ofScope()
		work, err := r.work(ctx)
		if err != nil {
			// Sent from no checkout, it is known by its name alone.
			work = launchrules.Launch{Program: r.ask.Program, Name: r.ask.Name}
		}
		if err := launchrules.RecordPurpose(ctx, st, work, p); err != nil {
			return r.failed(err)
		}
	}
	if p.Reason == "" {
		fmt.Fprintln(r.out, "none")
	}
	return exitOK
}

// ofScope takes the branch of the task its scope names, which a launch sent
// elsewhere works on.
func (r *rulesCall) ofScope() {
	if _, branch, ok := launchrules.Unit(r.scope); ok {
		r.ask.Branch = branch
	}
}

// judge prints `off`, `admitted`, or `refused<TAB><message>`, after the first
// what the launch gives and after the second what it is recorded for, a line for
// each part. While the rules are off it reads their switch and nothing else, so
// a launch waits for no more, and says of one handed on that its launcher has it
// watched.
func (r *rulesCall) judge(ctx context.Context) int {
	live, err := r.inForce(ctx)
	if err != nil {
		return r.refused(err.Error())
	}
	if !live {
		fmt.Fprintln(r.out, "off")
		if r.launched {
			fmt.Fprintln(r.out, "watched\tby the launcher")
		}
		r.tell(r.stands())
		return exitOK
	}
	ctx, cancel := judgeWithin(ctx, r.clk, launchDeadline)
	defer cancel()
	st, serr := openRecorderStore(ctx, r.clk)
	if serr == nil {
		defer func() { _ = st.Close() }()
	}
	j := r.read(ctx, st, serr)
	r.raise(ctx, j)
	if len(j.Holds) == 0 {
		r.settle(ctx, st, serr, &j)
	}
	if len(j.Holds) > 0 {
		return r.refused(heldBy(j.Holds, nil))
	}
	fmt.Fprintln(r.out, "admitted")
	r.tell(j.Purpose)
	return exitOK
}

func (r *rulesCall) refused(why string) int {
	fmt.Fprintf(r.out, "refused\t%s\n", admission.Printable("refusing to launch "+r.ask.Name+", "+why))
	return exitHeld
}

// heldBy names every input that holds a launch, the launch check's own first.
func heldBy(rules []launchrules.Hold, check []admission.Reading) string {
	var parts []string
	for _, h := range check {
		word := ": "
		if h.State != admission.Held {
			word = " could not be read: "
		}
		parts = append(parts, h.Input+word+h.Why)
	}
	for _, h := range rules {
		parts = append(parts, h.String())
	}
	return "held by " + strings.Join(parts, "; ")
}

// tell prints what the launch is recorded for, as the session's row holds it,
// and that a dispatch was recorded for it on another host's word.
func (r *rulesCall) tell(p launchrules.Purpose) {
	for _, part := range [][2]string{{"goal", p.Goal}, {"reason", p.Reason}, {"reason-held", p.HeldBy}} {
		if part[1] != "" {
			fmt.Fprintf(r.out, "%s\t%s\n", part[0], admission.Printable(part[1]))
		}
	}
	if r.taken != nil && !r.dry {
		fmt.Fprintln(r.out, "dispatch\ttaken")
	}
}

// inForce says whether the rules decide here. Once they have, a switch that
// cannot be read is live. The error is a mark that could not be left, with
// which no launch is judged.
func (r *rulesCall) inForce(ctx context.Context) (bool, error) {
	ctx, cancel := judgeWithin(ctx, r.clk, shadowDeadline)
	defer cancel()
	mark := filepath.Join(r.fleet, rulesMark)
	live, err := r.switchedOn(ctx, launchrules.Slice.Name, mark)
	if err != nil {
		if live = marked(mark); live {
			fmt.Fprintln(r.errw, "planwright: launch-rules:", err)
		}
	}
	if !live {
		return false, nil
	}
	if err := leaveMark(mark); err != nil {
		return true, fmt.Errorf("the launch rules' live mark could not be left: %w", err)
	}
	return true, nil
}

// watch records what a launch the rules did not decide is for, and judges it
// for the trial. The launch has started by then, so whatever fails here is only
// said. One that started as the rules came into force is recorded and not in the
// trial.
func (r *rulesCall) watch(ctx context.Context) int {
	r.started = true
	live, unmarked := r.inForce(ctx)
	ctx, cancel := judgeWithin(ctx, r.clk, launchDeadline)
	defer cancel()
	st, serr := openRecorderStore(ctx, r.clk)
	if serr != nil {
		fmt.Fprintln(r.errw, "planwright: launch-rules: this launch was not watched:", serr)
		return exitOK
	}
	defer func() { _ = st.Close() }()
	// First, so that nothing slow to read below loses it.
	was := launchrules.Judgement{Purpose: r.given}
	if !r.brought.None() {
		if p, err := r.kept(ctx, st); err == nil {
			was.Purpose = p
		}
	}
	r.settle(ctx, st, nil, &was)
	j := r.read(ctx, st, nil)
	seen := j
	if !was.Purpose.None() {
		seen.Purpose = was.Purpose
	}
	r.keepStart(ctx, st, nil, seen)
	if live || unmarked != nil {
		return exitOK
	}
	var err error
	if len(j.Holds) > 0 {
		o := liveswitch.Observation{}
		if launchrules.Holds(launchCases, j.Facts) {
			o.Differs = liveswitch.MustAllowRefusal
		}
		err = r.trial(ctx, st, o)
		j.Holds = nil
	} else {
		err = r.trial(ctx, st, liveswitch.Observation{})
	}
	if r.given.None() {
		r.settle(ctx, st, nil, &j)
	}
	// Kept as a dispatch here is while the rules are lifted, for their return.
	if marked(filepath.Join(r.fleet, rulesMark)) {
		err = errors.Join(err, r.keepTaken(ctx, st))
	}
	for _, h := range append(was.Holds, j.Holds...) {
		err = errors.Join(err, errors.New(h.String()))
	}
	if err != nil {
		fmt.Fprintln(r.errw, "planwright: launch-rules: this launch was not watched whole:", admission.Printable(err.Error()))
	}
	return exitOK
}

// trial adds the launch to the slice's shadow record. One put in the queue is
// seen when it is replayed, and one the launcher hands the offload's script was
// seen by the launcher's own call.
func (r *rulesCall) trial(ctx context.Context, st *store.Store, o liveswitch.Observation) error {
	if r.by == "queue" || r.dry || r.launched {
		return nil
	}
	m, err := switches(r.root)(st)
	if err != nil {
		return err
	}
	return m.Trial(ctx, launchrules.Slice.Name, "", o)
}

// read judges the launch on what this install and this host hold.
func (r *rulesCall) read(ctx context.Context, st *store.Store, serr error) launchrules.Judgement {
	a := launchrules.Ask{Kind: r.ask.Kind}
	if r.queued != "" {
		// The queue drops the entry of a launch that has started.
		if err := r.inQueue(); err != nil && !r.started {
			return launchrules.Judgement{Facts: launchrules.Facts{Asked: true}, Holds: []launchrules.Hold{{
				Input: launchrules.PurposeInput, Unreadable: true, Why: err.Error(),
			}}}
		}
		a.Queued = true
	}
	a.Given = r.given
	recorded := !a.Queued && serr == nil && r.recorded(ctx, st)
	if recorded {
		a.Given = launchrules.Purpose{}
	}
	j := launchrules.Judge(ctx, a, launchrules.Reads{
		List: r.listing,
		Taken: func(ctx context.Context) (launchrules.Purpose, error) {
			if recorded {
				return r.given, nil
			}
			if serr != nil {
				return launchrules.Purpose{}, serr
			}
			return r.kept(ctx, st)
		},
	})
	// A kind that is not asked is recorded for what it brought too.
	if !j.Facts.Asked && !r.brought.None() && serr == nil {
		if p, err := r.kept(ctx, st); err == nil {
			j.Purpose = p
		}
	}
	if j.Dropped != "" {
		fmt.Fprintf(r.errw, "planwright: launch-rules: goal %q is not found on the goals list, so it is not kept\n", j.Dropped)
	}
	r.judgeTask(ctx, &j, st, serr)
	return j
}

// kept is what the launch's work or its name is recorded for here, else what it
// brought, else what the session that starts it is recorded for.
func (r *rulesCall) kept(ctx context.Context, st *store.Store) (launchrules.Purpose, error) {
	work, err := r.work(ctx)
	if err != nil {
		return launchrules.Purpose{}, err
	}
	if p, err := launchrules.RecordedPurpose(ctx, st, work); err != nil || !p.None() {
		return p, err
	}
	if !r.brought.None() {
		return r.brought, nil
	}
	return r.starters(ctx, st)
}

func (r *rulesCall) carry(ctx context.Context) int {
	ctx, cancel := judgeWithin(ctx, r.clk, shadowDeadline)
	defer cancel()
	st, err := openRecorderStore(ctx, r.clk)
	if err != nil {
		return r.failed(err)
	}
	defer func() { _ = st.Close() }()
	r.ofScope()
	p, err := r.kept(ctx, st)
	if err != nil {
		return r.failed(err)
	}
	if p.None() {
		fmt.Fprintln(r.out, "none")
		return exitOK
	}
	if p.Reason != "" {
		if err := launchrules.RecordPurpose(ctx, st, launchrules.Launch{Program: r.ask.Program, Name: r.ask.Name}, p); err != nil {
			return r.refused("the reason on record for its work could not be written down for it: " + flat(err))
		}
		p.Reason, p.HeldBy = "", r.ask.Name
	}
	fmt.Fprintln(r.out, "carried")
	r.tell(p)
	return exitOK
}

// recorded says that what the launcher's row says this launch is for is what is
// on record for it, so it is taken and not checked again.
func (r *rulesCall) recorded(ctx context.Context, st *store.Store) bool {
	if !r.handed {
		return false
	}
	p, err := launchrules.RecordedPurpose(ctx, st, launchrules.Launch{Name: r.ask.Name})
	return err == nil && p == r.given
}

// raise raises an event for each input that could not be read. A launch of no
// program has no events to raise it in.
func (r *rulesCall) raise(ctx context.Context, j launchrules.Judgement) {
	a := r.ask
	if a.Program == "" {
		a.Program = r.startersProgram()
	}
	if a.Program == "" {
		return
	}
	for _, h := range j.Holds {
		if !h.Unreadable {
			continue
		}
		bounded, cancel := judgeWithin(context.WithoutCancel(ctx), r.clk, raiseDeadline)
		err := r.event(bounded, a, "launch-input-unreadable", h.Input+" could not be read, so the launch is held: "+h.Why)
		cancel()
		if err != nil {
			fmt.Fprintln(r.errw, "planwright: launch-rules:", err)
		}
	}
}

// settle writes what the launch is for before it starts, and then the dispatch
// it took another host's word for, which stands for no launch held here. One
// that cannot be written holds the launch.
func (r *rulesCall) settle(ctx context.Context, st *store.Store, serr error, j *launchrules.Judgement) {
	if !j.Purpose.None() && r.by != "queue" && !r.dry {
		work, err := r.work(ctx)
		if err = errors.Join(serr, err); err == nil {
			err = launchrules.RecordPurpose(ctx, st, work, j.Purpose)
		}
		if err != nil {
			j.Holds = append(j.Holds, launchrules.Hold{Input: launchrules.PurposeInput, Why: fmt.Sprintf("the launch's purpose could not be recorded: %v", err)})
			return
		}
	}
	if r.started {
		return
	}
	if err := r.keepTaken(ctx, st); err != nil {
		j.Holds = append(j.Holds, launchrules.Hold{Input: launchrules.TaskInput, Why: fmt.Sprintf("its dispatch could not be recorded: %v", err)})
		return
	}
	r.keepStart(ctx, st, serr, *j)
}

// keepStart writes the launch's own record (REQ-G1.18). The launcher's own call
// wrote that of one it hands the offload's script, and one put in the queue is
// written when it is replayed. No launch fails for want of it.
func (r *rulesCall) keepStart(ctx context.Context, st *store.Store, err error, j launchrules.Judgement) {
	if r.by == "queue" || r.dry || r.launched {
		return
	}
	if err == nil {
		err = launchrules.RecordStart(context.WithoutCancel(ctx), st, launchrules.Start{
			Program: cmp.Or(r.ask.Program, r.startersProgram()), Name: r.ask.Name, Kind: r.ask.Kind, Tasks: j.Tasks, Purpose: j.Purpose,
		})
	}
	if err != nil {
		fmt.Fprintln(r.errw, "planwright: launch-rules: the launch has no record of its own:", admission.Printable(err.Error()))
	}
}

// listing reads the operator's goals list.
func (r *rulesCall) listing(ctx context.Context) launchrules.Listing {
	path, err := knobs.PersonalPath(ctx, r.root, goalsKey)
	switch {
	case err != nil:
		return launchrules.Listing{State: launchrules.SettingUnreadable, Why: "the goals list's setting: " + flat(err)}
	case path == "":
		return launchrules.Listing{State: launchrules.NoList}
	}
	b, err := plainFile(path, launchrules.ListLimit)
	if err == nil {
		var l launchrules.List
		if l, err = launchrules.ParseList(b); err == nil {
			return launchrules.Listing{State: launchrules.ListRead, List: l}
		}
	}
	return launchrules.Listing{State: launchrules.ListUnreadable, Why: "the goals list: " + flat(err)}
}

func flat(err error) string {
	return strings.Join(strings.Fields(admission.Printable(err.Error())), " ")
}

// openPlain opens a regular file without waiting, so a pipe in its place is
// refused and never read.
func openPlain(path string) (*os.File, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0) //nolint:gosec // G304: a file the operator's setting, this fleet home or the launch script names
	if err != nil {
		return nil, err
	}
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return nil, errors.Join(err, fmt.Errorf("%s is no plain file", path), f.Close())
	}
	return f, nil
}

// plainFile reads a regular file of at most limit bytes.
func plainFile(path string, limit int64) ([]byte, error) {
	f, err := openPlain(path)
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err == nil && int64(len(b)) > limit {
		err = fmt.Errorf("%s is over %d bytes", path, limit)
	}
	return b, err
}

// work names the launch and what it works on. The branch a primary checkout
// stands on is no launch's own.
func (r *rulesCall) work(ctx context.Context) (launchrules.Launch, error) {
	l := launchrules.Launch{Program: r.ask.Program, Name: r.ask.Name}
	branch := r.on()
	if branch == "" || r.dir == "" {
		return l, nil
	}
	repo, standing, err := repository(ctx, r.dir)
	if err != nil {
		return launchrules.Launch{}, err
	}
	if standing != branch {
		l.Repo, l.Branch = repo, branch
	}
	return l, nil
}

// on is the branch the session works on.
func (r *rulesCall) on() string {
	if r.placed != "" {
		return given(r.placed)
	}
	return r.ask.Branch
}

// repository names the repository of a checkout, as its forge does or else by
// its git directory, and the branch its primary checkout stands on when dir
// is that checkout.
func repository(ctx context.Context, dir string) (name, standing string, err error) {
	out, err := gitIn(ctx, dir, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir")
	if err != nil {
		return "", "", fmt.Errorf("%s is no repository git can read: %w", dir, err)
	}
	own, common, ok := strings.Cut(strings.TrimSuffix(string(out), "\n"), "\n")
	if !ok || !filepath.IsAbs(common) || strings.Contains(common, "\n") {
		return "", "", fmt.Errorf("git names no directory for %s", dir)
	}
	if own == common {
		// It exits 1 on a detached head, which stands on no branch.
		head, _ := gitIn(ctx, dir, "symbolic-ref", "-q", "--short", "HEAD")
		standing = strings.TrimSpace(string(head))
	}
	if url, err := gitIn(ctx, dir, "config", "--get", "remote.origin.url"); err == nil {
		if repo, ok := push.Repo(strings.TrimSpace(string(url)), forgeHost); ok && verb.WellFormed(verb.Repo, repo) {
			return strings.ToLower(repo), standing, nil
		}
	}
	if common, err = filepath.EvalSymlinks(common); err != nil {
		return "", "", err
	}
	return common, standing, nil
}

// starter is the session this launch is made from, by the name its own launch
// gave it.
func starter() string {
	for _, name := range []string{"PLANWRIGHT_SESSION_HANDLE", "PLANWRIGHT_WORKER_HANDLE"} {
		if v := os.Getenv(name); v != "" {
			return v
		}
	}
	return ""
}

// starters is what the session that starts this launch was itself launched
// for. A mission control has no purpose of its own to hand on.
func (r *rulesCall) starters(ctx context.Context, st *store.Store) (launchrules.Purpose, error) {
	name := starter()
	if name == "" {
		return launchrules.Purpose{}, nil
	}
	if !launchWord.MatchString(name) {
		return launchrules.Purpose{}, errors.New("the session that starts it has a name no launch gives")
	}
	row, err := r.row(name)
	if err != nil {
		return launchrules.Purpose{}, fmt.Errorf("the row of the session that starts it: %w", err)
	}
	if row["kind"] == "mission-control" {
		return launchrules.Purpose{}, nil
	}
	if p := rowPurpose(row); !p.None() {
		return p, p.Check()
	}
	return launchrules.RecordedPurpose(ctx, st, launchrules.Launch{Name: name})
}

// rowPurpose is what a session's row says its launch was for.
func rowPurpose(row map[string]string) launchrules.Purpose {
	return launchrules.Purpose{Goal: given(row["goal"]), Reason: given(row["reason"]), HeldBy: given(row["reason-held"])}.Worded()
}

func (r *rulesCall) startersProgram() string {
	name := starter()
	if !launchWord.MatchString(name) {
		return ""
	}
	if row, err := r.row(name); err == nil && launchProgram.MatchString(row["program"]) {
		return row["program"]
	}
	return ""
}

// given reads a row's or an entry's field, where a hyphen stands for none.
func given(v string) string {
	if v == "-" {
		return ""
	}
	return v
}

// row reads a session's row, nil when it has none. A field the row does not
// hold, as in one written before the field was, reads as none.
func (r *rulesCall) row(name string) (map[string]string, error) {
	fields, err := record(filepath.Join(r.fleet, "mission-control", "sessions", name))
	if errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) {
		return nil, nil //nolint:nilnil // no row is an answer
	}
	if err != nil {
		return nil, err
	}
	if fields["name"] != name || fields["kind"] == "" || fields["program"] == "" {
		return nil, errors.New("it is torn")
	}
	return fields, nil
}

// record reads a file of one tab-separated field a line, format 1.
func record(path string) (map[string]string, error) {
	b, err := plainFile(path, rowLimit)
	if err != nil {
		return nil, err
	}
	if !strings.HasSuffix(string(b), "\n") {
		return nil, errors.New("it is torn")
	}
	fields := map[string]string{}
	for line := range strings.Lines(string(b)) {
		k, v, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		if _, seen := fields[k]; seen {
			return nil, fmt.Errorf("it holds two %q fields", k)
		}
		fields[k] = v
	}
	if fields["format"] != "1" {
		return nil, fmt.Errorf("its format is %q", fields["format"])
	}
	return fields, nil
}

// inQueue holds a replay to the entry it names: the same launch, with the
// purpose it was queued with. An entry with no such fields was queued with
// none.
func (r *rulesCall) inQueue() error {
	e, err := record(filepath.Join(r.fleet, "mission-control", r.ask.Program, "usage", "queue", r.queued, "entry"))
	if err != nil {
		return fmt.Errorf("the queue entry %s: %w", r.queued, err)
	}
	was := stated(launchrules.Purpose{Goal: given(e["goal"]), Reason: given(e["reason"]), HeldBy: given(e["reason-held"])})
	if r.launched {
		r.given = was
	}
	if e["action"] != "launch" || e["id"] != r.queued || e["scope"] != r.queuedAs.scope || e["kind"] != r.queuedAs.kind || was != r.given {
		return fmt.Errorf("the queue entry %s is of another launch", r.queued)
	}
	return r.given.Check()
}
