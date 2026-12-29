package ledger

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/store"
)

// Days says what the ledger did day by day, and in one line what the turn-end
// hold and the take's refusal stopped, or would have in shadow.
func Days(days []store.LedgerDay, set Settings) string {
	if len(days) == 0 {
		return "Nothing happened on the ledger in these days.\n"
	}
	var b strings.Builder
	var held, refused int
	for _, d := range days {
		var kinds []string
		var closed int
		for _, kind := range slices.Sorted(maps.Keys(d.Closed)) {
			closed += d.Closed[kind]
			kinds = append(kinds, fmt.Sprintf("%s %d", kind, d.Closed[kind]))
		}
		by := ""
		if closed > 0 {
			by = " (" + strings.Join(kinds, ", ") + ")"
		}
		fmt.Fprintf(&b, "%s: %d captured; closed %d%s; %d raised as unanswered\n", d.Day, d.Captured, closed, by, d.Raised)
		held += d.Held
		refused += d.TakesRefused
	}
	fmt.Fprintf(&b, "The turn-end hold (%s) covered %d turns and the take's refusal (%s) %d takes since %s.\n",
		set.Hold, held, set.Refusal, refused, days[0].Day)
	return b.String()
}
