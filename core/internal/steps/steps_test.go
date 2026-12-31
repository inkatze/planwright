package steps

import (
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

const head = "1111111111111111111111111111111111111111"

func at(seconds int) time.Time { return epoch.Add(time.Duration(seconds) * time.Second) }

func run() *store.StepRun {
	return &store.StepRun{Worktree: "/w", Run: "000001", Origin: store.StepLive}
}

// resolved is a run whose point holds rows, delivered at the epoch.
func resolved(t *testing.T, point string, rows ...Row) *store.StepRun {
	t.Helper()
	r := run()
	if err := ResolvePoint(r, point, rows, epoch); err != nil {
		t.Fatal(err)
	}
	return r
}

// pass runs one whole pass of a step, a second apart from the last.
func pass(t *testing.T, r *store.StepRun, point, step, outcome string, from int) {
	t.Helper()
	if err := BeginStep(r, point, step, "", at(from), head); err != nil {
		t.Fatalf("begin %s: %v", step, err)
	}
	if _, err := EndStep(r, point, step, outcome, at(from+1)); err != nil {
		t.Fatalf("end %s: %v", step, err)
	}
}

func refused(t *testing.T, err error, why string) {
	t.Helper()
	if !errors.Is(err, ErrRefused) && !errors.Is(err, ErrUndefined) {
		t.Fatalf("%s: got %v, want a refusal", why, err)
	}
}

// REQ-C1.1: every defined move is taken, and every other is refused.
func TestTheMachineTakesItsDefinedMovesAndNoOther(t *testing.T) {
	type move struct {
		entity Entity
		from   string
		verb   Verb
	}
	defined := map[move]string{
		{Unit, None, Open}:          Opened,
		{Unit, Opened, Open}:        Opened,
		{Point, None, Resolve}:      Resolved,
		{Point, Resolved, Resolve}:  Resolved,
		{Point, Resolved, Complete}: Completed,
		{Point, Resolved, Halt}:     Halted,
		{Step, Resolved, Begin}:     Begun,
		{Step, Begun, End}:          Ended,
		{Step, Ended, Begin}:        Begun,
		{Step, Resolved, Skip}:      Skipped,
	}
	states := map[Entity][]string{
		Unit:  {None, Opened},
		Point: {None, Resolved, Completed, Halted},
		Step:  {None, Resolved, Begun, Ended, Skipped},
	}
	verbs := []Verb{Open, Resolve, Begin, End, Skip, Complete, Halt, "merge"}
	walked := 0
	for entity, froms := range states {
		for _, from := range append(froms, "unknown") {
			for _, verb := range verbs {
				got, err := Next(entity, from, verb)
				want, ok := defined[move{entity, from, verb}]
				switch {
				case ok && (err != nil || got != want):
					t.Errorf("%s %q %s: got %q, %v; want %q", entity, from, verb, got, err, want)
				case !ok && !errors.Is(err, ErrUndefined):
					t.Errorf("%s %q %s: got %q, %v; want it refused as undefined", entity, from, verb, got, err)
				case ok:
					walked++
				}
			}
		}
	}
	if walked != len(defined) {
		t.Errorf("walked %d defined moves, want %d", walked, len(defined))
	}
	if _, err := Next("session", None, Open); !errors.Is(err, ErrUndefined) {
		t.Errorf("an unknown entity: got %v, want it refused as undefined", err)
	}
}

// REQ-C1.3: a prompt- or skill-kind step is recordable only after its
// point's resolve, and only with times strictly after it.
func TestAPromptStepIsRecordableOnlyAfterItsDelivery(t *testing.T) {
	for _, kind := range []string{KindPrompt, KindSkill} {
		r := run()
		refused(t, BeginStep(r, "pre-pr", "review", "", at(5), head), kind+" before the point resolved")
		refused(t, SkipStep(r, "pre-pr", "review", at(5)), kind+" skipped before the point resolved")

		r = resolved(t, "pre-pr", Row{Step: "review", Kind: kind, Posture: PostureHalt})
		refused(t, BeginStep(r, "pre-pr", "review", "", epoch, head), kind+" at the instant of delivery")
		refused(t, BeginStep(r, "pre-pr", "review", "", at(-1), head), kind+" before the delivery")
		refused(t, SkipStep(r, "pre-pr", "review", epoch), kind+" skipped at the instant of delivery")
		if err := BeginStep(r, "pre-pr", "review", "", epoch.Add(time.Nanosecond), head); err != nil {
			t.Fatalf("%s after the delivery: %v", kind, err)
		}
		refused(t, BeginStep(r, "pre-pr", "other", "", at(9), head), kind+": a step the resolve did not return")
	}
}

func TestAStepRecordCarriesTheStampsOfItsOwnVerbs(t *testing.T) {
	r := resolved(t, "pre-pr", Row{Step: "review", Kind: KindSkill, Posture: PostureHalt})
	if err := BeginStep(r, "pre-pr", "review", "", at(10), head); err != nil {
		t.Fatal(err)
	}
	refused(t, func() error { _, err := EndStep(r, "pre-pr", "review", OutcomePassed, at(9)); return err }(), "an end before its begin")
	refused(t, func() error { _, err := EndStep(r, "pre-pr", "review", OutcomeSkipped, at(50)); return err }(), "an end that says skipped")
	refused(t, func() error { _, err := EndStep(r, "pre-pr", "review", "won", at(50)); return err }(), "an unknown outcome")
	got, err := EndStep(r, "pre-pr", "review", OutcomeApplied, at(50))
	if err != nil {
		t.Fatal(err)
	}
	if want := (Stamps{Start: at(10), End: at(50), StartHead: head}); got != want {
		t.Errorf("stamps: got %+v, want %+v", got, want)
	}
	last := r.Records[len(r.Records)-1]
	if last.Point != "pre-pr" || last.Step != "review" || last.Outcome != OutcomeApplied {
		t.Errorf("the record: got %+v", last)
	}
	refused(t, func() error { _, err := EndStep(r, "pre-pr", "review", OutcomePassed, at(60)); return err }(), "a second end of one pass")
}

// REQ-C1.4: a completion is refused while a resolved step lacks a record; a
// recorded skip counts as one.
func TestACompletionNeedsARecordOfEveryResolvedStep(t *testing.T) {
	rows := []Row{
		{Step: "lint", Kind: KindCommand, Posture: PostureHalt},
		{Step: "review", Kind: KindSkill, Posture: PostureHalt},
	}
	r := resolved(t, "pre-pr", rows...)
	_, err := CompletePoint(r, "pre-pr", nil, at(1))
	refused(t, err, "no step recorded")

	pass(t, r, "pre-pr", "lint", OutcomePassed, 1)
	_, err = CompletePoint(r, "pre-pr", nil, at(3))
	refused(t, err, "one step missing its record")
	if !strings.Contains(err.Error(), "review") {
		t.Errorf("the refusal does not name the missing step: %v", err)
	}

	if err := BeginStep(r, "pre-pr", "review", "", at(3), head); err != nil {
		t.Fatal(err)
	}
	_, err = CompletePoint(r, "pre-pr", nil, at(4))
	refused(t, err, "a pass still under way")

	r = resolved(t, "pre-pr", rows...)
	pass(t, r, "pre-pr", "lint", OutcomePassed, 1)
	if err := SkipStep(r, "pre-pr", "review", at(3)); err != nil {
		t.Fatal(err)
	}
	state, err := CompletePoint(r, "pre-pr", nil, at(4))
	if err != nil || state != Completed {
		t.Fatalf("every step recorded, one as a skip: got %q, %v", state, err)
	}
	refused(t, BeginStep(r, "pre-pr", "lint", "", at(5), head), "a step of a completed point")
	refused(t, ResolvePoint(r, "pre-pr", rows, at(5)), "a second resolve of a completed point")
	_, err = CompletePoint(r, "pre-pr", nil, at(5))
	refused(t, err, "a second completion")

	_, err = CompletePoint(run(), "pre-pr", nil, at(1))
	refused(t, err, "a point never resolved")
	state, err = CompletePoint(resolved(t, "pre-ci"), "pre-ci", nil, at(1))
	if err != nil || state != Completed {
		t.Fatalf("an empty list: got %q, %v", state, err)
	}
}

// A list a halting step ended completes as halted: the steps after it never
// ran, so they have no record to wait for.
func TestAHaltedListEndsItsPointHalted(t *testing.T) {
	rows := []Row{
		{Step: "lint", Kind: KindCommand, Posture: PostureHalt},
		{Step: "review", Kind: KindSkill, Posture: PostureHalt},
	}
	for _, outcome := range []string{OutcomeFailed, OutcomeHalted} {
		r := resolved(t, "pre-pr", rows...)
		pass(t, r, "pre-pr", "lint", outcome, 1)
		state, err := CompletePoint(r, "pre-pr", nil, at(3))
		if err != nil || state != Halted {
			t.Fatalf("after a step %s under halt: got %q, %v", outcome, state, err)
		}
		refused(t, BeginStep(r, "pre-pr", "review", "", at(4), head), "a step of a halted point")
	}
	rows[0].Posture = PostureContinue
	r := resolved(t, "pre-pr", rows...)
	pass(t, r, "pre-pr", "lint", OutcomeFailed, 1)
	_, err := CompletePoint(r, "pre-pr", nil, at(3))
	refused(t, err, "a failed step under continue, the next unrecorded")
}

// REQ-C1.4: a convergence completion is refused while the last review pass
// applied a change.
func TestAConvergenceCompletionWaitsForAPassThatAppliedNothing(t *testing.T) {
	row := Row{Step: "polish", Kind: KindSkill, Posture: PostureHalt}
	r := resolved(t, Convergence, row)
	pass(t, r, Convergence, "polish", OutcomeApplied, 1)
	_, err := CompletePoint(r, Convergence, nil, at(3))
	refused(t, err, "the last pass applied a change")

	pass(t, r, Convergence, "polish", OutcomePassed, 3)
	state, err := CompletePoint(r, Convergence, nil, at(5))
	if err != nil || state != Completed {
		t.Fatalf("after a pass that applied nothing: got %q, %v", state, err)
	}

	r = resolved(t, "post-pr", row)
	pass(t, r, "post-pr", "polish", OutcomeApplied, 1)
	if state, err := CompletePoint(r, "post-pr", nil, at(3)); err != nil || state != Completed {
		t.Fatalf("another point after an applying pass: got %q, %v", state, err)
	}
}

func TestAResolveIsTheListOrNothing(t *testing.T) {
	good := Row{Step: "lint", Kind: KindCommand, Posture: PostureHalt}
	for name, rows := range map[string][]Row{
		"a step twice":        {good, good},
		"an unknown kind":     {{Step: "lint", Kind: "script", Posture: PostureHalt}},
		"an unknown posture":  {{Step: "lint", Kind: KindCommand, Posture: "retry"}},
		"a malformed step id": {{Step: "Lint!", Kind: KindCommand, Posture: PostureHalt}},
		"the reserved id":     {{Step: "implementation", Kind: KindCommand, Posture: PostureHalt}},
	} {
		r := run()
		if err := ResolvePoint(r, "pre-ci", rows, epoch); !errors.Is(err, ErrUnreadable) {
			t.Errorf("%s: got %v, want it refused as unreadable", name, err)
		}
		if len(r.Points) != 0 {
			t.Errorf("%s: the refused resolve left a point behind", name)
		}
	}
	if err := ResolvePoint(run(), "lunch", nil, epoch); !errors.Is(err, ErrUnreadable) {
		t.Errorf("a point outside the vocabulary: got %v", err)
	}

	r := resolved(t, "pre-ci", good)
	if err := ResolvePoint(r, "pre-ci", []Row{good, {Step: "vet", Kind: KindCommand, Posture: PostureHalt}}, at(5)); err != nil {
		t.Fatalf("a repaired list resolved again: %v", err)
	}
	if got := r.Points[0]; len(got.Steps) != 2 || !got.Resolved.Equal(at(5)) {
		t.Errorf("the second resolve: got %+v", got)
	}
	pass(t, r, "pre-ci", "lint", OutcomePassed, 6)
	refused(t, ResolvePoint(r, "pre-ci", []Row{good}, at(9)), "a resolve once a step has run")
}

func TestARefireRunsUnderPostPR(t *testing.T) {
	r := resolved(t, "pre-ci", Row{Step: "suite", Kind: KindCommand, Posture: PostureHalt})
	if err := ResolvePoint(r, "post-pr", nil, at(1)); err != nil {
		t.Fatal(err)
	}
	refused(t, BeginStep(r, "post-pr", "suite", "", at(2), head), "a step post-pr did not resolve, with no re-fire named")
	refused(t, BeginStep(r, "post-pr", "suite", "pre-pr", at(2), head), "a re-fire of a point that did not resolve the step")
	refused(t, BeginStep(r, "pre-ci", "suite", "pre-ci", at(2), head), "a re-fire outside post-pr")
	if err := BeginStep(r, "post-pr", "suite", "pre-ci", at(2), head); err != nil {
		t.Fatalf("a re-fire of a pre-ci step: %v", err)
	}
	if _, err := EndStep(r, "post-pr", "suite", OutcomePassed, at(3)); err != nil {
		t.Fatal(err)
	}
	if state, err := CompletePoint(r, "post-pr", nil, at(4)); err != nil || state != Completed {
		t.Fatalf("post-pr after its re-fire: got %q, %v", state, err)
	}

	// A re-fired skill step is held to its delivery under post-pr too.
	r = resolved(t, "pre-ci", Row{Step: "review", Kind: KindSkill, Posture: PostureHalt})
	if err := ResolvePoint(r, "post-pr", nil, at(1)); err != nil {
		t.Fatal(err)
	}
	refused(t, BeginStep(r, "post-pr", "review", "pre-ci", at(1), head), "a re-fired skill step at the instant post-pr resolved")
	if err := BeginStep(r, "post-pr", "review", "pre-ci", at(2), head); err != nil {
		t.Fatalf("a re-fired skill step after post-pr resolved: %v", err)
	}
}

// A skipped id no catalog entry carries is delivered to be recorded skipped,
// and only that.
func TestAStepWithNoCatalogEntryIsOnlySkipped(t *testing.T) {
	r := resolved(t, "pre-ci", Row{Step: "gone", Kind: KindNone, Posture: PostureHalt})
	refused(t, BeginStep(r, "pre-ci", "gone", "", at(1), head), "a pass of a step with no catalog entry")
	if err := SkipStep(r, "pre-ci", "gone", at(1)); err != nil {
		t.Fatal(err)
	}
	if state, err := CompletePoint(r, "pre-ci", nil, at(2)); err != nil || state != Completed {
		t.Fatalf("the point once the step is recorded skipped: got %q, %v", state, err)
	}
}

func TestAnAdoptedRunTakesNoMore(t *testing.T) {
	r := run()
	r.Origin = store.StepAdopted
	refused(t, ResolvePoint(r, "pre-ci", nil, epoch), "a resolve in an adopted run")
	r = resolved(t, "pre-ci", Row{Step: "lint", Kind: KindCommand, Posture: PostureHalt})
	r.Origin = store.StepAdopted
	refused(t, BeginStep(r, "pre-ci", "lint", "", at(1), head), "a begin in an adopted run")
	refused(t, SkipStep(r, "pre-ci", "lint", at(1)), "a skip in an adopted run")
	_, err := CompletePoint(r, "pre-ci", nil, at(1))
	refused(t, err, "a completion in an adopted run")
}

func row(fields ...string) string {
	full := []string{"run", "lint", "pre-ci", "core", "core", "scripts/lint.sh", "isolated", "command", "-", "halt", "-", "-", "/r/scripts/lint.sh", "-", "-", "-"}
	copy(full, fields)
	return strings.Join(full, "\t") + "\n"
}

// REQ-A1.3: a resolve the machine cannot read records nothing.
func TestOnlyAReadableResolveIsADelivery(t *testing.T) {
	out := row() + row("skip", "vet", "pre-ci", "machine-local", "core", "vet", "in-session", "skill", "-", "continue") +
		row("run", "notify", "post-pr")
	rows, err := ParseRows(out, "pre-ci")
	want := []Row{{Step: "lint", Kind: KindCommand, Posture: PostureHalt}, {Step: "vet", Kind: KindSkill, Posture: PostureContinue}}
	if err != nil || len(rows) != 2 || rows[0] != want[0] || rows[1] != want[1] {
		t.Fatalf("got %+v, %v; want %+v", rows, err, want)
	}
	if rows, err := ParseRows(out, "pre-pr"); err != nil || len(rows) != 0 {
		t.Errorf("a point with no row: got %+v, %v", rows, err)
	}
	// A skip of an id no catalog entry carries resolves with no kind, and is
	// still a delivered step its record answers.
	missing := row("skip", "gone", "pre-ci", "machine-local", "-", "-", "-", "-", "-", "-")
	if rows, err := ParseRows(missing, "pre-ci"); err != nil || len(rows) != 1 || rows[0] != (Row{Step: "gone", Kind: KindNone, Posture: PostureHalt}) {
		t.Errorf("a skip with no catalog entry: got %+v, %v", rows, err)
	}
	if _, err := ParseRows(row("run", "gone", "pre-ci", "machine-local", "-", "-", "-", "-"), "pre-ci"); !errors.Is(err, ErrUnreadable) {
		t.Errorf("a run row with no kind: got %v, want it refused as unreadable", err)
	}
	for _, token := range []string{"park", "ask", "refuse"} {
		if _, err := ParseRows(row()+row(token, "vet"), "pre-ci"); !errors.Is(err, ErrNotDelivered) {
			t.Errorf("a %s row: got %v, want no delivery", token, err)
		}
	}
	for name, bad := range map[string]string{
		"a short row":         "run\tlint\tpre-ci\n",
		"an unknown decision": row("maybe"),
		"an unknown kind":     row("run", "lint", "pre-ci", "core", "core", "x", "isolated", "script"),
		"an unknown posture":  row("run", "lint", "pre-ci", "core", "core", "x", "isolated", "command", "-", "retry"),
		"a line with no tab":  row() + "pre-ci resolved\n",
		"a cut last line":     strings.TrimSuffix(row(), "\n"),
	} {
		if _, err := ParseRows(bad, "pre-ci"); !errors.Is(err, ErrUnreadable) {
			t.Errorf("%s: got %v, want it refused as unreadable", name, err)
		}
	}
}

// REQ-H1.14: a completion gives every reason it is refused for, so a listed
// one never hides another, and a refused record taken as the shell took it is
// not refused again.
func TestACompletionGivesEveryReasonItIsRefusedFor(t *testing.T) {
	r := resolved(t, Convergence, Row{Step: "lint", Kind: KindCommand, Posture: PostureHalt},
		Row{Step: "polish", Kind: KindSkill, Posture: PostureHalt}, Row{Step: "panel", Kind: KindSkill, Posture: PostureHalt})
	refused := func(when string, last LastPass, want ...Reason) {
		t.Helper()
		if got, err := Refused(r, Convergence, last); err != nil || !slices.Equal(got, want) {
			t.Errorf("%s: refused for %q, %v; want %q", when, got, err, want)
		}
	}
	nothing := func(store.StepRecord) (bool, bool, error) { return false, true, nil }
	refused("no record at all", nil, NoRecord, NoRecord, NoRecord)
	refused("no record at all, a last pass to read", nothing, NoRecord, NoRecord, NoRecord)
	pass(t, r, Convergence, "polish", OutcomeApplied, 1)
	if err := BeginStep(r, Convergence, "panel", "", at(4), head); err != nil {
		t.Fatal(err)
	}
	refused("the outcome alone", nil, NoRecord, Unlisted, LastPassApplied)
	refused("a last pass that applied nothing", nothing, NoRecord, Unlisted)
	unread := errors.New("unread")
	unreadable := func(store.StepRecord) (bool, bool, error) { return false, false, unread }
	if got, err := Refused(r, Convergence, unreadable); !errors.Is(err, unread) || !slices.Equal(got, []Reason{NoRecord, Unlisted}) {
		t.Errorf("a last pass that cannot be read: refused for %q, %v", got, err)
	}
	for _, id := range []string{"lint", "panel"} {
		Accept(r, store.StepRecord{Point: Convergence, Step: id, Outcome: OutcomePassed}, at(5))
	}
	refused("each step taken", nil)
	if got, err := Refused(r, Convergence, unreadable); !errors.Is(err, unread) || got != nil {
		t.Errorf("only a last pass that cannot be read: refused for %q, %v", got, err)
	}
	if _, err := CompletePoint(r, Convergence, unreadable, at(6)); !errors.Is(err, unread) {
		t.Errorf("completing on a last pass that cannot be read: %v", err)
	}
	Accept(r, store.StepRecord{Point: Convergence}, at(6))
	refused("a second completion", nil, Unlisted)
}

// A step with no record before the one that halted the list is still missed,
// and those after it are not asked for.
func TestAHaltedListStillMissesTheStepsBeforeIt(t *testing.T) {
	row := func(id string) Row { return Row{Step: id, Kind: KindCommand, Posture: PostureHalt} }
	r := resolved(t, "pre-ci", row("lint"), row("vet"), row("unit"))
	pass(t, r, "pre-ci", "vet", OutcomeFailed, 1)
	if got, err := Refused(r, "pre-ci", nil); err != nil || !slices.Equal(got, []Reason{NoRecord}) {
		t.Errorf("refused for %q, %v", got, err)
	}
}

// What the shell took and the machine refused moves the run as the shell did:
// a skipped step takes no later pass, and a point the run never resolved is
// left alone.
func TestAnAcceptedRecordMovesTheRun(t *testing.T) {
	r := resolved(t, "pre-ci", Row{Step: "lint", Kind: KindCommand, Posture: PostureHalt})
	Accept(r, store.StepRecord{Point: "pre-ci", Step: "lint", Outcome: OutcomeSkipped}, at(1))
	if err := BeginStep(r, "pre-ci", "lint", "", at(2), head); err == nil {
		t.Error("a pass began on a step taken as skipped")
	}
	Accept(r, store.StepRecord{Point: "pre-pr", Step: "lint", Outcome: OutcomePassed}, at(3))
	if len(r.Points) != 1 || len(r.Records) != 2 {
		t.Errorf("%d points, %d records", len(r.Points), len(r.Records))
	}
}

// A list a step halted ends halted, whatever its loop's last pass applied; the
// last recorded outcome says whether a change was applied.
func TestAHaltedConvergenceAsksNoLoop(t *testing.T) {
	r := resolved(t, Convergence, Row{Step: "polish", Kind: KindSkill, Posture: PostureHalt})
	pass(t, r, Convergence, "polish", OutcomeHalted, 1)
	applied := func(store.StepRecord) (bool, bool, error) { return true, true, nil }
	if state, err := CompletePoint(r, Convergence, applied, at(3)); err != nil || state != Halted {
		t.Errorf("got %q, %v", state, err)
	}

	r = resolved(t, Convergence, Row{Step: "polish", Kind: KindSkill, Posture: PostureHalt},
		Row{Step: "panel", Kind: KindSkill, Posture: PostureHalt})
	pass(t, r, Convergence, "polish", OutcomeHalted, 1)
	pass(t, r, Convergence, "panel", OutcomeApplied, 3)
	nothing := func(store.StepRecord) (bool, bool, error) { return false, true, nil }
	if got, err := Refused(r, Convergence, nothing); err != nil || !slices.Equal(got, []Reason{LastPassApplied}) {
		t.Errorf("a later step recorded as applied: refused for %q, %v", got, err)
	}
}
