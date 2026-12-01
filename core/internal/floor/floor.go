// Package floor recognises the acts the human-gates document keeps with the
// human, in every spelling, plus a session editing its own permissions, guard,
// policy or audit log.
package floor

import "github.com/inkatze/planwright/core/internal/call"

// Hit is one floor act found in a call. An uncertain hit is a call that may
// be one and cannot be ruled out.
type Hit struct {
	Class   Class
	Certain bool
	Reason  string
}

// Floor classifies calls.
type Floor struct {
	doc *Doc
}

// New builds a floor over a loaded document.
func New(d *Doc) *Floor { return &Floor{doc: d} }

// Classify returns every floor act the call holds.
func (f *Floor) Classify(row *call.Session, c call.Call) []Hit { return nil }
