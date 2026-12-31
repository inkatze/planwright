// Package call holds the engine's inputs: one tool call and the session that
// made it.
package call

import (
	"encoding/json"
	"slices"
)

// Call is one tool call as the harness delivers it.
type Call struct {
	Tool  string          `json:"tool"`
	Input json.RawMessage `json:"input"`
	Cwd   string          `json:"cwd,omitempty"`
	// Paths maps a path the call writes, as floor.WriteTargets names it, to
	// where it really lands. The caller resolves links, so judging a call
	// reads no disk; a write with no entry is unresolved.
	Paths map[string]string `json:"paths,omitempty"`
	// Targets maps an addressee a messaging call names to what the caller
	// placed it as: TargetAttended, TargetOperator or TargetSession. An
	// addressee with no entry is unplaced.
	Targets map[string]string `json:"targets,omitempty"`
	// Posters are the logins that have posted in the thread a reply goes
	// to, as the caller read them; nil when unread.
	Posters []string `json:"posters,omitempty"`
}

// What a messaging call's addressee was placed as.
const (
	TargetAttended = "attended"
	TargetOperator = "operator"
	TargetSession  = "session"
)

// Session types the engine knows. A row carrying any other value is unknown
// and asks.
const (
	HeadlessWorker = "headless-worker"
	TmuxSession    = "tmux-session"
	Tower          = "tower"
	MissionControl = "mission-control"
	Subagent       = "subagent"
)

// Session is the store row of the session that made the call.
type Session struct {
	ID        string   `json:"id"`
	Type      string   `json:"type"`
	Program   string   `json:"program,omitempty"`
	Owner     string   `json:"owner,omitempty"`
	Unit      string   `json:"unit,omitempty"`
	Branch    string   `json:"branch,omitempty"`
	PR        string   `json:"pr,omitempty"`
	Worktree  string   `json:"worktree,omitempty"`
	Protected []string `json:"protected,omitempty"`
	// Scratch is the scratch directory the session's launch record gave it.
	Scratch string `json:"scratch,omitempty"`
	// Repo is the forge repository the session works in, as owner/name.
	Repo string `json:"repo,omitempty"`
	// Release is the version a release worker's launch record names; empty
	// for every other session.
	Release string `json:"release,omitempty"`
	// Policy holds the session's policy values, knob to value, as resolved
	// for it at launch. A knob it does not name is judged at its default.
	Policy map[string]string `json:"policy,omitempty"`
}

var types = [...]string{HeadlessWorker, TmuxSession, Tower, MissionControl, Subagent}

// Types lists the session types the engine decides for, as the caller's own
// copy.
func Types() []string { return slices.Clone(types[:]) }

// KnownType reports whether t is a session type the engine decides for.
func KnownType(t string) bool { return slices.Contains(types[:], t) }
