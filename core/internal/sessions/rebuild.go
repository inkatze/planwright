package sessions

import (
	"context"
	"errors"
	"fmt"
	"slices"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/store"
)

// Rebuild fills an empty store from what is kept outside it: the exports and
// the decision log of the store directory at From, the worker registry, each
// worker's worktree and the forge.
type Rebuild struct {
	Store *store.Store
	From  string
	// Sync takes in the registry's lines, and names the ones it could not.
	Sync  func(context.Context, ...string) ([]string, error)
	Trees *Trees
	// Host is the forge's, and Pulls lists the pull requests a commit there
	// belongs to.
	Host  string
	Pulls func(ctx context.Context, repo, sha string) ([]forge.Pull, error)
}

// Run rebuilds the store. A worker that could not be rebuilt whole does not
// stop the others: the error names it.
func (r *Rebuild) Run(ctx context.Context) error {
	if err := r.Store.Restore(ctx, r.From); err != nil {
		return err
	}
	unread, err := r.Sync(ctx)
	if err != nil {
		return err
	}
	var errs []error
	for _, id := range unread {
		errs = append(errs, fmt.Errorf("the registry's line of %s could not be read", id))
	}
	for _, state := range []string{store.ShadowState, store.LiveState} {
		workers, err := r.Store.Workers(ctx, state)
		if err != nil {
			return err
		}
		for _, w := range workers {
			if err := r.place(ctx, w); err != nil {
				errs = append(errs, fmt.Errorf("the worktree of %s: %w", w.ID, err))
			}
		}
	}
	return errors.Join(errs...)
}

// place writes where a worker works. A worker whose worktree is gone, or is
// none of its own, has nothing to write.
func (r *Rebuild) place(ctx context.Context, w store.Worker) error {
	dir := worktreeOf(w)
	if dir == "" {
		return nil
	}
	at, err := r.Trees.stands(ctx, dir)
	if err != nil || at == nil {
		return err
	}
	where := store.Place{Worktree: at.dir, Branch: at.branch}
	if repo, ok := push.Repo(at.url, r.Host); ok {
		where.Repo = repo
		pulls, err := r.Pulls(ctx, where.Repo, at.head)
		if err != nil {
			return errors.Join(err, r.Store.PlaceWorker(ctx, w.ID, where))
		}
		if i := slices.IndexFunc(pulls, func(p forge.Pull) bool { return p.Open && p.Head == at.branch }); i >= 0 {
			where.PR = pulls[i].Number
		}
	}
	return r.Store.PlaceWorker(ctx, w.ID, where)
}
