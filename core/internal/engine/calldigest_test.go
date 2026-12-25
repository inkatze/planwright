package engine

import (
	"encoding/json"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// REQ-E1.16: the call digest is the session's kind, the tool and what of its
// input the engine judges.
func TestTheCallDigestIsTheCallNotTheSession(t *testing.T) {
	c := func(tool, in, cwd string) call.Call {
		return call.Call{Tool: tool, Input: json.RawMessage(in), Cwd: cwd, Paths: map[string]string{"x": cwd}}
	}
	base := CallDigest(call.HeadlessWorker, c("Bash", `{"command":"make","description":"Build"}`, "/w/one"))
	same := map[string]call.Call{
		"another directory":   c("Bash", `{"command":"make","description":"Build"}`, "/w/two"),
		"another description": c("Bash", `{"description":"Again", "command":"make","timeout":5}`, "/w/one"),
		"in the background":   c("Bash", `{"command":"make","run_in_background":true}`, "/w/one"),
	}
	for name, v := range same {
		if CallDigest(call.HeadlessWorker, v) != base {
			t.Errorf("%s: the digest changed", name)
		}
	}
	watch := CallDigest(call.HeadlessWorker, c("Monitor", `{"command":"make","description":"Build","timeout_ms":1000}`, "/w/one"))
	for name, in := range map[string]string{
		"a monitor's description": `{"command":"make","description":"Again","timeout_ms":1000}`,
		"a monitor's limit":       `{"command":"make","description":"Build","timeout_ms":2000}`,
	} {
		if CallDigest(call.HeadlessWorker, c("Monitor", in, "/w/one")) != watch {
			t.Errorf("%s: the digest changed", name)
		}
	}
	for name, got := range map[string]string{
		"another kind":    CallDigest(call.TmuxSession, c("Bash", `{"command":"make"}`, "/w/one")),
		"another command": CallDigest(call.HeadlessWorker, c("Bash", `{"command":"make x"}`, "/w/one")),
		"another tool":    CallDigest(call.HeadlessWorker, c("Monitor", `{"command":"make"}`, "/w/one")),
		"unsandboxed":     CallDigest(call.HeadlessWorker, c("Bash", `{"command":"make","dangerouslyDisableSandbox":true}`, "/w/one")),
	} {
		if got == base {
			t.Errorf("%s: the digest is the same", name)
		}
	}
	one, two := c("mcp__x__y", `{"description":"a"}`, ""), c("mcp__x__y", `{"description":"b"}`, "")
	if CallDigest(call.Tower, one) == CallDigest(call.Tower, two) {
		t.Error("another tool's description is not part of its digest")
	}
	big, near := c("mcp__x__y", `{"n":9007199254740993}`, ""), c("mcp__x__y", `{"n":9007199254740992}`, "")
	if CallDigest(call.Tower, big) == CallDigest(call.Tower, near) {
		t.Error("two numbers a float cannot tell apart share a digest")
	}
	for _, in := range []string{``, `{`, `[1]`, `{"command":`} {
		if CallDigest(call.Tower, c("Bash", in, "")) == CallDigest(call.Tower, c("Bash", in+" x", "")) {
			t.Errorf("unreadable input %q shares a digest with another", in)
		}
	}
}
