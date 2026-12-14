// Package act runs a typed verb.
package act

import (
	"context"
	"errors"
	"io"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Approval names the record an act rests on.
type Approval struct {
	ID, Act, Target, Commit, Text string
}

// Approvals reads the operator's approval records.
type Approvals interface {
	Use(ctx context.Context, a Approval) error
}

// Check is what the pre-push check holds a push to.
type Check struct {
	Row    *call.Session `json:"row"`
	Intent push.Intent   `json:"intent"`
}

// Pusher runs one push.
type Pusher func(ctx context.Context, remote, refspec string, check Check) error

// Runner holds everything a verb reads or writes.
type Runner struct {
	Row       *call.Session
	Forge     forge.Forge
	Approvals Approvals
	Git       push.Git
	Push      Pusher
	Env       push.Env
	ReadFile  func(path string) ([]byte, error)
	Remote    string
}

// ErrAct is an act that did not complete.
var ErrAct = errors.New("the act did not complete")

const (
	releaseTagged  = "autorelease: tagged"
	releasePending = "autorelease: pending"
)

// Run performs one verb call.
func (r *Runner) Run(context.Context, string, []string) (*verb.Refusal, error) { return nil, nil }

// Digest names a text.
func Digest(string) string { return "" }

// GitIn runs git in dir.
func GitIn(context.Context, string, []string) push.Git {
	return func(string, ...string) (string, error) { return "", nil }
}

func quote(s string) string { return s }

// GitPusher pushes from dir.
func GitPusher(string, []string, []string, io.Writer, io.Writer) Pusher {
	return func(context.Context, string, string, Check) error { return nil }
}

// RefusedError is the pre-push check's refusal.
type RefusedError struct{ Refusal *verb.Refusal }

func (e *RefusedError) Error() string { return "" }

// PrePush is the core's pre-push check.
func PrePush(context.Context, string, []string, io.Reader, push.Git, io.Writer, io.Writer) error {
	return nil
}
