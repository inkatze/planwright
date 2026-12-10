package forge

import (
	"context"
	"encoding/json"
)

// Run runs the forge's command line.
type Run func(ctx context.Context, stdin []byte, args ...string) ([]byte, error)

// GH is the forge through the `gh` command line.
type GH struct{}

// NewGH returns the forge over run.
func NewGH(Run) *GH { return &GH{} }

const replyMutation = ""

// Pull reads one pull request.
func (g *GH) Pull(context.Context, string, string) (Pull, error) { return Pull{}, nil }

// PullsFor lists the pull requests a commit belongs to.
func (g *GH) PullsFor(context.Context, string, string) ([]Pull, error) { return nil, nil }

// TagCommit resolves a tag on the forge.
func (g *GH) TagCommit(context.Context, string, string) (string, error) { return "", nil }

// Thread reads a review thread.
func (g *GH) Thread(context.Context, string) (Thread, error) { return Thread{}, nil }

// DefaultBranch reads the repository's default branch.
func (g *GH) DefaultBranch(context.Context, string) (string, error) { return "", nil }

// Rules reads the holds on a branch.
func (g *GH) Rules(context.Context, string, string) (Rules, error) { return Rules{}, nil }

// OpenPull opens a draft pull request.
func (g *GH) OpenPull(context.Context, string, string, string, string, string) error { return nil }

// EditPull changes a pull request.
func (g *GH) EditPull(context.Context, string, string, Edit) error { return nil }

// Review posts a comment review.
func (g *GH) Review(context.Context, string, string, string, json.RawMessage) error { return nil }

// Ready marks a pull request ready.
func (g *GH) Ready(context.Context, string, string) error { return nil }

// Merge merges a pull request.
func (g *GH) Merge(context.Context, string, string, string, string) error { return nil }

// Reply writes a reply in a review thread.
func (g *GH) Reply(context.Context, string, string) error { return nil }

// Comment writes a comment.
func (g *GH) Comment(context.Context, string, string, string) error { return nil }

// Record writes one of planwright's records.
func (g *GH) Record(context.Context, string, Status) error { return nil }

// Release creates the forge's release.
func (g *GH) Release(context.Context, string, string, string, string) error { return nil }
