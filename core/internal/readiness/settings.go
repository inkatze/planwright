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

// The settings a repository's readiness reads.
const (
	OperatorFacingKey = "operator_facing_paths"
	HostedReviewKey   = "hosted_review_checks"
	BaseStateKey      = "ready_base_state_checks"
)

// Settings reads a repository's readiness settings for the session whose row
// is given: a value the row carries stands, and every other is read from the
// core and adopter layers and layer, the repository layer the pull request's
// base ref commits. The judged worktree is never read: its session could
// drop its own approval requirement with an uncommitted edit. The
// base-state checks come from the core and adopter layers alone, and a
// failed read of them excludes nothing.
func Settings(ctx context.Context, root string, row *call.Session, layer []byte) (Config, error) {
	if row == nil || row.Worktree == "" {
		return Config{}, ErrNoRow
	}
	list := func(key string) ([]string, error) {
		if v, ok := row.Policy[key]; ok {
			return strings.Fields(v), nil
		}
		return knobs.ListCommitted(ctx, root, layer, key)
	}
	var cfg Config
	var err error
	if cfg.OperatorFacingPaths, err = list(OperatorFacingKey); err != nil {
		return Config{}, err
	}
	if cfg.HostedReviewChecks, err = list(HostedReviewKey); err != nil {
		return Config{}, err
	}
	if base, err := knobs.BaseList(ctx, root, BaseStateKey); err == nil {
		cfg.ExcludedChecks = base
	}
	return cfg, ctx.Err()
}
