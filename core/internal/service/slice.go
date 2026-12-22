// Package service is service mode: one daemon for each user that delivers
// what waits in the owner inbox within seconds, fires the escalation timers,
// owns the workers it launches and moves itself onto a new install. It reads
// and writes the store direct mode uses and decides a call as direct mode
// does; only when things happen differs.
package service

import (
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// FieldDecision is what the trial compares: the daemon's decision on a call
// with the one the hook made itself.
const FieldDecision = "decision"

// Slice is service mode's live switch: off when merged, turned on by the core
// once its own shadow window closes clean. While it is off the daemon answers
// what it would decide, follows updates and carries the items of the workers it
// still runs, and acts for no other session.
var Slice = liveswitch.Slice{
	Name:      "service-mode",
	GoLive:    "9.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{FieldDecision},
	WindowKey: liveswitch.WindowAfterEngine,
	Code:      Code,
}

// Decision is a decision as the socket carries it. Check names the executable
// and the rules that made it.
type Decision struct {
	Session string          `json:"session"`
	Outcome engine.Outcome  `json:"outcome"`
	Tier    engine.TierName `json:"tier"`
	Class   string          `json:"class,omitempty"`
	Digest  string          `json:"digest"`
	Check   string          `json:"check"`
}

// Compare reports what two decisions on one call differ on, "" for nothing.
// It compares none made by two different checks: a daemon still moving onto a
// new install is behind, not wrong.
func Compare(direct, daemon Decision) (differs string, ok bool) {
	if direct.Check == "" || direct.Check != daemon.Check {
		return "", false
	}
	if direct != daemon {
		return FieldDecision, true
	}
	return "", true
}
