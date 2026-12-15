// Package hook is what the core does at a harness hook event while it runs in
// shadow: it decides the call and logs the decision, and answers the harness
// nothing, so no session's permission outcome changes.
package hook

import (
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/store"
)

// The events an entry is written at.
const (
	EventPreToolUse       = "pretooluse"
	EventPermissionDenied = "permission-denied"
)

// TierHarness is the tier of an entry recording a refusal the harness made,
// not the engine.
const TierHarness = "harness"

// MaxPayload is the most bytes of a hook payload that are read. A longer one
// is cut there, which leaves it unreadable.
const MaxPayload = 1 << 20

// maxLabel bounds a name the payload supplies before it is logged, and
// maxReason the reason the harness gives for a refusal.
const (
	maxLabel  = 128
	maxReason = 4096
)

// Hook decides and logs for one store.
type Hook struct {
	Store *store.Store
	// Decide is the engine, bounded by the hook's time limit.
	Decide func(*call.Session, call.Call) engine.Decision
	// Verbs are the engine's typed verbs. A verb-tier allow whose class is one
	// of them is a core verb call, and the class is the verb.
	Verbs []string
	// Getenv reads the session's launch environment.
	Getenv func(string) string
	// Resolve says where a path a call writes really lands; nil resolves none.
	Resolve func(string) (string, bool)
}

// Read reads a payload up to MaxPayload.
func Read(r io.Reader) ([]byte, error) { return io.ReadAll(io.LimitReader(r, MaxPayload)) }

type fields struct {
	Tool    string          `json:"tool_name"`
	Input   json.RawMessage `json:"tool_input"`
	ToolUse string          `json:"tool_use_id"`
	Cwd     string          `json:"cwd"`
	AgentID string          `json:"agent_id"`
	Reason  string          `json:"reason"`
}

// judged is one payload as the engine saw it.
type judged struct {
	row      *call.Session
	call     call.Call
	decision engine.Decision
	entry    store.DecisionEntry
	// reason is what the harness gave for refusing the call, on its denial
	// event.
	reason string
}

// judge reads the payload, finds the session's row and decides the call. A
// payload that cannot be read is still decided, as the engine decides
// unreadable input.
func (h *Hook) judge(ctx context.Context, input []byte) judged {
	var p fields
	if json.Unmarshal(input, &p) != nil {
		// Decided as an empty call, which the engine reads as unreadable.
		p = fields{}
	}
	// The id is the harness's own, read strictly; nothing the call carries.
	id, _ := store.SessionID(input)
	row, err := h.Store.SessionFor(ctx, input)
	if err != nil {
		row = nil
	}
	c := call.Call{Tool: p.Tool, Input: p.Input, Cwd: p.Cwd}
	resolve := h.Resolve
	if resolve == nil {
		resolve = func(string) (string, bool) { return "", false }
	}
	c = floor.Resolve(c, resolve)
	j := judged{row: row, call: c, decision: h.Decide(row, c), reason: p.Reason}
	j.entry = store.DecisionEntry{
		Session: label(id), Kind: h.kind(row, id, p.AgentID), Tool: label(p.Tool), ToolUse: label(p.ToolUse),
		Outcome: string(j.decision.Outcome), Tier: string(j.decision.Tier), Class: j.decision.Class,
		Reason: j.decision.Reason, Digest: j.decision.Digest,
	}
	if row != nil {
		j.entry.Program = row.Program
	}
	return j
}

// PreToolUse decides one tool call and logs the decision.
func (h *Hook) PreToolUse(ctx context.Context, input []byte) error {
	j := h.judge(ctx, input)
	j.entry.Event = EventPreToolUse
	if j.decision.Outcome == engine.Allow {
		// The floor is asked apart from the engine, so an engine that allows
		// a floor act (the failure a shadow window must show) is marked even
		// when its own floor tier is what broke.
		j.entry.Floor = held(floor.New().Classify(j.row, j.call))
	}
	return h.Store.LogDecision(ctx, j.entry)
}

// PermissionDenied records the harness refusing a core verb the engine
// allowed. A refusal of any other call writes nothing: the harness refusing
// what the engine did not allow is no news about the core's verbs. An event
// that cannot be read names no call the engine allows, so it writes nothing
// either.
func (h *Hook) PermissionDenied(ctx context.Context, input []byte) error {
	j := h.judge(ctx, input)
	d := j.decision
	if d.Outcome != engine.Allow || d.Tier != engine.TierVerb || !slices.Contains(h.Verbs, d.Class) {
		return nil
	}
	j.entry.Event, j.entry.Verb = EventPermissionDenied, d.Class
	j.entry.Outcome, j.entry.Tier, j.entry.Reason = string(engine.Deny), TierHarness, clip(redact.Text(j.reason), maxReason)
	return h.Store.LogDecision(ctx, j.entry)
}

// held names the floor classes the hits hold, in the order found.
func held(hits []floor.Hit) string {
	var classes []string
	for _, hit := range hits {
		if c := string(hit.Class); !slices.Contains(classes, c) {
			classes = append(classes, c)
		}
	}
	return strings.Join(classes, ",")
}

// kind is the session's type: its row's, or with no row the type its launch
// marks show. The marks only label the log entry; nothing is decided by them.
func (h *Hook) kind(row *call.Session, id, agent string) string {
	if row != nil {
		return row.Type
	}
	getenv := h.Getenv
	if getenv == nil {
		getenv = func(string) string { return "" }
	}
	switch {
	case agent != "":
		return call.Subagent
	case marked(getenv, id+".mission-control"):
		return call.MissionControl
	case marked(getenv, id):
		return call.Tower
	case getenv("PLANWRIGHT_SESSION_BACKEND") == "stream-json":
		return call.HeadlessWorker
	case getenv("PLANWRIGHT_WORKER_HANDLE") != "" || getenv("PLANWRIGHT_SESSION_HANDLE") != "":
		return call.TmuxSession
	}
	return ""
}

// marked reports whether the fleet home holds the session mark name, the file
// the tower's prompt hook writes for a tower or a mission control.
func marked(getenv func(string) string, name string) bool {
	if name == "" || strings.ContainsAny(name, "/\x00") || strings.HasPrefix(name, ".") {
		return false
	}
	home := fleetHome(getenv)
	if !filepath.IsAbs(home) {
		return false
	}
	fi, err := os.Lstat(filepath.Join(home, "tower-sessions", name))
	return err == nil && fi.Mode().IsRegular()
}

// fleetHome is the fleet home as scripts/tower-session.sh's fleet_home
// resolves it, so a mark it writes is read here; "" when no arm applies.
func fleetHome(getenv func(string) string) string {
	if home := getenv("PLANWRIGHT_FLEET_STATE_DIR"); home != "" {
		return home
	}
	if data := getenv("CLAUDE_PLUGIN_DATA"); data != "" {
		return filepath.Join(data, "fleet")
	}
	dir := getenv("CLAUDE_DIR")
	if dir == "" {
		if home := getenv("HOME"); home != "" {
			dir = filepath.Join(home, ".claude")
		}
	}
	if dir == "" {
		return ""
	}
	//nolint:gosec // G304: the planwright manifest of the Claude directory the session's environment names.
	b, err := os.ReadFile(filepath.Join(dir, "planwright", "plugin.json"))
	if err != nil {
		return ""
	}
	var m struct {
		Name string `json:"name"`
	}
	if json.Unmarshal(b, &m) != nil || !pluginName(m.Name) {
		return ""
	}
	return filepath.Join(dir, "planwright", m.Name, "fleet")
}

// pluginName holds a manifest's name to the grammar the shell resolver
// accepts before it becomes a path.
func pluginName(s string) bool {
	if s == "" || len(s) > 64 || s[0] == '-' {
		return false
	}
	return strings.IndexFunc(s, func(r rune) bool { return (r < 'a' || r > 'z') && (r < '0' || r > '9') && r != '-' }) < 0
}

// label bounds a name the payload supplies and drops what is not printable,
// so a log line stays one bounded line of text.
func label(s string) string {
	s = strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
	return clip(s, maxLabel)
}

// clip cuts s to at most n bytes of whole characters.
func clip(s string, n int) string {
	if len(s) > n {
		s = strings.ToValidUTF8(s[:n], "")
	}
	return s
}
