package sessions

import (
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

const horizon = time.Hour

func ev(class, version string, seq int64) store.Event {
	return store.Event{Session: "w", Kind: "ci", Subject: "pr:12", Class: class, Version: version, Seq: seq}
}

// seen is a subject whose last applied event was its fourth.
func seen(version string, since time.Duration, delivered bool) store.EventPrior {
	return store.EventPrior{Known: true, Version: version, Seq: 4, Since: since, Delivered: delivered}
}

func at(version string) Reading { return Reading{Version: version, Read: true} }

// control-plane REQ-D1.2, REQ-D1.6 (REQ-E1.7): a repeat, a stale and an
// off-order event are dropped; a first occurrence that matters, one with an
// open request and one whose subject cannot be read are not.
func TestTheGateDropsWhatHasMovedOn(t *testing.T) {
	open := func(p store.EventPrior) store.EventPrior { p.OpenRequests = []string{"q-1"}; return p }
	repeat, stale, offOrder := ev("routine", "a", 4), ev("routine", "a", 5), ev("routine", "a", 3)
	for name, c := range map[string]struct {
		ev    store.Event
		now   Reading
		prior store.EventPrior
		want  string
	}{
		"the first event of a subject":          {ev("routine", "a", 1), at("a"), store.EventPrior{}, ""},
		"a new version":                         {ev("routine", "b", 5), at("b"), seen("a", time.Minute, false), ""},
		"a repeat":                              {repeat, at("a"), seen("a", time.Minute, true), DropRepeat},
		"a repeat with a later number":          {ev("routine", "a", 5), at("a"), seen("a", time.Minute, true), DropRepeat},
		"a repeat past the horizon":             {repeat, at("a"), seen("a", horizon, true), ""},
		"a repeat by a clock that stepped back": {repeat, at("a"), seen("a", -time.Minute, true), ""},
		"a stale one":                           {stale, at("b"), seen("a", 2*horizon, true), DropStale},
		"a stale one of a subject never seen":   {ev("routine", "a", 1), at("b"), store.EventPrior{}, DropStale},
		"an off-order one":                      {offOrder, at("a"), seen("b", time.Minute, false), DropOffOrder},
		"a repeated failure":                    {ev("failure", "a", 4), at("a"), seen("a", time.Minute, true), DropRepeat},
		"a first failure, stale":                {ev("failure", "a", 1), at("b"), store.EventPrior{}, ""},
		"a first decision, off-order":           {ev("decision", "a", 3), at("a"), seen("b", time.Minute, false), ""},
		"a first blocker":                       {ev("blocker", "a", 1), at("b"), store.EventPrior{}, ""},
		"a first landing":                       {ev("landed", "a", 1), at("b"), store.EventPrior{}, ""},
		"an unreadable subject, a repeat":       {repeat, Reading{}, seen("a", time.Minute, true), ""},
		"an unreadable subject, off-order":      {offOrder, Reading{}, seen("b", time.Minute, true), ""},
		"a repeat with an open request":         {repeat, at("a"), open(seen("a", time.Minute, true)), ""},
		"a stale one with an open request":      {stale, at("b"), open(seen("a", time.Minute, true)), ""},
		"an off-order one with an open request": {offOrder, at("a"), open(seen("b", time.Minute, true)), ""},
		"a stale one of a class not known":      {ev("something-new", "a", 1), at("b"), store.EventPrior{}, ""},
	} {
		if got := Gate(c.ev, c.now, c.prior, horizon); got.Drop != c.want {
			t.Errorf("%s: dropped as %q, want %q", name, got.Drop, c.want)
		}
	}
}
