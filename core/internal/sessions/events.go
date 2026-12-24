package sessions

import (
	"slices"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// Why the gate drops an event.
const (
	DropRepeat   = "repeat"
	DropStale    = "stale"
	DropOffOrder = "off-order"
)

// neverDroppedFirst are the classes whose first occurrence always arrives.
var neverDroppedFirst = []string{"decision", "blocker", "failure", "landed"}

// Reading is what the event's source read of its subject just now. Read is
// false when it could not.
type Reading struct {
	Version string
	Read    bool
}

// Gate says whether an event is dropped, and why. It drops only what it can
// show has moved on: an event about a subject nobody could read is delivered,
// and so is one of a class this does not know or one with a request still
// open.
func Gate(ev store.Event, now Reading, prior store.EventPrior, horizon time.Duration) store.Verdict {
	known := ev.Class == store.RoutineEvent || slices.Contains(neverDroppedFirst, ev.Class)
	first := !prior.Delivered && slices.Contains(neverDroppedFirst, ev.Class)
	switch {
	case !known, !now.Read, len(prior.OpenRequests) > 0, first:
		return store.Verdict{}
	case prior.Known && ev.Seq < prior.Seq:
		return store.Verdict{Drop: DropOffOrder}
	case now.Version != ev.Version:
		return store.Verdict{Drop: DropStale}
	// A clock that stepped back says nothing about how long ago the last one was.
	case prior.Known && prior.Version == ev.Version && prior.Since >= 0 && prior.Since < horizon:
		return store.Verdict{Drop: DropRepeat}
	}
	return store.Verdict{}
}
