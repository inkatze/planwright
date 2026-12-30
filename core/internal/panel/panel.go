// Package panel writes the mission-control panel's status lines from the
// store's records: one plain line per open unit of work, per item waiting on
// the operator and per pull request ready to merge, each with the time its
// record was last read, and one for each thing the records do not tell. It
// changes none of them.
package panel

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// Kind is what a line is about.
type Kind string

// The kinds of line. Unknown says what the records do not tell of the kind its
// Of names, so an empty list of that kind is never read as none.
const (
	Waiting Kind = "waiting"
	Ready   Kind = "ready"
	Unit    Kind = "unit"
	Unknown Kind = "unknown"
)

// Line is one status line. Ref is a ready pull request, as owner/name#number.
type Line struct {
	Kind, Of  Kind
	Text, Ref string
}

// Unjoined are the records the lines need that ReadPanel does not read.
type Unjoined interface {
	// Titles are the titles of a program's units, by a session working on
	// the unit.
	Titles(ctx context.Context, program string) (map[string]string, error)
	// ReadyKept says whether each pull request's readiness is recorded when
	// it changes.
	ReadyKept() bool
}

// None is Unjoined with no records.
type None struct{}

// Titles gives none.
func (None) Titles(context.Context, string) (map[string]string, error) {
	return map[string]string{}, nil
}

// ReadyKept is false: nothing records it.
func (None) ReadyKept() bool { return false }

// Lines writes a program's lines from the store in Dir.
type Lines struct {
	Dir string
	// Wait bounds the wait for a store another process holds.
	Wait     time.Duration
	Clock    clock.Clock
	Zone     *time.Location
	Host     proc.Reader
	Unjoined Unjoined
}

// The lengths a record's text is cut to.
const (
	titleMax = 80
	askMax   = 200
)

const (
	// cleanMax is the most bytes of a record's text that are kept: masking a
	// long one would outlast the time the panel gives the core.
	cleanMax = 4 << 10
	// marksMax is the most marks one character keeps: more of them would be
	// drawn over the lines beside it.
	marksMax = 5
)

// What the records do not tell.
const (
	sessionsUnkept  = "Not every session is on record, so what is in progress is not fully known"
	promptsUnkept   = "Not every permission prompt is on record, so one may wait for your yes"
	questionsUnkept = "Not every question is on record, so one may wait for your answer"
	holderUnsure    = "Something waits with a session that is not known to run, so it may wait for you"
	readyUnkept     = "Which pull requests are ready to merge is not on record, so one may wait for you"
)

// Read writes the lines: what waits on the operator, what is ready to merge,
// then the open units. A record that cannot be read is an error, never a line
// left out.
func (l *Lines) Read(ctx context.Context, program string) ([]Line, error) {
	r, err := store.ReadPanel(ctx, l.Dir, l.Wait, program)
	if err != nil {
		return nil, err
	}
	titles, err := l.Unjoined.Titles(ctx, program)
	if err != nil {
		return nil, err
	}
	read := " · read " + l.Clock.Now().In(l.Zone).Format("2 Jan 15:04")
	var out []Line
	add := func(line Line) {
		line.Text += read
		out = append(out, line)
	}
	unknown := func(of Kind, text string) { add(Line{Kind: Unknown, Of: of, Text: text}) }

	// Asked before a worker marked done is left out: one that runs can still ask.
	unasked := slices.ContainsFunc(r.Workers, func(w store.PanelWorker) bool {
		return !w.Launched && (!w.Completed || running(l.Host, w.Worker) != proc.Exited)
	})
	var left []store.PanelWorker
	r.Workers = slices.DeleteFunc(r.Workers, func(w store.PanelWorker) bool {
		done := w.Completed && !goesOn(l.Host, w)
		if done {
			left = append(left, w)
		}
		return done
	})
	key := unitKeys(r.Workers, left)
	// While the step machine does not decide, a run it opened stands still, and
	// one from before it last began to decide may have stood still since: where
	// such a run is now is not known.
	on := decides(r, steps.Slice.Name, steps.Code)
	for i, w := range r.Workers {
		if !on || w.Opened.Before(r.Live[steps.Slice.Name].At) {
			r.Workers[i].Points = nil
		}
	}
	say := speaker{names: handles(r.Names)}
	units := say.units(l.Host, key, r.Workers, titles)
	unsure := takeOver(l.Host, r)
	for _, q := range r.Questions {
		add(Line{Kind: Waiting, Text: say.question(q.Text, asker(q, units))})
	}
	raised := map[string]bool{}
	for _, it := range r.Waiting {
		// One request can be raised, overdue and past its date.
		if it.Kind == store.KindRequest && it.Refers != "" {
			if raised[it.Refers] {
				continue
			}
			raised[it.Refers] = true
		}
		for _, text := range say.waiting(it, units) {
			add(Line{Kind: Waiting, Text: text})
		}
	}
	kept := decides(r, sessions.Slice.Name, sessions.Code) && !r.Shadowed
	if !kept || unasked {
		unknown(Waiting, promptsUnkept)
	}
	if unsure {
		unknown(Waiting, holderUnsure)
	}
	if !decides(r, records.Slice.Name, records.Code) {
		unknown(Waiting, questionsUnkept)
	}
	for _, p := range say.ready(r.Ready) {
		add(p)
	}
	if !l.Unjoined.ReadyKept() {
		unknown(Ready, readyUnkept)
	}
	for _, u := range units {
		add(Line{Kind: Unit, Text: u.title + ": " + u.doing()})
	}
	if !kept {
		unknown(Unit, sessionsUnkept)
	}
	return out, nil
}

// decides reports whether a slice's switch is on for the code this executable
// holds: one turned on for other code goes off at its next use.
func decides(r *store.PanelRecords, slice, code string) bool {
	s, on := r.Live[slice]
	return on && code != "" && s.Version == "code "+code
}

// goesOn reports whether a worker marked done may still be at a step.
func goesOn(host proc.Reader, w store.PanelWorker) bool {
	if len(w.Points) == 0 || running(host, w.Worker) == proc.Exited {
		return false
	}
	p := newest(w.Points)
	return p.State == "resolved" && stopper(p, w.Records) == ""
}

// takeOver makes the operator's what an ended session still holds, and reports
// whether a session not known to run holds more.
func takeOver(host proc.Reader, r *store.PanelRecords) (unsure bool) {
	for _, h := range r.Held {
		switch state := running(host, h.Holder); {
		case state == proc.Alive:
		case state != proc.Exited:
			unsure = true
		case h.Questions != nil:
			r.Questions = append(r.Questions, h.Questions...)
		default:
			r.Waiting = append(r.Waiting, h.Item)
		}
	}
	return unsure
}

// unit is one piece of work and the sessions on it.
type unit struct {
	// name stands in for a title none of the sessions has.
	title, name string
	points      []store.StepPoint
	records     []store.StepRecord
	// done is a unit every session of which is marked done.
	done bool
	// unplaced is a unit none of whose sessions read here has a known program.
	unplaced bool
	// others are the sessions that could have opened the points' run beside the
	// one they are read by.
	others []string
	// state is the unit's, and at that of the sessions the points can be from.
	state, at proc.State
	sessions  []string
}

const unnamed = "A piece of work"

// speaker puts a record's text into a line.
type speaker struct {
	// names are the sessions' own, which no line carries.
	names []string
}

// units groups the workers of one unit: those a repository's unit or scope is
// recorded for, and those that name neither in a worktree of theirs. The
// unit's title is its newest session's that has one, and its step that of the
// newest session that has not ended and has one.
func (say speaker) units(host proc.Reader, key func(store.PanelWorker) string, workers []store.PanelWorker, titles map[string]string) []*unit {
	var out []*unit
	byKey := map[string]*unit{}
	states := map[string]proc.State{}
	for _, w := range workers {
		state := running(host, w.Worker)
		states[w.ID] = state
		u := byKey[key(w)]
		if u == nil {
			u = &unit{state: state, unplaced: true, done: true}
			byKey[key(w)] = u
			out = append(out, u)
		}
		u.sessions = append(u.sessions, w.ID)
		u.unplaced = u.unplaced && w.Unplaced
		u.done = u.done && w.Completed
		if t := say.plain(titles[w.ID], titleMax); t != "" {
			u.title = t
		}
		if u.name == "" || u.name == unnamed {
			u.name = say.named(w)
		}
		if state == proc.Exited {
			continue
		}
		if u.state != proc.Alive {
			u.state = state
		}
		if w.Points != nil {
			u.points, u.records, u.others, u.at = w.Points, w.Records, w.Others, state
		}
	}
	for _, u := range out {
		for _, id := range u.others {
			if !slices.Contains(u.sessions, id) {
				u.points = nil
			} else if states[id] != proc.Alive {
				u.at = proc.Unclear
			}
		}
		if u.title == "" {
			u.title = u.name
		}
		if u.unplaced {
			u.title += " (its program is unknown)"
		}
	}
	return out
}

// unitKeys gives what tells one unit's workers from another's. Those left out
// tell nothing of their own: they only keep a scope or a worktree shared.
func unitKeys(workers, left []store.PanelWorker) func(store.PanelWorker) string {
	of := func(w store.PanelWorker, name string) string {
		if m := taskName.FindStringSubmatch(name); m != nil {
			name = m[1] + ":" + m[2]
		}
		return "unit " + w.Repo + " " + name
	}
	scopes, worktrees := map[string]string{}, map[string]string{}
	key := func(w store.PanelWorker) string {
		switch {
		case w.Unit != "":
			return of(w, w.Unit)
		case w.Scope != "" && scopes[of(w, w.Scope)] != "":
			return scopes[of(w, w.Scope)]
		case w.Scope != "":
			return of(w, w.Scope)
		case w.Worktree != "" && worktrees[w.Worktree] != "":
			return worktrees[w.Worktree]
		case w.Worktree != "":
			return "worktree " + w.Worktree
		}
		return "session " + w.ID
	}
	// A scope or a worktree two units share tells neither.
	tells := func(units map[string]string, by, unit string, isLeft bool) {
		if had, seen := units[by]; (seen && had != unit) || (!seen && isLeft) {
			unit = ""
		}
		units[by] = unit
	}
	all := slices.Concat(workers, left)
	for i, w := range all {
		if w.Unit != "" && w.Scope != "" {
			tells(scopes, of(w, w.Scope), of(w, w.Unit), i >= len(workers))
		}
	}
	for i, w := range all {
		if w.Unit+w.Scope != "" && w.Worktree != "" {
			tells(worktrees, w.Worktree, key(w), i >= len(workers))
		}
	}
	return key
}

// running says whether a session's own process runs, unclear for one none is
// recorded for or whose registration is later than every one on record.
func running(host proc.Reader, w store.Worker) proc.State {
	state, own := proc.Unclear, false
	pid := (&sessions.Row{Death: w.Death}).PID()
	for _, p := range w.Processes {
		if p.Kind != store.ProcessSession {
			continue
		}
		own = own || p.PID == pid || (pid == 0 && !p.At.Before(w.Registered))
		if p.State == store.ProcessEnded {
			state = proc.Exited
			continue
		}
		if s := proc.Check(host, p.ID); s != proc.Exited {
			return s
		}
		state = proc.Exited
	}
	if !own {
		return proc.Unclear
	}
	return state
}

var (
	taskName   = regexp.MustCompile(`^([a-z0-9][a-z0-9-]*):(?:task-)?([0-9]+(?:[.-][0-9]+)*)$`)
	taskBranch = regexp.MustCompile(`^planwright/([a-z0-9][a-z0-9-]*)/task-[0-9]+(?:[.-][0-9]+)*$`)
	change     = regexp.MustCompile(`^(?:planwright/)?flight(?:[:/]|-[^:/]*$)`)
)

// named is a unit's title where none is recorded, read from the shapes its
// launcher gives its names and carrying none of them but a spec's.
func (say speaker) named(w store.PanelWorker) string {
	name := unnamed
	for _, s := range []string{w.Unit, w.Scope, w.Branch} {
		m := taskName.FindStringSubmatch(s)
		if m == nil {
			m = taskBranch.FindStringSubmatch(s)
		}
		// A spec can be called flight-something.
		if len(m) > 1 && m[1] != "flight" {
			name = "A task of the " + say.plain(m[1], titleMax) + " spec"
			break
		}
		if change.MatchString(s) {
			name = "A one-off change"
			break
		}
	}
	return name
}

// pointWords say each point a unit's run records, in the order it comes to
// them. The step machine's vocabulary has more.
var pointWords = []struct{ point, words string }{
	{"pre-implementation", "getting ready to start"},
	{"pre-ci", "checking before the full tests"},
	{"convergence", "reviewing the work"},
	{"pre-pr", "getting the pull request ready"},
	{"post-pr", "checking the open pull request"},
	{"pre-ready-flip", "checking before the pull request is marked ready"},
	{"pre-spec-ready-flip", "checking before the plan is marked ready"},
}

func wordsAt(point string) int {
	return slices.IndexFunc(pointWords, func(w struct{ point, words string }) bool { return w.point == point })
}

const doingUnknown = "what it is doing is unknown"

// doing says where the unit stands.
func (u *unit) doing() string {
	if u.state == proc.Exited {
		return "it has ended, and is not marked as done"
	}
	if len(u.points) == 0 {
		if u.done {
			return "marked as done, and " + doingUnknown
		}
		return doingUnknown
	}
	words := standing(u.points, u.records)
	if u.done {
		words = "marked as done, yet its last record says " + words
	}
	if u.at != proc.Alive {
		words += "; whether it still runs is unknown"
	}
	return words
}

// standing says where a run stands, from its newest point.
func standing(points []store.StepPoint, reports []store.StepRecord) string {
	p := newest(points)
	words := "working"
	if i := wordsAt(p.Point); i >= 0 {
		words = pointWords[i].words
	} else if p.State != "halted" && inState(p.Steps, "begun") == "" {
		return doingUnknown
	}
	switch p.State {
	case "completed":
		return "done " + words
	case "halted":
		return "stopped while " + words
	}
	if s := inState(p.Steps, "begun"); s != "" {
		return words + ", at the step " + s
	}
	if s := stopper(p, reports); s != "" {
		return "stopped while " + words + ", at the step " + s
	}
	if s := inState(p.Steps, "resolved"); s != "" {
		return words + ", next the step " + s
	}
	return words
}

// newest is the point a run is at. Points resolved by one call share its time,
// so among those it is the one with a step begun, else the first not completed,
// or the completed one before it while no step of it has moved.
func newest(points []store.StepPoint) store.StepPoint {
	last := points[len(points)-1].Resolved
	var same []store.StepPoint
	for _, p := range points {
		if !p.Resolved.Equal(last) {
			continue
		}
		if p.State == "resolved" && inState(p.Steps, "begun") != "" {
			return p
		}
		same = append(same, p)
	}
	slices.SortStableFunc(same, func(a, b store.StepPoint) int { return wordsAt(a.Point) - wordsAt(b.Point) })
	i := slices.IndexFunc(same, func(p store.StepPoint) bool { return p.State != "completed" })
	if i < 0 {
		return same[len(same)-1]
	}
	moved := slices.ContainsFunc(same[i].Steps, func(s store.StepState) bool { return s.State != "resolved" })
	if i > 0 && same[i].State == "resolved" && !moved {
		return same[i-1]
	}
	return same[i]
}

func inState(run []store.StepState, state string) string {
	return stepWhere(run, func(s store.StepState) bool { return s.State == state })
}

// stopper is the step whose end stops its point, "" for none: no later step of
// the point runs, though the point is not closed yet.
func stopper(p store.StepPoint, reports []store.StepRecord) string {
	return stepWhere(p.Steps, func(s store.StepState) bool {
		outcome := ""
		for _, r := range reports {
			if r.Point == p.Point && r.Step == s.Step {
				outcome = r.Outcome
			}
		}
		return s.State == "ended" && s.Posture == steps.PostureHalt && (outcome == steps.OutcomeHalted || outcome == steps.OutcomeFailed)
	})
}

func stepWhere(run []store.StepState, is func(store.StepState) bool) string {
	i := slices.IndexFunc(run, is)
	if i < 0 {
		return ""
	}
	// Masked as written and as shown: a credential can be told by its hyphens or
	// by the space after its first word.
	return redact.Text(strings.ReplaceAll(speaker{}.plain(run[i].Step, titleMax), "-", " "))
}

// from is the title of the unit a session works on, "" for none.
func from(session string, units []*unit) string {
	for _, u := range units {
		if slices.Contains(u.sessions, session) {
			return u.title
		}
	}
	return ""
}

// asker is who a question is from, "" for a session with no unit.
func asker(q store.PanelQuestion, units []*unit) string {
	if q.Ended {
		return "a session that has ended"
	}
	return from(q.Session, units)
}

// question is one question's line. Its fixed start says that what follows is a
// question's words.
func (say speaker) question(text, who string) string {
	start := "A question for you"
	if who != "" {
		start += ", from " + who
	}
	if q := say.plain(text, askMax); q != "" {
		return start + ": " + q
	}
	return start + ", with no text that can be shown"
}

// waiting says what an item asks of the operator, one line for each question
// of a selector. Only a question's own text and a command's own description
// are shown: any other body is written for a session, and can name one.
func (say speaker) waiting(it store.Item, units []*unit) []string {
	who := from(it.Source, units)
	if who == "" {
		who = "a session"
	}
	switch it.Kind { //nolint:exhaustive // the other kinds never wait on the operator
	case store.KindQuestion:
		return []string{say.question(it.Body, from(it.Source, units))}
	case store.KindFailure:
		if title := from(it.Source, units); title != "" {
			return []string{"Something failed and needs a look: " + title}
		}
		return []string{"Something failed and needs a look"}
	case store.KindResult:
		if supervisor.CutShort(it.Body) {
			return []string{"Something stopped before it was done, and needs a look: " + who}
		}
		return []string{"A report for you to read, from " + who}
	case store.KindRequest:
		if id := say.plain(it.Refers, titleMax); id != "" {
			return []string{"A request is still open and needs a look: " + id}
		}
		return []string{"One or more requests are open past their time, and need a look"}
	case store.KindFollowUp:
		return []string{"A follow-up is due and needs a look"}
	case store.KindOutcome:
		return []string{"There is news of a request for you to see"}
	case store.KindThread:
		return []string{"A message about a request is there for you to read"}
	}
	return say.asks(it, who, units)
}

// asks says what a permission prompt is for, from the envelope it was raised
// with.
func (say speaker) asks(it store.Item, who string, units []*unit) []string {
	var p struct {
		Request struct {
			Tool  string `json:"tool_name"`
			Input struct {
				Description string `json:"description"`
				Questions   []struct {
					Question string `json:"question"`
				} `json:"questions"`
			} `json:"input"`
		} `json:"request"`
	}
	start := "Your yes is needed, for " + who
	if json.Unmarshal([]byte(it.Body), &p) != nil {
		return []string{start + " to go on"}
	}
	in := p.Request.Input
	switch p.Request.Tool {
	case "AskUserQuestion":
		if len(in.Questions) == 0 {
			return []string{say.question("", from(it.Source, units))}
		}
		var out []string
		for _, q := range in.Questions {
			out = append(out, say.question(q.Question, from(it.Source, units)))
		}
		return out
	case "Bash":
		if d := say.plain(in.Description, askMax); d != "" {
			return []string{start + " to run a command: " + d}
		}
		return []string{start + " to run a command"}
	case "Edit", "Write", "NotebookEdit":
		return []string{start + " to change a file"}
	}
	return []string{start + " to go on"}
}

var pullRef = regexp.MustCompile(`^(([A-Za-z0-9._-]{1,100}/[A-Za-z0-9._-]{1,100})#([1-9][0-9]{0,9}))(?:@[0-9a-f]{40})?$`)

// ready gives each pull request one line, its newest record's, and none when
// that one is closed. A record that
// does not name its pull request and the commit found ready proves nothing of
// what is there now, so its line says it is not known.
func (say speaker) ready(items []store.Item) []Line {
	var out []Line
	at := map[string]int{}
	for _, it := range items {
		closed := it.State == "answered"
		title := "a pull request"
		if !closed {
			title = cmp.Or(say.plain(it.Body, titleMax), title)
		}
		m := pullRef.FindStringSubmatch(it.Refers)
		lacks := ""
		if len(m) == 0 {
			lacks = "its record names no pull request"
		} else if redact.Text(m[1]) != m[1] {
			lacks = "its repository's name reads as a credential"
		}
		if lacks != "" {
			if closed {
				continue
			}
			out = append(out, Line{Kind: Unknown, Of: Ready, Text: "Whether this is ready to merge is not known, " + lacks + ": " + title})
			continue
		}
		title = fmt.Sprintf("%s (#%s in %s)", title, m[3], m[2])
		l := Line{Kind: Ready, Ref: m[1], Text: "Ready to merge: " + title}
		if m[0] == m[1] {
			l = Line{Kind: Unknown, Of: Ready, Text: "Whether this is ready to merge is not known, its record names no commit: " + title}
		}
		if closed {
			l = Line{}
		}
		// GitHub reads the name in any letter case.
		key := strings.ToLower(m[1])
		if i, seen := at[key]; seen {
			out[i] = l
			continue
		}
		at[key] = len(out)
		out = append(out, l)
	}
	return slices.DeleteFunc(out, func(l Line) bool { return l == Line{} })
}

// handles are the names that can be told from words: with a hyphen and a
// digit, or with two hyphens.
func handles(names []string) []string {
	var out []string
	for _, n := range names {
		if h := strings.Count(n, "-"); h > 1 || (h == 1 && strings.ContainsAny(n, "0123456789")) {
			out = append(out, n)
		}
	}
	// A name can begin another.
	slices.SortStableFunc(out, func(a, b string) int { return len(b) - len(a) })
	return out
}

// without replaces each session's name that stands as a word of its own.
func (say speaker) without(s string) string {
	inWord := func(b byte) bool {
		return b == '-' || b == '_' || '0' <= b && b <= '9' || 'a' <= b && b <= 'z' || 'A' <= b && b <= 'Z'
	}
	for _, n := range say.names {
		if !strings.Contains(s, n) {
			continue
		}
		var b strings.Builder
		done := 0
		for at := 0; ; {
			i := strings.Index(s[at:], n)
			if i < 0 {
				break
			}
			i += at
			at = i + len(n)
			if (i > 0 && inWord(s[i-1])) || (at < len(s) && inWord(s[at])) {
				continue
			}
			b.WriteString(s[done:i] + "a session")
			done = at
		}
		s = b.String() + s[done:]
	}
	return s
}

const (
	// blank are the characters that print as an empty cell or as nothing.
	blank = "\u2800\u3164\u115f\u1160\uffa0\U0001d159\U00013441\U00013442"
	// breaks are the characters that end a line.
	breaks = "\n\r\v\f\u0085\u2028\u2029"
)

// shown is the start of a record's text with only what shows: what does not
// print (control and direction characters, bytes that are no text, marks
// nothing shows for) is dropped, and white space of any kind is one space, or
// one line break if it holds one. Text cut short ends before the word the cut
// is in, which could be a credential no longer whole enough to be masked.
func shown(s string) (text string, cut bool) {
	var b strings.Builder
	var gap string
	marks := 0
	for _, r := range s {
		switch {
		case unicode.IsSpace(r) || strings.ContainsRune(blank, r):
			if strings.ContainsRune(breaks, r) {
				gap = "\n"
			} else if gap == "" {
				gap = " "
			}
			marks = 0
			continue
		case unicode.In(r, unicode.Variation_Selector, unicode.Other_Default_Ignorable_Code_Point),
			r == utf8.RuneError, !unicode.IsPrint(r):
			continue
		case !unicode.IsMark(r):
			marks = 0
		case marks == marksMax:
			continue
		default:
			marks++
		}
		if b.Len() >= cleanMax {
			text = b.String()
			if i := strings.LastIndexAny(text, " \n"); i > 0 {
				text = text[:i]
			}
			return text, true
		}
		if b.Len() > 0 {
			b.WriteString(gap)
		}
		gap = ""
		b.WriteRune(r)
	}
	return b.String(), false
}

// plain is a record's text as one line no longer than most characters. Text
// with nothing to see in it is "". Credentials are masked again, since dropping
// a character can join one the store saw in two parts: a key while its lines
// are apart, the rest on one line, and both before a session's name is
// replaced, which can part one.
func (say speaker) plain(s string, most int) string {
	s, cut := shown(s)
	if !strings.ContainsFunc(s, func(r rune) bool { return !unicode.IsSpace(r) && !unicode.IsMark(r) }) {
		return ""
	}
	s = redact.Text(strings.Join(strings.Fields(redact.Text(s)), " "))
	s = redact.Text(say.without(s))
	if rs := []rune(s); cut || len(rs) > most {
		return strings.TrimRight(string(rs[:min(len(rs), most-1)]), " ") + "…"
	}
	return s
}
