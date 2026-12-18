// Package forge is what the verbs read from and write to the forge: a pull
// request's state, the rules on a branch, and each outward act, one call
// apiece with fixed arguments.
package forge

import (
	"context"
	"encoding/json"
	"regexp"
)

// Pull is a pull request as the forge has it.
type Pull struct {
	Number string
	Author string
	// Automated: the forge says the author is a bot.
	Automated bool
	Draft     bool
	Open      bool
	Merged    bool
	Head      string
	HeadSHA   string
	Base      string
	Title     string
	Labels    []string
}

// Thread is a review thread: the pull request it is on and the people who
// wrote in it, automated accounts left out.
type Thread struct {
	Repo   string
	Pull   string
	People []string
}

// Rules are the holds the forge keeps on a branch.
type Rules struct {
	// DirectPush: a change reaches the branch only through a pull request.
	DirectPush bool
	ForcePush  bool
	Deletion   bool
}

// Missing names the holds the rules lack.
func (r Rules) Missing() []string {
	var out []string
	for _, h := range []struct {
		held bool
		name string
	}{{r.DirectPush, "a direct push"}, {r.ForcePush, "a force-push"}, {r.Deletion, "a deletion"}} {
		if !h.held {
			out = append(out, h.name)
		}
	}
	return out
}

// Edit is a change to a pull request; a nil field is left as it is.
type Edit struct {
	Title  *string
	Body   *string
	Add    []string
	Remove []string
}

// Status is one of planwright's records on a commit.
type Status struct {
	SHA, Context, State, Description string
}

// Forge is the forge as the verbs use it.
type Forge interface {
	Pull(ctx context.Context, repo, number string) (Pull, error)
	// PullsFor lists the pull requests a commit belongs to.
	PullsFor(ctx context.Context, repo, sha string) ([]Pull, error)
	// TagCommit resolves a tag on the forge to its commit.
	TagCommit(ctx context.Context, repo, tag string) (string, error)
	Thread(ctx context.Context, id string) (Thread, error)
	DefaultBranch(ctx context.Context, repo string) (string, error)
	Rules(ctx context.Context, repo, branch string) (Rules, error)

	OpenPull(ctx context.Context, repo, head, base, title, body string) error
	EditPull(ctx context.Context, repo, number string, e Edit) error
	// Review posts a comment review: its body and, when given, its inline
	// comments.
	Review(ctx context.Context, repo, number, body string, comments json.RawMessage) error
	Ready(ctx context.Context, repo, number string) error
	Merge(ctx context.Context, repo, number, method, head string) error
	Reply(ctx context.Context, thread, body string) error
	Comment(ctx context.Context, repo, issue, body string) error
	Record(ctx context.Context, repo string, s Status) error
	Release(ctx context.Context, repo, tag, title, notes string) error
}

// Carries reports whether a release pull request's title names the version
// as a whole word, with or without a leading v.
func Carries(title, version string) bool {
	if version == "" {
		return false
	}
	re, err := regexp.Compile(`(?:^|[^0-9A-Za-z.+_-])v?` + regexp.QuoteMeta(version) + `(?:$|[^0-9A-Za-z.+_-]|\.(?:$|[^0-9A-Za-z]))`)
	return err == nil && re.MatchString(title)
}
