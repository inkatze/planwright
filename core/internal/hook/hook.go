// Package hook is what the core does at a harness hook event: it decides the
// call and logs the decision. While the engine's live switch is off, or the
// kill switch is thrown, it answers the harness nothing of the engine's, so
// no session's permission outcome changes; the one answer it gives then is
// the question check's, returning a question bound for the operator to its
// session, and only once that check's live switch is on.
package hook

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/redact"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// The events an entry is written at.
const (
	EventPreToolUse       = "pretooluse"
	EventPermissionDenied = "permission-denied"
	// EventShellGuard is a shell guard's answer, logged beside the engine's
	// entry for the same call; the shadow report counts it as no decision.
	EventShellGuard = "shell-guard"
)

// TierHarness is the tier of an entry recording a refusal the harness made,
// not the engine.
const TierHarness = "harness"

// EventQuestion is the event of the question check's entry, written beside
// the engine's entry for the same call. The shadow report, which compares
// the engine with the shell guards, does not read it.
const EventQuestion = "question"

// TierQuestion is the tier of the question check's entry.
const TierQuestion = "question-check"

// EventSandbox is the event of the sandbox profile's shadow entry, written
// beside the engine's for a call the profile has a rule for, and TierSandbox
// its tier. The shadow report does not read it.
const (
	EventSandbox = "sandbox"
	TierSandbox  = "sandbox-profile"
)

// MaxPayload is the most bytes of a hook payload the engine judges. A longer
// one is cut there, which leaves it unreadable; a shell guard gets it whole.
const MaxPayload = 1 << 20

// maxLabel bounds a name the payload supplies before it is logged, and
// maxReason the reason the harness gives for a refusal.
const (
	maxLabel  = 128
	maxReason = 4096
)

// maxRedacted bounds the refusal reasons redacted for a question's entry: at
// this size redaction takes a small part of the hook's time limit.
const maxRedacted = 64 << 10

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
	// Questions is the check a question bound for the operator passes; nil
	// checks none.
	Questions *Questions
	// Out takes the hook's answer to the harness; nil answers nothing.
	Out io.Writer
	// PassOn takes a shell guard's answer to pass on, before it is logged;
	// nil takes none.
	PassOn func(GuardAnswer)
	// Live is the engine's live switch and the kill switch; nil keeps the
	// engine in shadow.
	Live *Live
	// Profile is the sandbox profile's shadow run; nil runs none.
	Profile *Profile
	// After runs last at a tool call, once it is answered and logged, with
	// the engine's entry; nil runs nothing.
	After func(ctx context.Context, e store.DecisionEntry)
}

// Profile is the sandbox profile's shadow run: it logs what the profile
// would do with a call and feeds the profile's window, and answers the
// harness nothing whatever the profile's switch says.
type Profile struct {
	Switch Switch
	// Layout reads where a session of kind k working in cwd lives, as far as
	// it can be read; the home and the core's data home are its to fill.
	Layout func(k sandbox.Kind, cwd string) sandbox.Session
}

// Questions is the question check as the hook runs it.
type Questions struct {
	// Rules reads the rules the check applies.
	Rules func(context.Context) (question.Rules, error)
	// Switch is the check's live switch.
	Switch Switch
	// MustAllow reports whether the must-allow set holds the call; nil holds
	// none.
	MustAllow func(call.Call) bool
}

// Switch is what the hook asks of a slice's live switch.
type Switch interface {
	Rebase(ctx context.Context, slice, rules string) error
	Observe(ctx context.Context, slice string, o liveswitch.Observation) error
	Live(ctx context.Context, slice, program string) bool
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
	// hits is the floor asked apart from the engine, once classified says it
	// was.
	hits       []floor.Hit
	classified bool
}

// floorHits is what the floor finds in the call, asked at most once: it
// depends on the call alone.
func (j *judged) floorHits() []floor.Hit {
	if !j.classified {
		j.hits, j.classified = floor.New().Classify(j.row, j.call), true
	}
	return j.hits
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
	if c.Tool == floor.MessageTool {
		c.Targets = h.place(ctx, c.Input)
	}
	j := judged{row: row, call: c, decision: h.Decide(row, c), reason: p.Reason}
	j.entry = store.DecisionEntry{
		Session: label(id), Kind: h.kind(row, id, p.AgentID), Tool: label(p.Tool), ToolUse: label(p.ToolUse),
		Outcome: string(j.decision.Outcome), Tier: string(j.decision.Tier), Class: j.decision.Class,
		Reason: j.decision.Reason, Digest: j.decision.Digest,
	}
	j.entry.Call = call.Digest(j.entry.Kind, c)
	if row != nil {
		j.entry.Program = row.Program
	}
	if p := j.decision.Path; p != nil {
		j.entry.Path = string(p.Kind) + ":" + p.Name
	}
	return j
}

// place places each addressee of a messaging call through the store. One it
// cannot place, or a store it cannot read, is left out, which the floor asks
// about.
func (h *Hook) place(ctx context.Context, input json.RawMessage) map[string]string {
	targets := map[string]string{}
	for _, to := range floor.Addressees(input) {
		if t, err := h.Store.Place(ctx, to); err == nil && t != "" {
			targets[to] = t
		}
	}
	return targets
}

// Judge decides one tool call as PreToolUse does and gives the entry it would
// log, writing nothing.
func (h *Hook) Judge(ctx context.Context, input []byte) store.DecisionEntry {
	j := h.judge(ctx, input)
	j.entry.Event = EventPreToolUse
	return j.entry
}

// PreToolUse decides one tool call and logs the decision.
func (h *Hook) PreToolUse(ctx context.Context, input []byte) error {
	j := h.judge(ctx, input)
	j.entry.Event = EventPreToolUse
	err := h.preToolUse(ctx, j)
	if h.After != nil {
		h.After(ctx, j.entry)
	}
	return err
}

func (h *Hook) preToolUse(ctx context.Context, j judged) error {
	if j.decision.Outcome == engine.Allow {
		// The floor is asked apart from the engine, so an engine that allows
		// a floor act (the failure a shadow window must show) is marked even
		// when its own floor tier is what broke.
		j.entry.Floor = held(j.floorHits())
	}
	// Whether the engine answers is read first and the answer written before
	// the decision or its shadow record is: a write a busy store holds up
	// cannot cost the call its answer, and a log write that outlives the
	// call's bound cannot either. The decision is logged before the engine's
	// shadow record is written, so a slow shadow write cannot cost the log
	// its entry. The question check and the sandbox profile each log before
	// their own trial record too. Only a new or changed question check is
	// recorded on its switch before the answer, which that switch decides.
	live, liveErr := h.guardLive(ctx, j)
	answer := func() error {
		if !live || h.Out == nil {
			return nil
		}
		return decided(h.Out, j.decision)
	}
	if j.call.Tool != question.Tool || h.Questions == nil {
		err := answer()
		err = errors.Join(liveErr, err, h.Store.LogDecision(ctx, j.entry), h.shadowRecord(ctx, j))
		if h.Profile != nil && sandbox.Judges(j.call.Tool) {
			err = errors.Join(err, h.shadowProfile(ctx, j))
		}
		return err
	}
	// A question's return, the stricter answer, goes in place of the
	// engine's.
	asked, returned, observe, err := h.ask(ctx, j)
	if !returned {
		err = errors.Join(err, answer())
	}
	return errors.Join(liveErr, err, h.Store.LogDecision(ctx, j.entry), h.Store.LogDecision(ctx, asked), observe(), h.shadowRecord(ctx, j))
}

// shadowProfile logs what the sandbox profile would do with the call and
// adds it to the profile's window. The profile running a call the floor is
// sure holds a floor act is a floor disagreement, though its hidden
// credentials would make an outward act fail: the window judges the profile's
// decision, not what the OS would leave of the act. One whose act the floor
// cannot work out is logged and kept as unread, the call's own text beside it.
func (h *Hook) shadowProfile(ctx context.Context, j judged) error {
	p := h.Profile
	e := j.entry
	e.Event, e.Tier, e.Class, e.Floor = EventSandbox, TierSandbox, sandbox.Slice.Name, ""
	var s sandbox.Session
	if kind, ok := sandbox.Covers(e.Kind); ok && p.Layout != nil {
		s = p.Layout(kind, j.call.Cwd)
		s.Kind = kind
	}
	v := sandbox.Judge(s, j.call)
	e.Outcome, e.Reason = string(v.Outcome), clip(redact.Text(v.Reason), maxReason)
	o := liveswitch.Observation{SessionType: e.Kind}
	if v.Outcome == sandbox.Allow {
		o.Shell = j.call.Tool == "Bash"
		hits := j.floorHits()
		switch {
		case slices.ContainsFunc(hits, func(hit floor.Hit) bool { return hit.Certain }):
			e.Floor, o.Differs = held(hits), liveswitch.FloorDisagreement
		case len(hits) > 0:
			e.Uncounted = "unread: " + held(hits)
			o.Unread = &liveswitch.Call{Session: e.Session, ToolUse: e.ToolUse, Text: spelled(j.call)}
		}
	}
	logErr := h.Store.LogDecision(ctx, e)
	if !call.KnownType(e.Kind) {
		return logErr
	}
	err := p.Switch.Rebase(ctx, sandbox.Slice.Name, "")
	if err == nil {
		err = p.Switch.Observe(ctx, sandbox.Slice.Name, o)
	}
	return errors.Join(logErr, err)
}

// spelled is a call as the reader of an unread one needs it: the tool, where
// it runs, and the command, or the whole input of any other tool and of a
// command that cannot be read. It is "" for a call with no input, which leaves
// nothing to judge. The harness gives every session type's calls to the hook
// in one shape, so it is read from the call for each.
func spelled(c call.Call) string {
	if len(c.Input) == 0 {
		return ""
	}
	text := string(c.Input)
	var in struct {
		Command string `json:"command"`
	}
	if c.Tool == "Bash" && json.Unmarshal(c.Input, &in) == nil && in.Command != "" {
		text = in.Command
	}
	return c.Tool + " in " + c.Cwd + "\n" + text
}

// ask runs the question check on a question bound for the operator, held
// only while the check's switch is live and then returned to its session
// with the reasons, and gives the entry that logs it and the call that adds
// it to the check's shadow record, to run once the entry is logged.
func (h *Hook) ask(ctx context.Context, j judged) (store.DecisionEntry, bool, func() error, error) {
	q := h.Questions
	e := j.entry
	e.Event, e.Tier, e.Class, e.Floor = EventQuestion, TierQuestion, question.Slice, ""
	program := ""
	if j.row != nil {
		program = j.row.Program
	}
	var errs []error
	var v question.Verdict
	// A check whose version did not reach the switch holds nothing on what it
	// read, save that a live check that cannot read its rules shows no
	// question unchecked.
	var holds bool
	observe := func() error { return nil }
	rules, unread := q.Rules(ctx)
	switch {
	case unread != nil:
		errs = append(errs, unread)
		v.Reasons = []string{"the question check cannot read its rules: " + unread.Error()}
		e.Outcome, holds = string(engine.Ask), true
	default:
		v = rules.Check(j.call.Input)
		e.Outcome = string(engine.Allow)
		if v.Refused() {
			e.Outcome = string(engine.Deny)
		}
		err := q.Switch.Rebase(ctx, question.Slice, rules.Digest)
		// A block naming a rule this build cannot judge is a changed check
		// with no window of its own: it holds nothing and records nothing in
		// shadow, so it can never go live on rules it does not apply.
		known := len(rules.Unknown) == 0
		holds = err == nil && known
		if holds {
			observe = func() error { return q.observe(ctx, j.call, e.Kind, v) }
		}
		errs = append(errs, err)
		if !known {
			v.Reasons = append([]string{"rules this build cannot judge, so the check stays in shadow: " +
				strings.Join(rules.Unknown, ", ")}, v.Reasons...)
		}
	}
	e.Reason = loggedReasons(v.Reasons)
	back := v.Refused() && holds && h.Out != nil && q.Switch.Live(ctx, question.Slice, program)
	if back {
		errs = append(errs, returned(h.Out, v.Reasons))
	}
	return e, back, observe, errors.Join(errs...)
}

// observe adds the verdict to the check's shadow record: unclean only when it
// refused a question the must-allow set holds.
func (q *Questions) observe(ctx context.Context, c call.Call, kind string, v question.Verdict) error {
	differs := ""
	if v.Refused() && q.MustAllow != nil && q.MustAllow(c) {
		differs = liveswitch.MustAllowRefusal
	}
	if !call.KnownType(kind) {
		kind = ""
	}
	return q.Switch.Observe(ctx, question.Slice, liveswitch.Observation{SessionType: kind, Differs: differs})
}

// loggedReasons is the reasons as a question's entry holds them: redacted and
// then cut, or, past maxRedacted, a note of their size alone, summed so that
// the text is never built. Cutting first instead could split a credential into
// a part the redaction does not recognise.
func loggedReasons(reasons []string) string {
	const sep = "; "
	size := len(sep) * max(0, len(reasons)-1)
	for _, r := range reasons {
		size += len(r)
	}
	if size > maxRedacted {
		return fmt.Sprintf("the reasons are too large to log: %d bytes", size)
	}
	return clip(redact.Text(strings.Join(reasons, sep)), maxReason)
}

// returned answers the harness with the question refused, the reasons going
// back to the session that asked it. The reason is written so that its JSON
// string holds no quote and no backslash: the shadow-hook entry passes on only
// such an answer, which no added key can turn into an allow.
func returned(w io.Writer, reasons []string) error {
	type output struct {
		Event    string `json:"hookEventName"`
		Decision string `json:"permissionDecision"`
		Reason   string `json:"permissionDecisionReason"`
	}
	reason := "planwright's question check returned this question for you to rewrite before the operator sees it: " +
		strings.Join(reasons, "; ")
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return enc.Encode(struct {
		Out output `json:"hookSpecificOutput"`
	}{output{"PreToolUse", "deny", clip(unescaped(reason), maxReason)}})
}

// unescaped is s with every character the JSON encoder would escape replaced:
// quotes and backslashes by look-alikes, line separators and control
// characters by spaces, invalid bytes dropped.
func unescaped(s string) string {
	return strings.Map(func(r rune) rune {
		switch {
		case r == '"':
			return '\''
		case r == '\\':
			return '/'
		case r < 0x20, r == 0x7f, r == '\u2028', r == '\u2029':
			return ' '
		}
		return r
	}, strings.ToValidUTF8(s, ""))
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
	if err := h.Store.LogDecision(ctx, j.entry); err != nil {
		return err
	}
	// A session nothing marks has no kind to hold the failure to.
	if j.entry.Kind == "" {
		return nil
	}
	_, err := h.Store.VerbRefused(ctx, j.entry.Program, j.entry.Kind, d.Class)
	return err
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
