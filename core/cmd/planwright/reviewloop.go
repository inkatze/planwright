package main

import (
	"context"
	"fmt"
	"io"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/reviewloop"
)

// exitRefused is a call the loop's state refuses.
const exitRefused = 3

// The seams a test stands in for: the new rule's settings, and the switch.
var (
	loopConfig = func(ctx context.Context, root string) (reviewloop.Config, error) {
		return reviewloop.Config{}, nil
	}
	loopLive = func(ctx context.Context, m *liveswitch.Mechanism) bool { return false }
)

func reviewLoopCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	fmt.Fprintln(errw, "usage: planwright review-loop start | begin | end | finish")
	return exitUsage
}
