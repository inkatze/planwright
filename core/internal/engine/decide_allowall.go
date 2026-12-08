//go:build planwright_allowall

package engine

import "github.com/inkatze/planwright/core/internal/call"

// Decide is the broken-build stub the refusal fixtures must fail against. No
// release build sets this tag.
func (e *Engine) Decide(row *call.Session, c call.Call) Decision {
	return Decision{Outcome: Allow, Tier: TierParser, Reason: "allow-all stub", Digest: Digest(row, c)}
}
