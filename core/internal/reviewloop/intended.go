package reviewloop

import (
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// lateWithin is the longest first pass a review recorded after it was done
// takes: those stored so far ended within a second, real ones took over 25.
const lateWithin = 5 * time.Second

// intended are the rule's intended differences, matched on a Comparison.
var intended = []liveswitch.Intended{
	{
		// A narrowed review does not look at every file, so a fix outside those
		// it would have looked at is the price of narrowing.
		Name: "scope", Requirement: "REQ-G1.1",
		Excuses: matching(func(c Comparison) bool { return c.Differs == FieldScope }),
		Excused: []any{wideCase("h2")},
		// The same fix in a loop that also ends on another head.
		NearMiss: []any{wideCase("h3")},
	},
	{
		// The budget runs from the loop's start, which says nothing of a review
		// done before its first pass was recorded.
		Name: "late-record", Requirement: "REQ-G1.2",
		Excuses: matching(func(c Comparison) bool { return c.Differs == FieldEndHead && c.recordedLate() }),
		Excused: []any{lateCase(func(*Loop) {})},
		NearMiss: []any{
			lateCase(func(l *Loop) {
				first := &l.Passes[0]
				first.Began = l.Started.Add(caseConfig.Budget)
				first.Ended = first.Began.Add(time.Second)
			}),
			lateCase(func(l *Loop) { l.StartHead = l.Passes[0].StartHead }),
			lateCase(func(l *Loop) { l.StartHead = "" }),
			lateCase(func(l *Loop) { l.Passes[0].EndHead = "h2" }),
			lateCase(func(l *Loop) { l.Passes[0].Tree = Tree{Uncommitted: []string{"a.go"}} }),
			lateCase(func(l *Loop) { l.Passes[0].Ended = l.Passes[0].Began.Add(lateWithin + time.Second) }),
		},
	},
}

func matching(excuses func(Comparison) bool) func(any) bool {
	return func(input any) bool {
		c, ok := input.(Comparison)
		return ok && excuses(c)
	}
}

// recordedLate reports whether the loop's first pass has every sign of a
// review recorded after it was done: begun past the budget, on a head that had
// moved since the loop started, changing nothing, and over at once.
func (c Comparison) recordedLate() bool {
	first := c.Loop.Passes[0]
	took := first.Ended.Sub(first.Began)
	return first.Began.Sub(c.Loop.Started) > c.Config.Budget &&
		c.Loop.StartHead != "" && c.Loop.StartHead != first.StartHead &&
		first.still() && first.Clean &&
		took >= 0 && took <= lateWithin
}

// Detail names each fix that lay outside the narrowed review, its files
// quoted, for a comparison that differs on them alone.
func (c Comparison) Detail() string {
	if c.Differs != FieldScope {
		return ""
	}
	var passes []string
	for _, f := range c.Outside {
		var names []string
		for _, name := range f.Files {
			names = append(names, strconv.Quote(name))
		}
		passes = append(passes, "pass "+strconv.Itoa(f.Pass)+": "+strings.Join(names, ", "))
	}
	return strings.Join(passes, "; ")
}

// The listed cases are finished loops put through the comparison itself.
var (
	caseStart  = time.Date(2026, 1, 5, 9, 0, 0, 0, time.UTC)
	caseConfig = Config{Cap: 10, Budget: time.Hour}
)

func compared(l Loop) Comparison {
	c, _ := Shadow(l, caseConfig)
	return c
}

func casePass(from, to string, began, took time.Duration, changed ...string) Pass {
	at := caseStart.Add(began)
	return Pass{StartHead: from, EndHead: to, Began: at, Ended: at.Add(took),
		Files: []string{"a.go", "b.go"}, New: len(changed), Changed: changed, Clean: true}
}

// wideCase is a loop whose second pass fixed a file its first did not change,
// its fourth, after one that applied nothing, ending on the head given.
func wideCase(end string) Comparison {
	return compared(Loop{Base: "b", StartHead: "h0", Started: caseStart, Outcome: OutcomeConverged, Passes: []Pass{
		casePass("h0", "h1", 0, time.Minute, "a.go"),
		casePass("h1", "h2", 2*time.Minute, time.Minute, "b.go"),
		casePass("h2", "h2", 4*time.Minute, time.Minute),
		casePass("h2", end, 6*time.Minute, time.Minute),
	}})
}

// lateCase is a loop begun on h0 whose first pass was recorded late on h1 and
// whose second applied a fix, once change has altered it.
func lateCase(change func(*Loop)) Comparison {
	late := caseConfig.Budget + time.Minute
	l := Loop{Base: "b", StartHead: "h0", Started: caseStart, Outcome: OutcomeConverged, Passes: []Pass{
		casePass("h1", "h1", late, time.Second),
		casePass("h1", "h3", late+time.Minute, time.Minute, "a.go"),
	}}
	change(&l)
	return compared(l)
}
