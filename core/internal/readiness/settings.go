package readiness

import (
	"context"
	"errors"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/knobs"
)

// ErrNotItsPull is a session row asked to judge a pull request that is not
// its own: the row leaves its repository or branch unnamed, either differs
// from the pull request's, or the head is in another repository.
var ErrNotItsPull = errors.New("readiness: the session row at the worktree is not the pull request's: its repository or branch differs or is unnamed, or the head is in another repository")

// ErrNoRow is a computation asked for with no session row to read its
// settings from.
var ErrNoRow = errors.New("readiness: no session row names a worktree to read the settings from")

// Layer reads the repository layer a ref commits, nil when it commits none.
type Layer func(ctx context.Context) ([]byte, error)

// The settings a repository's readiness reads.
const (
	OperatorFacingKey = "operator_facing_paths"
	HostedReviewKey   = "hosted_review_checks"
	BaseStateKey      = "ready_base_state_checks"
)

// Settings reads a repository's readiness settings for the session whose row
// is given: a value the row carries stands, and every other is read from the
// core and adopter layers and the repository layer the pull request's base
// ref commits, which layer reads only when a value is not on the row. The
// judged worktree is never read: its session could drop its own approval
// requirement with an uncommitted edit. The base-state checks come from the
// core and adopter layers alone, and a failed read of them excludes nothing.
func Settings(ctx context.Context, root string, row *call.Session, layer Layer) (Config, error) {
	if row == nil || row.Worktree == "" {
		return Config{}, ErrNoRow
	}
	var lacking []string
	for _, key := range []string{OperatorFacingKey, HostedReviewKey} {
		if _, ok := row.Policy[key]; !ok {
			lacking = append(lacking, key)
		}
	}
	read := map[string][]string{}
	if len(lacking) > 0 {
		committed, err := layer(ctx)
		if err != nil {
			return Config{}, err
		}
		if read, err = knobs.ListsCommitted(ctx, root, committed, lacking...); err != nil {
			return Config{}, err
		}
	}
	list := func(key string) []string {
		if v, ok := row.Policy[key]; ok {
			return strings.Fields(v)
		}
		return read[key]
	}
	cfg := Config{OperatorFacingPaths: list(OperatorFacingKey), HostedReviewChecks: list(HostedReviewKey)}
	if base, err := knobs.BaseList(ctx, root, BaseStateKey); err == nil {
		cfg.ExcludedChecks = base
	}
	return cfg, ctx.Err()
}
