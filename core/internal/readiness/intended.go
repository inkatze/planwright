package readiness

import (
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

// Comparison is a judged call whose results differ, as an intended difference
// is matched on it.
type Comparison struct {
	// Differs is the first compared field the results differ on.
	Differs string
	Kind    Kind
	// Moved is Judge.Moved, and Since the same range as the core judged it.
	Moved, Since string
	// Parked is Verdict.Parked.
	Parked int
}

// intended are the computation's intended differences, matched on a
// Comparison.
var intended = []liveswitch.Intended{
	{
		// The shell fails a flight for any commit after its reviewed head. The
		// computation is the same for every unit kind, so a park leaves a
		// flight's review standing as it does a spec task's. Both sides must
		// judge the same review and head: a shell that judged others fails for
		// more than the park.
		Name: "flight-park", Requirement: "REQ-C1.6",
		Excuses: func(input any) bool {
			c, ok := input.(Comparison)
			return ok && c.Differs == "cadence" && c.Moved == c.Since && c.Parked > 0 &&
				(c.Kind == Flight || c.Kind == MissionControl)
		},
		Excused: []any{parkCase(Flight, 1, "a..b"), parkCase(MissionControl, 2, "a..c")},
		NearMiss: []any{
			// The same flight, which the shell fails for another reason too.
			parkCase(Flight, 1, ""),
			// And one whose review, or whose head, the shell judged is another.
			parkCase(Flight, 1, "0..b"),
			parkCase(Flight, 1, "a..c"),
			parkCase(Flight, 0, "a..a"),
			parkCase(SpecTask, 1, "a..b"),
			parkCase(Other, 1, "a..b"),
		},
	},
}

// parkCase is a unit that converged on the commit a and then took parks
// commits touching its ledger's Awaiting-input section alone, put through the
// computation beside a shell that fails its cadence, for the range moved alone
// when it names one.
func parkCase(kind Kind, parks int, moved string) Comparison {
	in := Input{Kind: kind, Parks: map[string]bool{}, Config: Config{SpecRoot: "specs"}, State: forge.State{Open: true, Whole: true}}
	if kind == SpecTask {
		in.State.Head = "planwright/x/task-1"
	}
	for i := range parks + 1 {
		sha := string(rune('a' + i))
		in.State.HeadSHA = sha
		in.State.Commits = append(in.State.Commits, forge.CommitState{SHA: sha, PathsRead: true, Paths: []string{"specs/x/tasks.md"}})
		in.Parks[sha] = true
	}
	in.Runs = []store.StepRun{{Run: "000001", Records: []store.StepRecord{
		{Seq: 1, Point: "convergence", Body: []byte("type\tcompletion\nhead\ta\n")},
	}}}
	v := Compute(in)
	return Comparison{Differs: v.Differs(map[string]bool{"cadence": false}), Kind: v.Kind, Moved: moved, Since: v.Reviewed + ".." + v.Head, Parked: v.Parked}
}
