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
		return nil, nil //nolint:nilnil // A nil LastPass knows nothing.
	}
	loops, err := c.st.ReviewLoops(ctx, c.worktree)
	if err != nil {
		return nil, err
	}
	return func(rec store.StepRecord) (applied, known bool, err error) { return passIn(loops, rec) }, nil
}

// passIn is what the last pass did of the last loop that started and ended
// inside a step's recorded times, taken to the second a record keeps them to.
// It reads back from the newest loop and no further than one begun before the
// step, so an older loop it could not read stops nothing.
func passIn(loops []string, rec store.StepRecord) (applied, known bool, err error) {
	start, end := span(rec.Body)
	if start.IsZero() || end.IsZero() {
		return false, false, nil
	}
	for _, body := range slices.Backward(loops) {
		var l reviewloop.Loop
		if err := json.Unmarshal([]byte(body), &l); err != nil {
			return false, false, fmt.Errorf("%w: a review loop of this work tree: %w", steps.ErrUnreadable, err)
		}
		if l.Started.IsZero() {
			return false, false, fmt.Errorf("%w: a review loop of this work tree gives no start", steps.ErrUnreadable)
		}
		if l.Started.Before(start) {
			return false, false, nil
		}
		if l.Ended.IsZero() || l.Ended.Truncate(time.Second).After(end) {
			continue
		}
		if len(l.Passes) == 0 {
			return false, false, nil
		}
		p := l.Passes[len(l.Passes)-1]
		return p.StartHead != p.EndHead, true, nil
	}
	return false, false, nil
}

// span reads a step record's own start and end, zero where it gives none.
func span(body []byte) (start, end time.Time) {
	for line := range strings.Lines(string(body)) {
		key, val, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		switch key {
		case "start":
			start, _ = time.Parse(stamp, val)
		case "end":
			end, _ = time.Parse(stamp, val)
		}
	}
	return start, end
}
