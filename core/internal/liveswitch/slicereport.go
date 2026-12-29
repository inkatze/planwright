package liveswitch

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// ToFill marks a field of the slice report the store's records do not hold.
const ToFill = "TO FILL"

// liveSince opens the report's line saying which turn it reports on.
const liveSince = "Live since: "

// The headings of the parts copied from the store.
const (
	trialHeading  = "## The switch and its trial"
	turnsHeading  = "## Turns"
	judgedHeading = "## What it judged"
	deniedHeading = "## What it did not allow"
)

// The headings of the parts a person fills, and what the form prints in the last.
const (
	measuresHeading = "## The measures"
	raisedHeading   = "## Raised to the operator"
	raisedAsk       = "Each measure that did not move, with the Awaiting-input entry written on each go-live task"
)

// measuresForm is what the form prints between the measures' heading and rows.
const measuresForm = "Each is taken as docs/core-rewrite/baseline.md says, over a window as long as the baseline's\n" +
	"that starts after the switch turned on. A source that was not read is \"not taken\", never zero.\n\n" +
	"| Measure | Baseline | While live | Moved: better, worse or no |\n| --- | --- | --- | --- |"

func raisedOn(goLive string) string {
	return "whose Dependencies line names Task " + goLive + `, or "none":`
}

// refusalsShown bounds the reasons a slice report lists, so a trial of many
// calls still prints a form a person can read.
const refusalsShown = 100

// measures are what every slice reports against the baseline.
var measures = []string{"Prompts per unit", "Prompt wait", "Mission-control turns per day", "Review time",
	"CI rounds per pull request", "Handovers per day"}

// SliceReport is the slice's report as the store's records fill it: where the
// switch and its trial stand, each logged turn of the switch, and what the
// slice judged between them. What the store does not hold is marked ToFill. It
// changes nothing.
func (m *Mechanism) SliceReport(ctx context.Context, slice, executable string, at time.Time) (string, error) {
	s, err := m.slice(slice)
	if err != nil {
		return "", err
	}
	stands, err := m.Report(ctx, slice)
	if err != nil {
		return "", err
	}
	logged, err := m.st.DecisionsOf(ctx, slice)
	if err != nil {
		return "", err
	}
	state, err := m.st.ReadSwitch(ctx, slice)
	if err != nil {
		return "", err
	}
	var b strings.Builder
	fmt.Fprintf(&b, "%s\n\nGo-live task: %s\nExecutable: %s\nPrinted: %s\n%s\n",
		heading(slice), s.GoLive, plain(executable), at.UTC().Format(time.RFC3339), sinceLine(s, state.State, logged))
	b.WriteString("\n" + trialHeading + "\n\n")
	for l := range strings.Lines(stands) {
		b.WriteString("    " + l)
	}
	b.WriteString("\n" + turnsHeading + "\n\n0. Before the first turn the log holds\n")
	n := 0
	for _, e := range logged {
		// An entry about one input the trial counted is no change of the switch
		// or its trial: only those carry a state of the switch.
		if e.Tier != Tier || !slices.Contains([]string{store.SwitchOff, store.SwitchProgram, store.SwitchOn}, e.Outcome) {
			continue
		}
		if turned(slice, e) {
			n++
			fmt.Fprintf(&b, "%d. %s: %s\n", n, plain(e.At), plain(e.Reason))
			continue
		}
		fmt.Fprintf(&b, "   - %s: %s\n", plain(e.At), plain(e.Reason))
	}
	judgements(&b, slice, logged)
	b.WriteString("\n" + measuresHeading + "\n\n" + measuresForm + "\n")
	for _, name := range measures {
		fmt.Fprintf(&b, "| %s | %s | %s | %s |\n", name, ToFill, ToFill, ToFill)
	}
	fmt.Fprintf(&b, "\n%s\n\n%s\n%s\n\n%s\n", raisedHeading, raisedAsk, raisedOn(s.GoLive), ToFill)
	return b.String(), nil
}

func heading(slice string) string { return "# Slice report: " + slice }

// turned reports whether the entry logs the slice's switch turning on or off,
// which written spells, rather than its trial restarting or a report recorded.
func turned(slice string, e store.DecisionEntry) bool {
	return e.Tier == Tier && strings.HasPrefix(e.Reason, turnText(slice, e.Outcome))
}

func turnText(slice, to string) string { return "live switch " + slice + " turned " + to }

// sinceLine says since when the switch has been on, by the last turn logged.
func sinceLine(s Slice, state string, logged []store.DecisionEntry) string {
	if state == store.SwitchOff || s.Hold != "" {
		return liveSince + "not live"
	}
	scope := "everywhere"
	if state == store.SwitchProgram {
		scope = "for program " + s.Program + " only"
	}
	at := "a turn the log no longer holds"
	for _, e := range slices.Backward(logged) {
		if turned(s.Name, e) {
			at = plain(e.At)
			break
		}
	}
	return liveSince + at + ", " + scope
}

// entryGroup keys the slice's own entries that a report counts together: turn
// is how many turns of its switch were logged before them.
type entryGroup struct {
	turn                 int
	event, kind, program string
}

type refusal struct {
	turn                   int
	event, outcome, reason string
}

// span is how often a refusal was logged, and when first and last.
type span struct {
	times       int
	first, last string
}

// judgements writes what the slice's own entries logged between the turns, and
// why it did not allow what it did not.
func judgements(b *strings.Builder, slice string, logged []store.DecisionEntry) {
	turn := 0
	counted := map[entryGroup]map[string]int{}
	refused := map[refusal]*span{}
	for _, e := range logged {
		if e.Tier == Tier {
			if turned(slice, e) {
				turn++
			}
			continue
		}
		k := entryGroup{turn, e.Event, e.Kind, e.Program}
		if counted[k] == nil {
			counted[k] = map[string]int{}
		}
		counted[k][e.Outcome]++
		if e.Outcome == "allow" {
			continue
		}
		r := refusal{turn, e.Event, e.Outcome, e.Reason}
		if refused[r] == nil {
			refused[r] = &span{first: e.At}
		}
		refused[r].times++
		refused[r].last = e.At
	}
	b.WriteString("\n" + judgedHeading + "\n\nThe judgements the decision log still holds under the slice's name, by the number of the turn they follow.\n\n")
	if len(counted) == 0 {
		b.WriteString("The log holds no judgement under its name. What its trial set apart is counted with the windows above.\n")
		return
	}
	b.WriteString("| After turn | Event | Session type | Program | Allow | Deny | Ask |\n| --- | --- | --- | --- | --- | --- | --- |\n")
	for _, k := range slices.SortedFunc(maps.Keys(counted), func(x, y entryGroup) int {
		return cmp.Or(cmp.Compare(x.turn, y.turn), cmp.Compare(x.event, y.event), cmp.Compare(x.kind, y.kind), cmp.Compare(x.program, y.program))
	}) {
		n := counted[k]
		fmt.Fprintf(b, "| %d | %s | %s | %s | %d | %d | %d |\n", k.turn, cell(k.event), cell(orNone(k.kind)), cell(orNone(k.program)),
			n["allow"], n["deny"], n["ask"])
	}
	if len(refused) == 0 {
		return
	}
	b.WriteString("\n" + deniedHeading + "\n\n| After turn | Event | Outcome | Times | First | Last | Reason |\n" +
		"| --- | --- | --- | --- | --- | --- | --- |\n")
	keys := slices.SortedFunc(maps.Keys(refused), func(x, y refusal) int {
		return cmp.Or(cmp.Compare(refused[y].times, refused[x].times), cmp.Compare(x.turn, y.turn), cmp.Compare(x.event, y.event),
			cmp.Compare(x.outcome, y.outcome), cmp.Compare(x.reason, y.reason))
	})
	rest := 0
	for i, k := range keys {
		n := refused[k]
		if i >= refusalsShown {
			rest += n.times
			continue
		}
		fmt.Fprintf(b, "| %d | %s | %s | %d | %s | %s | %s |\n", k.turn, cell(k.event), cell(k.outcome), n.times, cell(n.first), cell(n.last), cell(k.reason))
	}
	if rest > 0 {
		fmt.Fprintf(b, "\nNot listed: %d entries, with %d further reasons.\n", rest, len(keys)-refusalsShown)
	}
}

// cell is s as one table cell.
func cell(s string) string { return strings.ReplaceAll(plain(s), "|", `\|`) }

// RecordSliceReport records form, a filled SliceReport of the slice's present
// go-live, by its digest, which it returns. It refuses a form with a field
// left to fill or a measure or its last part gone, one of another slice, and
// one printed before the switch last turned.
func (m *Mechanism) RecordSliceReport(ctx context.Context, slice, form string) (string, error) {
	s, err := m.slice(slice)
	if err != nil {
		return "", err
	}
	sw, err := m.st.ReadSwitch(ctx, slice)
	if err != nil {
		return "", err
	}
	if sw.State == store.SwitchOff || s.Hold != "" {
		return "", s.notLive()
	}
	logged, err := m.st.DecisionsOf(ctx, slice)
	if err != nil {
		return "", err
	}
	var lines []string
	// An editor may set a byte order mark first and leave a space at an end.
	for l := range strings.Lines(strings.TrimPrefix(form, "\ufeff")) {
		lines = append(lines, strings.TrimRight(l, " \t\r\n"))
	}
	since := sinceLine(s, sw.State, logged)
	switch {
	case len(lines) == 0 || lines[0] != heading(slice):
		return "", fmt.Errorf("liveswitch: the report does not start %q", heading(slice))
	case !slices.Contains(lines, since):
		return "", fmt.Errorf("liveswitch: the report does not say %q, the switch's present turn as the log holds it: print the form again", since)
	case unfilled(lines):
		return "", errors.New("liveswitch: the report still has a field marked " + ToFill)
	case !raised(lines, s.GoLive):
		return "", fmt.Errorf("liveswitch: the report says nothing under %q", raisedHeading)
	}
	for _, name := range measures {
		if !slices.ContainsFunc(lines, func(l string) bool { return measured(l, name) }) {
			return "", fmt.Errorf("liveswitch: the report does not fill the row of %q", name)
		}
	}
	sum := sha256.Sum256([]byte(form))
	digest := "sha256:" + hex.EncodeToString(sum[:])
	return digest, m.RecordReport(ctx, slice, digest)
}

// unfilled reports whether the report still holds the mark outside the parts
// copied from the store, whose reasons may quote it. The parts can stand in any
// order: a measure's row, and a line that is the mark alone, count wherever they
// stand.
func unfilled(lines []string) bool {
	copied := true
	for _, l := range lines {
		if strings.HasPrefix(l, "## ") {
			copied = slices.Contains([]string{trialHeading, turnsHeading, judgedHeading, deniedHeading}, l)
		} else if measuresRow(l) {
			copied = false
		}
		if isMark(l) || !copied && marked(l) {
			return true
		}
	}
	return false
}

// marked reports whether a line holds the mark, a cell of its own in any case.
func marked(line string) bool {
	return strings.Contains(line, ToFill) || slices.ContainsFunc(cells(line), isMark)
}

func isMark(s string) bool { return strings.EqualFold(strings.Trim(s, "*_`>-.:()[] "), ToFill) }

// cells splits a line at the bars of a table, each cell trimmed.
func cells(line string) []string {
	out := strings.Split(strings.ReplaceAll(line, `\|`, " / "), "|")
	for i, c := range out {
		out[i] = strings.TrimSpace(c)
	}
	return out
}

// measuresRow reports whether line is a measure's row, filled or not. A row
// opens with its bar: a line with words before one is text that holds a bar.
func measuresRow(line string) bool {
	c := cells(line)
	return len(c) > 1 && c[0] == "" && slices.Contains(measures, c[1])
}

// measured reports whether line is the measure's row with every cell filled.
func measured(line, name string) bool {
	c := cells(line)
	return measuresRow(line) && len(c) >= 5 && c[1] == name && !slices.Contains(c[2:5], "")
}

// raised reports whether the report says anything of its own on what it raised
// to the operator. The words the form prints there, and the measures' own text
// and rows, are no answer.
func raised(lines []string, goLive string) bool {
	at := slices.Index(lines, raisedHeading)
	if at < 0 {
		return false
	}
	printed := append(strings.Split(measuresForm, "\n"), raisedAsk, raisedOn(goLive))
	for _, l := range lines[at+1:] {
		if strings.HasPrefix(l, "## ") {
			return false
		}
		if l != "" && !slices.Contains(printed, l) && !measuresRow(l) {
			return true
		}
	}
	return false
}

func (s Slice) notLive() error {
	return fmt.Errorf("liveswitch: slice %s is not live, so it has no slice report to record", s.Name)
}
