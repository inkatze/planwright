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
	// Rules is the digest of the routine policy the engine decides with. With
	// none the engine is not known: it is then not live, and its shadow record
	// takes nothing.
	Rules string
	// Thrown reports whether the kill switch is thrown. One that cannot be
	// read counts as thrown: the shell path runs.
	Thrown func(context.Context) (bool, error)
	// Current reports whether the switch was turned for this executable's
	// engine deciding with rules; one turned for another engine is not this
	// one's. Nil asks nothing.
	Current func(ctx context.Context, rules string) (bool, error)
}

// shadowRecord adds the decision to the engine's shadow record. It writes, so
// it runs once the harness has its answer.
func (h *Hook) shadowRecord(ctx context.Context, j judged) error {
	l := h.Live
	if l == nil || l.Rules == "" || !call.KnownType(j.entry.Kind) {
		return nil
	}
	if err := l.Switch.Rebase(ctx, EngineSlice, l.Rules); err != nil {
		return err
	}
	differs := ""
	if j.entry.Floor != "" {
		differs = liveswitch.FloorDisagreement
	}
	return l.Switch.Observe(ctx, EngineSlice, liveswitch.Observation{SessionType: j.entry.Kind, Differs: differs})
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
// same call, and gives the answer to pass on: nothing while the engine is
// live as guardLive reads it, when the guard only logs, and the guard's own
// otherwise. The answer goes to PassOn before anything is logged. A refusal's
// entry names the floor acts the call holds or may hold.
func (h *Hook) Guard(ctx context.Context, input []byte, name string, a GuardAnswer) (GuardAnswer, error) {
	j := h.judge(ctx, input)
	live, liveErr := h.guardLive(ctx, j)
	passed := a
	if live {
		passed = GuardAnswer{}
	}
	if h.PassOn != nil {
		h.PassOn(passed)
	}
	e := j.entry
	e.Event, e.Tier, e.Class, e.Outcome, e.Path, e.Floor = EventShellGuard, TierShellGuard, label(name), string(a.outcome()), "", ""
	if a.outcome() == engine.Deny {
		e.Floor = held(j.floorHits())
	}
	e.Reason = clip(redact.Text(string(bytes.TrimSpace(bytes.Join([][]byte{a.Stderr, a.Stdout}, []byte("\n"))))), maxReason)
	return passed, errors.Join(liveErr, h.Store.LogDecision(ctx, e))
}

// guardLive reports whether the engine answers for the call, from reads alone
// and with no shadow record: the kill switch at rest, and the switch on for
// the session's program and turned for this engine. It is read before any
// write, so a busy store cannot leave the call with neither the engine nor a
// guard answering.
func (h *Hook) guardLive(ctx context.Context, j judged) (bool, error) {
	if h.Live == nil || h.Live.Rules == "" {
		return false, nil
	}
	thrown, err := h.Live.Thrown(ctx)
	if err != nil || thrown {
		return false, err
	}
	// Asked before the switch: a session that rebases it between the two reads
	// turns it off, which the later read sees.
	if h.Live.Current != nil {
		current, err := h.Live.Current(ctx, h.Live.Rules)
		if err != nil || !current {
			return false, err
		}
	}
	program := ""
	if j.row != nil {
		program = j.row.Program
	}
	return h.Live.Switch.Live(ctx, EngineSlice, program), nil
}
