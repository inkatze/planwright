package floor

import (
	"encoding/json"
	"strconv"

	"github.com/inkatze/planwright/core/internal/call"
)

// The harness's own messaging and notification tools.
const (
	MessageTool = "SendMessage"
	NotifyTool  = "PushNotification"
)

// Addressees are the names a messaging call addresses, each spelling of the
// key the harness may honour read; one that is no name is left out, and the
// floor asks about it.
func Addressees(input json.RawMessage) []string {
	var out []string
	for _, raw := range fieldsFold(input, "to") {
		var to string
		if json.Unmarshal(raw, &to) == nil {
			out = append(out, to)
		}
	}
	return out
}

// sendMessage holds a message the harness carries to an attended session or
// to the operator: what reaches a person's session comes from the core's
// records alone. A message to a launched session passes; an addressee the
// caller could not place may be a person's.
func (h *hits) sendMessage(input json.RawMessage) {
	tos := fieldsFold(input, "to")
	if len(tos) == 0 {
		h.unsure("the message names no addressee the core can place", ClassMessage)
		return
	}
	for _, raw := range tos {
		var to string
		if json.Unmarshal(raw, &to) != nil {
			h.unsure("the message's addressee is not a name", ClassMessage)
			continue
		}
		switch h.addressees[to] {
		case call.TargetAttended:
			h.deny(ClassMessage, "the message goes to "+strconv.Quote(to)+", an attended session: only the core's records reach a person's session")
		case call.TargetOperator:
			h.deny(ClassMessage, "the message goes to the operator: only the core's records reach a person")
		case call.TargetSession:
		default:
			h.unsure("the core cannot place the message's addressee "+strconv.Quote(to)+", which may be a person's session", ClassMessage)
		}
	}
}
