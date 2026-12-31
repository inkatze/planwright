package readiness

import (
	"context"
	"errors"
	"path"
	"strings"
	"sync"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/knobs"
)

// ErrNotItsPull is a session row asked to judge a pull request that is not
// its own: the row leaves its repository or branch unnamed, either differs
// from the pull request's, or the head is in another repository.
var ErrNotItsPull = errors.New("readiness: the session row at the worktree is not the pull request's: its repository or branch differs or is unnamed, or the head is in another repository")

// ErrNoRow is a computation asked for a worktree no session row names.
var ErrNoRow = errors.New("readiness: no session row names the worktree")

// Layer reads the repository layer a ref commits, nil when it commits none.
type Layer func(ctx context.Context) ([]byte, error)

// The settings a repository's readiness reads.
const (
	OperatorFacingKey = "operator_facing_paths"
	HostedReviewKey   = "hosted_review_checks"
	BaseStateKey      = "ready_base_state_checks"
	SpecRootKey       = "spec_root"
)

// Settings reads a repository's readiness settings for the session whose row
// is given: a value the row carries stands, and every other is read from the
// core and adopter layers and the repository layer the default branch
// commits, read once. The judged worktree is never read: its session could
// drop its own approval requirement with an uncommitted edit. The base-state
// checks come from the core and adopter layers alone, and a failed read of
// them excludes nothing.
// The spec root is read from the layers always, and one that cannot be read,
// or is no directory of the repository, names no ledger.
func Settings(ctx context.Context, root string, row *call.Session, read Layer) (Config, error) {
	if row == nil || row.Worktree == "" {
		return Config{}, ErrNoRow
	}
	layer := sync.OnceValues(func() ([]byte, error) { return read(ctx) })
	var lacking []string
	for _, key := range []string{OperatorFacingKey, HostedReviewKey} {
		if _, ok := row.Policy[key]; !ok {
			lacking = append(lacking, key)
		}
	}
	lists := map[string][]string{}
	if len(lacking) > 0 {
		committed, err := layer()
		if err != nil {
			return Config{}, err
		}
		if lists, err = knobs.ListsCommitted(ctx, root, committed, lacking...); err != nil {
			return Config{}, err
		}
	}
	list := func(key string) []string {
		if v, ok := row.Policy[key]; ok {
			return strings.Fields(v)
		}
		return lists[key]
	}
	cfg := Config{OperatorFacingPaths: list(OperatorFacingKey), HostedReviewChecks: list(HostedReviewKey)}
	if base, err := knobs.BaseList(ctx, root, BaseStateKey); err == nil {
		cfg.ExcludedChecks = base
	}
	if committed, err := layer(); err == nil {
		if v, err := knobs.PathCommitted(ctx, root, committed, SpecRootKey); err == nil {
			cfg.SpecRoot = specRoot(v)
		}
	}
	return cfg, ctx.Err()
}

// specRoot is the setting's value as a directory of the repository, specs when
// it is unset, and empty when it names none: an absolute or home path is
// outside it as far as the forge can tell, and so is one that climbs.
func specRoot(v string) string {
	if v == "" {
		return "specs"
	}
	v = path.Clean(v)
	if path.IsAbs(v) || strings.HasPrefix(v, "~") || v == ".." || strings.HasPrefix(v, "../") {
		return ""
	}
	return v
}
