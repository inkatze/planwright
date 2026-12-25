package recorder

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// lastPass reads what a convergence's last review pass did from the review
// loops of the call's worktree; at any other point there is nothing to read.
func (c *call) lastPass(ctx context.Context, point string) (steps.LastPass, error) {
	if point != steps.Convergence {
		return func(store.StepRecord) (applied, known bool) { return false, false }, nil
	}
	bodies, err := c.st.ReviewLoops(ctx, c.worktree)
	if err != nil {
		return nil, err
	}
	loops := make([]reviewloop.Loop, len(bodies))
	for i, b := range bodies {
		if err := json.Unmarshal([]byte(b), &loops[i]); err != nil {
			return nil, fmt.Errorf("%w: a review loop of this work tree: %w", steps.ErrUnreadable, err)
		}
	}
	return func(rec store.StepRecord) (applied, known bool) { return passIn(loops, rec) }, nil
}

// passIn is what the last pass did of the last loop that started and ended
// inside a step's recorded times, taken to the second a record keeps them to.
func passIn(loops []reviewloop.Loop, rec store.StepRecord) (applied, known bool) {
	start, end, ok := span(rec.Body)
	if !ok {
		return false, false
	}
	for _, l := range slices.Backward(loops) {
		if l.Ended.IsZero() || l.Started.Truncate(time.Second).Before(start) || l.Ended.Truncate(time.Second).After(end) {
			continue
		}
		if len(l.Passes) == 0 {
			return false, false
		}
		p := l.Passes[len(l.Passes)-1]
		return p.StartHead != p.EndHead, true
	}
	return false, false
}

// span reads a step record's own start and end.
func span(body []byte) (start, end time.Time, ok bool) {
	for line := range strings.Lines(string(body)) {
		key, val, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		var err error
		switch key {
		case "start":
			start, err = time.Parse(stamp, val)
		case "end":
			end, err = time.Parse(stamp, val)
		}
		if err != nil {
			return start, end, false
		}
	}
	return start, end, !start.IsZero() && !end.IsZero()
}
