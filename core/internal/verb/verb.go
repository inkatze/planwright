// Package verb holds the typed verbs: the fixed argument schema of each
// outward act, the match of its identifiers against the session's row, and
// the refusal a verb or the engine returns, with the path it carries.
package verb

import "github.com/inkatze/planwright/core/internal/call"

// The typed verbs, one per outward act.
const (
	Push           = "push"
	KickoffPublish = "kickoff-publish"
	PRWrite        = "pr-write"
	PRReview       = "pr-review"
	ReadyFlip      = "ready-flip"
	MergeAdmit     = "merge-admit"
	ThreadReply    = "thread-reply"
	Message        = "message"
	Record         = "record"
	ReleaseCreate  = "release-create"
)

// Args are one call's arguments, read against its verb's schema.
type Args struct {
	Verb string
	vals map[string]string
}

// Names lists the verbs, sorted.
func Names() []string { return nil }

// Known reports whether name is a verb the core has.
func Known(string) bool { return false }

// Parse reads argv against the verb's fixed schema.
func Parse(verb string, _ []string) (Args, *Refusal) { return Args{Verb: verb}, nil }

// Validate holds a parsed call's identifiers to the session's row.
func Validate(*call.Session, Args) *Refusal { return nil }
