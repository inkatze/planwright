package main

import (
	"context"
	"io"
	"os"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
)

// sessionsShim answers the calls of scripts/fleet-state.sh and
// scripts/orchestrate-lock.sh.
func sessionsShim(clk clock.Clock, out, errw io.Writer) *sessions.Shim {
	root := os.Getenv("PLANWRIGHT_ROOT")
	return &sessions.Shim{
		Host: proc.System{}, Clock: clk, Root: root, Env: os.Environ(), In: os.Stdin, Out: out, Err: errw,
		Store:   func(ctx context.Context) (*store.Store, error) { return openRecorderStore(ctx, clk) },
		Switch:  switches(root),
		Replace: replaceProcess,
	}
}
