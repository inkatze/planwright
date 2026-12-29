package ledger

import (
	"cmp"
	"context"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

// Briefs writes handover briefs from the store alone.
type Briefs struct {
	Store *store.Store
	Clock clock.Clock
}

// Succession is who hands a program to whom, each "" where not known.
type Succession struct {
	Program, Predecessor, Successor string
}

// nothing stands under a heading with no record.
const nothing = "none"

// ProgramSubject names a program's briefs in the store.
func ProgramSubject(program string) string { return "program:" + program }

// Program is the brief of a program's next mission control.
func (b *Briefs) Program(ctx context.Context, to Succession) (string, error) {
	w := &writer{ctx: ctx, b: b, program: to.Program}
	w.head("# Handover brief for program " + to.Program)
	w.succession(to)
	rules, err := b.Store.RulesInForce(ctx, to.Program)
	w.section("Rules in force", err, each(rules, func(r store.Rule) string { return w.rule(r) }))
	units, err := b.Store.OpenUnits(ctx, to.Program)
	w.section("Open units", err, each(units, unitLine))
	open, err := b.Store.OpenRequests(ctx, to.Program)
	w.section("Open requests", err, each(open, func(r store.OpenRequest) string { return w.noted(requestLine(r), r.Words) }))
	w.words(strings.Join(each(open, func(r store.OpenRequest) string { return r.ID }), " "))
	promised, err := b.Store.Commitments(ctx, to.Program)
	w.section("Open commitments", err, each(promised, func(c store.Commitment) string { return w.noted(datedLine(c), c.Text) }))
	follows, err := b.Store.FollowUps(ctx, to.Program)
	w.section("Open follow-ups", err, each(follows, func(f store.WorkProduct) string { return w.noted(FollowUp(f), f.Text) }))
	duties, err := b.Store.Duties(ctx, to.Program)
	w.section("Open duties", err, each(duties, func(c store.Commitment) string { return w.noted(datedLine(c), c.Text) }))
	live, err := b.Store.LiveSessions(ctx, to.Program)
	w.section("Live sessions", err, each(live, sessionLine))
	unread, err := b.Store.UnreadFor(ctx, to.Program)
	w.section("Unread inbox", err, each(unread, func(it store.Item) string { return w.item(it) }))
	return w.out.String(), w.err
}

// Worker is the brief of the worker launched after another's wait, with the
// items it gives.
func (b *Briefs) Worker(ctx context.Context, wait store.Wait) (string, []string, error) {
	row, err := b.Store.Worker(ctx, wait.Session)
	if err == nil && row == nil {
		err = fmt.Errorf("ledger: %q has no row to brief from", wait.Session)
	}
	if err != nil {
		return "", nil, err
	}
	w := &writer{ctx: ctx, b: b, program: row.Program}
	w.head("# Handover brief for " + cmp.Or(row.Unit, "session "+wait.Session))
	fmt.Fprintf(&w.out, "You go on from session %s, which ended to wait: %s\nIts wait is over: %s.\n", wait.Session, wait.Reason, wait.Over)
	w.section("The work", nil, workLines(row))
	open, err := b.Store.OpenRequests(ctx, row.Program)
	open = slices.DeleteFunc(open, func(r store.OpenRequest) bool { return r.Owner != store.SessionOwner(wait.Session) })
	w.section("Open requests", err, each(open, func(r store.OpenRequest) string { return w.noted(requestLine(r), r.Words) }))
	served, err := b.Store.Serves(ctx, wait.Session)
	w.keep(err)
	w.words(strings.Join(append(each(open, func(r store.OpenRequest) string { return r.ID }), served), " "))
	steps, err := b.Store.StepRecords(ctx, row.Worktree, row.Branch)
	w.section("Step records", err, each(steps, func(r store.StepRecord) string { return r.Point + "/" + r.Step + ": " + r.Outcome }))
	unread, err := b.Store.UnreadOf(ctx, wait.Session)
	w.section("Unread inbox", err, each(unread, func(it store.Item) string { return w.item(it) }))
	return w.out.String(), each(unread, func(it store.Item) string { return it.ID }), w.err
}

// writer writes a brief and keeps the first failure, after which it writes
// nothing more that counts.
type writer struct {
	ctx     context.Context
	b       *Briefs
	program string
	out     strings.Builder
	others  []string
	err     error
}

func (w *writer) keep(err error) { w.err = cmp.Or(w.err, err) }

// generated starts the one line of a brief that says when it was made.
const generated = "Generated from the store at "

func (w *writer) head(title string) {
	programs, err := w.b.Store.RulePrograms(w.ctx)
	w.keep(err)
	w.others = slices.DeleteFunc(programs, func(p string) bool { return p == w.program })
	fmt.Fprintf(&w.out, "%s\n\n%s%s.\n", title, generated, w.b.Clock.Now().UTC().Format(time.RFC3339))
}

func (w *writer) succession(to Succession) {
	if to.Successor == "" {
		return
	}
	fmt.Fprintf(&w.out, `
You are %s, the successor for program %s (predecessor %s). Load the rules and
read this brief, then acknowledge each open request and commitment below once
you have it:

    planwright handover ack --program %s request:<id> commitment:<id> ...

The take is refused over one neither acknowledged nor waived by the operator.
Then run `+"`mc-handover.sh verify`"+` and, on a pass, `+"`mc-handover.sh take`"+`, each with
`+"`--program %s --session %s`"+` (`+"`mc-handover.sh --help`"+` for the rest).

planwright's defaults win over the predecessor's habits: run
`+"`mc-config.sh doctor --program %s`"+`, and each finding no operator choice
settles becomes an operator item.
`, to.Successor, to.Program, cmp.Or(to.Predecessor, nothing), to.Program, to.Program, to.Successor, to.Program)
}

func (w *writer) section(head string, err error, lines []string) {
	w.keep(err)
	fmt.Fprintf(&w.out, "\n## %s\n\n", head)
	if len(lines) == 0 {
		lines = []string{nothing}
	} else {
		lines = each(lines, func(l string) string { return "- " + l })
	}
	w.out.WriteString(strings.Join(lines, "\n") + "\n")
}

// words sets in the words of each request a text names.
func (w *writer) words(names string) {
	set, err := w.b.Store.NamedWords(w.ctx, w.program, names)
	w.keep(err)
	if set != "" {
		w.out.WriteString("\n" + strings.TrimLeft(set, "\n") + "\n")
	}
}

func (w *writer) rule(r store.Rule) string {
	var marks, lacks []string
	switch {
	case r.Past(w.b.Clock.Now()):
		marks = append(marks, "past its review date, "+r.Review)
	case r.Review != "":
		marks = append(marks, "review by "+r.Review)
	case r.Standing:
		marks = append(marks, "standing")
	default:
		lacks = append(lacks, "its mark")
	}
	if r.Declares == "" {
		lacks = append(lacks, "what it replaces")
	}
	if len(lacks) > 0 {
		marks = append(marks, "undeclared: "+strings.Join(lacks, ", "))
	}
	return w.noted(fmt.Sprintf("%s (%s): %s", r.ID, strings.Join(marks, "; "), oneLine(r.Text)), r.Text)
}

func (w *writer) item(it store.Item) string {
	return w.noted(fmt.Sprintf("%s, a %s from %s, %s", it.ID, it.Kind, it.Source, it.At.UTC().Format(time.RFC3339)), it.Body) +
		"\n  > " + strings.ReplaceAll(it.Body, "\n", "\n  > ")
}

var ruleName = regexp.MustCompile(`\br-[0-9]+\b`)

// noted is a record's line with a note for each withdrawn rule its text names:
// one of the program's own, or of another program the text names.
func (w *writer) noted(line, text string) string {
	var notes []string
	for _, at := range ruleName.FindAllStringIndex(text, -1) {
		id := text[at[0]:at[1]]
		for _, program := range w.meant(text, text[:at[0]]) {
			by, err := w.b.Store.Withdrawal(w.ctx, program, id)
			w.keep(err)
			if by == nil {
				continue
			}
			name := id
			if program != w.program {
				name = program + " " + id
			}
			if note := fmt.Sprintf("[%s was withdrawn by %s on %s]", name, by.ID, by.Day); !slices.Contains(notes, note) {
				notes = append(notes, note)
			}
		}
	}
	return strings.Join(append([]string{line}, notes...), " ")
}

// meant are the programs whose rule an id can be: the other program named
// right before it, or else this one and each other program the text names.
func (w *writer) meant(text, before string) []string {
	programs := []string{w.program}
	for _, p := range w.others {
		name := `\b` + regexp.QuoteMeta(p)
		if regexp.MustCompile(name + `(?:['’]s)?(?:\s+rules?)?\s+$`).MatchString(before) {
			return []string{p}
		}
		if regexp.MustCompile(name + `\b`).MatchString(text) {
			programs = append(programs, p)
		}
	}
	return programs
}

func requestLine(r store.OpenRequest) string {
	who := "the operator"
	if r.Kind == store.FromSession {
		who = "session " + r.Sender
	}
	line := fmt.Sprintf("%s, from %s in %s, %s, work: %s", r.ID, who, r.Session, r.At.UTC().Format(time.RFC3339), r.Work)
	if r.Thread != "" {
		line += ", part of " + r.Thread
	}
	if !r.Due.IsZero() {
		line += ", due " + r.Due.UTC().Format(time.RFC3339)
	}
	return line
}

func datedLine(c store.Commitment) string {
	line := c.ID
	if !c.Due.IsZero() {
		line += ", due " + c.Due.Format(time.RFC3339)
	}
	if c.Request != "" {
		line += ", for " + c.Request
	}
	return line + ": " + oneLine(c.Text)
}

func unitLine(w store.Worker) string {
	line := w.Unit + ": "
	if w.Branch != "" {
		line += "branch " + w.Branch + ", "
	}
	if w.PR != "" {
		line += "pull request " + w.PR + ", "
	}
	return line + "session " + w.ID + " (" + w.State + ")"
}

func sessionLine(w store.Worker) string {
	line := w.ID + ", " + w.Type
	if w.Name != "" {
		line = w.Name + " (" + w.ID + "), " + w.Type
	}
	switch {
	case w.OwnerRole != "":
		line += ", owned by the mission control of " + w.OwnerRole
	case w.Owner != "":
		line += ", owned by " + w.Owner
	default:
		line += ", with no owner"
	}
	if w.Unit != "" {
		line += ", on " + w.Unit
	}
	return line
}

func workLines(w *store.Worker) []string {
	var out []string
	for _, f := range [][2]string{{"unit", w.Unit}, {"worktree", w.Worktree}, {"branch", w.Branch}, {"repository", w.Repo}, {"pull request", w.PR}} {
		if f[1] != "" {
			out = append(out, f[0]+": "+f[1])
		}
	}
	return out
}

func oneLine(text string) string { return strings.Join(strings.Fields(text), " ") }

func each[T any](in []T, f func(T) string) []string {
	out := make([]string, len(in))
	for i, v := range in {
		out[i] = f(v)
	}
	return out
}

// Diff is what changed between two briefs, line by line under each heading:
// gone with a minus, new with a plus. When each was made is no change.
func Diff(was, now string) string {
	old, order := parted(was)
	cur, heads := parted(now)
	for _, h := range order {
		if !slices.Contains(heads, h) {
			heads = append(heads, h)
		}
	}
	var out strings.Builder
	for _, h := range heads {
		var lines []string
		for _, l := range old[h] {
			if !slices.Contains(cur[h], l) {
				lines = append(lines, "- "+l)
			}
		}
		for _, l := range cur[h] {
			if !slices.Contains(old[h], l) {
				lines = append(lines, "+ "+l)
			}
		}
		if len(lines) > 0 {
			out.WriteString(cmp.Or(h, "# The opening") + "\n" + strings.Join(lines, "\n") + "\n")
		}
	}
	return out.String()
}

func parted(text string) (map[string][]string, []string) {
	in, heads, head := map[string][]string{}, []string{""}, ""
	for l := range strings.SplitSeq(text, "\n") {
		switch {
		case strings.HasPrefix(l, "## "):
			head = l
			heads = append(heads, l)
		case l != "" && !strings.HasPrefix(l, generated):
			in[head] = append(in[head], l)
		}
	}
	return in, heads
}
