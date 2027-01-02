package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/harness"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/store"
)

// readProcess is a seam a test stands in for.
var readProcess = harness.Read

// recorderFor is the answer recorder for one hook event over the store.
func recorderFor(s *store.Store, m records.Switch, root, event string) *records.Recorder {
	return &records.Recorder{
		Store: s, Switch: m,
		Started:  func() error { return harness.StartedHook(os.Getpid(), root, event, readProcess) },
		Launched: launched(),
	}
}

// launched reports whether the environment holds a mark a launch script gives a
// named worker or a stream-json session. A tmux window launched as any other
// session holds none.
func launched() bool {
	return os.Getenv("PLANWRIGHT_SESSION_BACKEND") != "" || os.Getenv("PLANWRIGHT_WORKER_HANDLE") != "" ||
		os.Getenv("PLANWRIGHT_SESSION_HANDLE") != ""
}

// refuses reports whether a hook's answer refuses the call, so that the
// harness never shows the selector it was for.
func refuses(answer []byte) bool {
	var a struct {
		Output struct {
			Decision string `json:"permissionDecision"`
		} `json:"hookSpecificOutput"`
	}
	return json.Unmarshal(answer, &a) == nil && a.Output.Decision == "deny"
}

// recordShown records the questions a selector call is about to show.
func recordShown(ctx context.Context, s *store.Store, m records.Switch, root, kind string, input []byte) error {
	r := recorderFor(s, m, root, "pretooluse")
	r.Kind = kind
	return r.Shown(ctx, input)
}

// recordAnswers records the operator's answers a selector returned, and gives
// each its row in the ledger.
func recordAnswers(ctx context.Context, clk clock.Clock, s *store.Store, root, dir string, input []byte) error {
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return err
	}
	given, err := recorderFor(s, m, root, "posttooluse").Answered(ctx, input)
	return errors.Join(err, keeperOf(clk, s, m, root, dir, "posttooluse").Selected(ctx, given))
}
