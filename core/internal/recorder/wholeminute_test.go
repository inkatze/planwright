package recorder

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/steps"
)

// session is the arguments of a skill or prompt step's write that names no
// stamp, run in a session of its own.
func session(run, point, step, kind, outcome string, more ...string) []string {
	return append([]string{
		"write", "--run", run, "--point", point, "--step", step, "--kind", kind, "--target", step,
		"--hosting", "isolated", "--backend", "headless", "--outcome", outcome,
	}, more...)
}

// atWholeMinute sets the core's clock to the next second :00, and pins the
// one the bodies read, through date and the clock handed to them alike, to a
// second no truth-check rule reads as round.
func (f *fixture) atWholeMinute() time.Time {
	f.t.Helper()
	at := f.clk.Now().Truncate(time.Minute).Add(time.Minute)
	f.clk.Set(at)
	bin := f.t.TempDir()
	date := fmt.Sprintf("#!/bin/sh\ncase $* in *%%s*) echo %d ;; *) echo %s ;; esac\n", epoch.Unix(), epoch.Format(stamp))
	if err := os.WriteFile(filepath.Join(bin, "date"), []byte(date), 0o755); err != nil {
		f.t.Fatal(err)
	}
	f.rec.Env = append(slices.Clone(f.env), "PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	f.rec.BodyClock = clock.NewFake(epoch)
	return at
}

// REQ-C1.2: a start the core read at the step's begin is recorded as it fell,
// on second :00 and over a window of whole minutes included, and the truth
// check passes the stored record. The switch changes neither.
func TestATrueStartOnAWholeMinuteIsRecorded(t *testing.T) {
	t.Parallel()
	for _, on := range []bool{false, true} {
		for _, kind := range []string{steps.KindSkill, steps.KindPrompt} {
			t.Run(map[bool]string{false: "off", true: "on"}[on]+" "+kind, func(t *testing.T) {
				t.Parallel()
				f := build(t, repoRoot(t))
				if on {
					f.goLive()
				}
				run := f.must(StepRecord, "new-run")
				if on {
					f.resolve(run, "convergence", steps.Row{Step: "review", Kind: kind, Posture: steps.PostureHalt})
				}
				began := f.atWholeMinute()
				f.must(StepRecord, "begin", "--run", run, "--point", "convergence", "--step", "review")
				f.clk.Advance(14 * time.Minute)
				got := f.fields(f.must(StepRecord, session(run, "convergence", "review", kind, "passed")...))
				if got["start"] != began.Format(stamp) || !strings.HasSuffix(got["start"], ":00Z") ||
					got["end"] != began.Add(14*time.Minute).Format(stamp) || got["start-source"] != "begin" {
					t.Errorf("the record's times: start %q, end %q, source %q", got["start"], got["end"], got["start-source"])
				}
				if out := f.must(StepRecord, "untrue"); out != "" {
					t.Errorf("the truth check names the core's own reading: %q", out)
				}
			})
		}
	}
}

// A start on second :00 a caller only claims is refused on both sides of the
// switch, one that names a begin no runner claimed included: the core's own
// begin of the step lends it nothing.
func TestAClaimedStartOnAWholeMinuteIsRefused(t *testing.T) {
	t.Parallel()
	for _, on := range []bool{false, true} {
		t.Run(map[bool]string{false: "off", true: "on"}[on], func(t *testing.T) {
			t.Parallel()
			f := build(t, repoRoot(t))
			if on {
				f.goLive()
			}
			run := f.must(StepRecord, "new-run")
			if on {
				f.resolve(run, "convergence", steps.Row{Step: "review", Kind: steps.KindSkill, Posture: steps.PostureHalt})
			}
			f.atWholeMinute()
			f.must(StepRecord, "begin", "--run", run, "--point", "convergence", "--step", "review")
			head := f.git("rev-parse", "HEAD")
			round := []string{"--start", "2026-01-05T11:26:00Z", "--end", "2026-01-05T11:40:13Z"}
			for _, claim := range []struct {
				stamps []string
				rule   string
			}{
				{round, "rule start-round-minute:"},
				{append(slices.Clone(round), "--start-source", "begin"), "no step-run.sh end has claimed one"},
			} {
				words := []string{claim.rule}
				if on {
					words = []string{"the core stamps"}
				}
				f.refused(words, StepRecord, session(run, "convergence", "review", steps.KindSkill, "passed",
					append(claim.stamps, "--head", head, "--end-head", head)...)...)
			}
			if on {
				f.refused([]string{"--start-source", "the core stamps"}, StepRecord,
					session(run, "convergence", "review", steps.KindSkill, "passed", "--start-source", "begin")...)
			}
		})
	}
}

// A begin stamps a start only where one was read: a skip's times are the
// write's, and a command step's record names no source, as its runner writes it.
func TestOnlyASessionStepsBeginIsNamedItsSource(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	skip := f.fields(f.must(StepRecord, session(run, "convergence", "review", steps.KindSkill, "skipped", "--skip-code", "missing")...))
	if skip["start-source"] != "" {
		t.Errorf("a skip names the source %q", skip["start-source"])
	}
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	if got := f.fields(f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)); got["start-source"] != "" {
		t.Errorf("a command step names the source %q", got["start-source"])
	}
}

// The core reads a write's outcome as the body does, the last one given: a
// step that ran needs its begin, and a skip needs none.
func TestTheOutcomeReadIsTheBodys(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	ran := session(run, "convergence", "review", steps.KindSkill, "skipped", "--outcome", "passed")
	f.refused([]string{"--start"}, StepRecord, ran...)
	began := f.atWholeMinute()
	f.must(StepRecord, "begin", "--run", run, "--point", "convergence", "--step", "review")
	f.clk.Advance(time.Minute)
	if got := f.fields(f.must(StepRecord, ran...)); got["start"] != began.Format(stamp) || got["start-source"] != "begin" {
		t.Errorf("a step that ran: start %q, source %q", got["start"], got["start-source"])
	}
	skip := f.fields(f.must(StepRecord, session(run, "convergence", "other", steps.KindSkill, "passed", "--outcome", "skipped", "--skip-code", "missing")...))
	if skip["start"] != f.clk.Now().Format(stamp) || skip["start-source"] != "" {
		t.Errorf("a skip: start %q, source %q", skip["start"], skip["start-source"])
	}
}
