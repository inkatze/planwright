package hook

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/redact"
)

// EngineSlice is the engine's own slice: its live switch decides whether the
// hook answers the harness with the engine's decision.
const EngineSlice = "engine"

// TierShellGuard is the tier of a shell guard's entry, written beside the
// engine's for the same call.
const TierShellGuard = "shell-guard"

// Live is the engine's live switch as the hook runs it, and the kill switch
// over it.
type Live struct {
	Switch Switch
	// Version is the engine as its shadow record judges it: the build and the
	// policy it decides with.
	Version string
	// Thrown reports whether the kill switch is thrown. One that cannot be
	// read counts as thrown: the shell path runs.
	Thrown func(context.Context) (bool, error)
}

// engineLive adds the decision to the engine's shadow record and reports
// whether the engine answers for this call: its switch on for the session's
// program and the kill switch at rest.
func (h *Hook) engineLive(ctx context.Context, j judged) (bool, error) {
	l := h.Live
	if l == nil {
		return false, nil
	}
	var errs []error
	if call.KnownType(j.entry.Kind) {
		err := l.Switch.Rebase(ctx, EngineSlice, l.Version)
		if err == nil {
			differs := ""
			if j.entry.Floor != "" {
				differs = liveswitch.FloorDisagreement
			}
			err = l.Switch.Observe(ctx, EngineSlice, liveswitch.Observation{SessionType: j.entry.Kind, Differs: differs})
		}
		errs = append(errs, err)
	}
	live, err := h.guardLive(ctx, j)
	return live, errors.Join(append(errs, err)...)
}

// decided answers the harness with the engine's decision. A deny's reason is
// written as a question's return is, so the hook entry passes it on.
func decided(w io.Writer, d engine.Decision) error {
	type output struct {
		Event    string `json:"hookEventName"`
		Decision string `json:"permissionDecision"`
		Reason   string `json:"permissionDecisionReason"`
	}
	reason := "planwright: " + d.Reason
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return enc.Encode(struct {
		Out output `json:"hookSpecificOutput"`
	}{output{"PreToolUse", string(d.Outcome), clip(unescaped(reason), maxReason)}})
}

// GuardAnswer is what one shell guard answered a call: its exit status and
// what it wrote.
type GuardAnswer struct {
	Exit           int
	Stdout, Stderr []byte
}

// outcome is the guard's decision as the harness reads it.
func (a GuardAnswer) outcome() engine.Outcome {
	if a.Exit == 2 {
		return engine.Deny
	}
	var out struct {
		Out struct {
			Decision string `json:"permissionDecision"`
		} `json:"hookSpecificOutput"`
	}
	if a.Exit == 0 && json.Unmarshal(bytes.TrimSpace(a.Stdout), &out) == nil {
		switch d := engine.Outcome(out.Out.Decision); d {
		case engine.Deny, engine.Ask, engine.Allow:
			return d
		}
	}
	return engine.Allow
}

// Guard logs a shell guard's answer beside the engine's decision for the
// same call, and gives the answer to pass on: the guard's own while the
// engine is in shadow or the kill switch is thrown, and nothing while the
// engine is live, when the guard only logs.
func (h *Hook) Guard(ctx context.Context, input []byte, name string, a GuardAnswer) (GuardAnswer, error) {
	j := h.judge(ctx, input)
	live, liveErr := h.guardLive(ctx, j)
	e := j.entry
	e.Event, e.Tier, e.Class, e.Outcome, e.Path, e.Floor = EventShellGuard, TierShellGuard, label(name), string(a.outcome()), "", ""
	e.Reason = clip(redact.Text(string(bytes.TrimSpace(append(append([]byte{}, a.Stderr...), a.Stdout...)))), maxReason)
	err := errors.Join(liveErr, h.Store.LogDecision(ctx, e))
	if live {
		return GuardAnswer{}, err
	}
	return a, err
}

// guardLive reports whether the engine answers for the call, with no shadow
// record: a guard's call is the engine's own, counted at its PreToolUse.
func (h *Hook) guardLive(ctx context.Context, j judged) (bool, error) {
	if h.Live == nil {
		return false, nil
	}
	thrown, err := h.Live.Thrown(ctx)
	if err != nil || thrown {
		return false, err
	}
	program := ""
	if j.row != nil {
		program = j.row.Program
	}
	return h.Live.Switch.Live(ctx, EngineSlice, program), nil
}
