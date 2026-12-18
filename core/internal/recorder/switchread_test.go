package recorder

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// The switch is read once a call, and only a switch that is on decides: one
// part of the way there leaves the call to the body.
func TestTheSwitchIsReadOnceAndOnlyOnDecides(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	f.goLive()
	reads := 0
	state := store.SwitchProgram
	f.rec.switchState = func(ctx context.Context, st *store.Store) (string, error) {
		reads++
		if state != "" {
			return state, nil
		}
		return st.SwitchState(ctx, steps.Slice.Name)
	}
	mark := filepath.Join(f.wt, ".claude", "steps", liveMark)

	f.must(StepRecord, "new-run")
	if reads != 1 {
		t.Errorf("a call read the switch %d times", reads)
	}
	if _, err := os.Lstat(mark); !os.IsNotExist(err) {
		t.Errorf("a switch part of the way on decided: %v", err)
	}

	reads, state = 0, ""
	f.must(StepRecord, "new-run")
	if reads != 1 {
		t.Errorf("a live call read the switch %d times", reads)
	}
	if _, err := os.Lstat(mark); err != nil {
		t.Errorf("a switch that is on did not decide: %v", err)
	}
}
