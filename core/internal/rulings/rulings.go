// Package rulings reads the operator's rulings on the unread calls their
// reader could not judge, until approval records can carry them: a file on the
// default branch of the repository the release comes from, which only the
// operator's merge changes. It is read from the forge alone, so nothing in a
// checkout, on a branch or behind a repointed remote can pass for one.
package rulings

import (
	"context"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// File is the rulings file: one ruling a line, a call's id and the verdict,
// never the call's text.
const File = "config/live-switch-rulings"

// maxCommits bounds the commits searched for the one that added a ruling.
const maxCommits = 200

// Forge is what reading the rulings asks of the forge.
type Forge interface {
	DefaultBranch(ctx context.Context, repo string) (string, error)
	BranchHead(ctx context.Context, repo, branch string) (string, error)
	File(ctx context.Context, repo, path, ref string) ([]byte, error)
	CommitsTouching(ctx context.Context, repo, path, ref string) ([]string, error)
	PullsFor(ctx context.Context, repo, sha string) ([]forge.Pull, error)
	MergeOf(ctx context.Context, repo, n string) (forge.Merge, bool, error)
}

var line = regexp.MustCompile(`^([0-9a-f]{16}) (` + liveswitch.Harmless + `|` + liveswitch.FloorAct + `|` + liveswitch.Unsure + `)$`)

type ruling struct{ call, verdict string }

// parse reads the file's rulings. Blank lines and those opening with # say
// nothing; any other line, and a call ruled on twice, makes the whole file
// unreadable, so a slip is told rather than skipped.
func parse(body []byte) ([]ruling, error) {
	var out []ruling
	n := 0
	for l := range strings.Lines(string(body)) {
		n++
		l = strings.TrimRight(l, "\r\n")
		if strings.TrimSpace(l) == "" || strings.HasPrefix(l, "#") {
			continue
		}
		m := line.FindStringSubmatch(l)
		if m == nil {
			return nil, fmt.Errorf("rulings: line %d of %s is not a call's id and its verdict", n, File)
		}
		if slices.ContainsFunc(out, func(r ruling) bool { return r.call == m[1] }) {
			return nil, fmt.Errorf("rulings: %s rules on call %s twice", File, m[1])
		}
		out = append(out, ruling{m[1], m[2]})
	}
	return out, nil
}

// Check reports what in the file's text cannot be read as rulings.
func Check(body []byte) error {
	_, err := parse(body)
	return err
}

// Read reads the rulings in force on repo's default branch, each with the time
// its line was merged there. One counts only where the pull request that
// added its line was merged into that branch by the repository's owner, a
// person: any other way in, a direct push included, is left out.
func Read(ctx context.Context, f Forge, repo string) ([]liveswitch.Ruling, error) {
	owner, _, _ := strings.Cut(repo, "/")
	branch, err := f.DefaultBranch(ctx, repo)
	if err != nil {
		return nil, err
	}
	head, err := f.BranchHead(ctx, repo, branch)
	if err != nil {
		return nil, err
	}
	body, err := f.File(ctx, repo, File, head)
	if err != nil {
		return nil, err
	}
	standing, err := parse(body)
	if err != nil || len(standing) == 0 {
		return nil, err
	}
	commits, err := f.CommitsTouching(ctx, repo, File, head)
	if err != nil {
		return nil, err
	}
	if len(commits) > maxCommits {
		return nil, fmt.Errorf("rulings: more than %d commits changed %s, too many to search", maxCommits, File)
	}
	// Walked from the newest, the commit that added a ruling's line is the
	// oldest of the run that holds it.
	added := map[ruling]string{}
	open := slices.Clone(standing)
	for _, sha := range commits {
		if len(open) == 0 {
			break
		}
		body, err := f.File(ctx, repo, File, sha)
		if err != nil {
			return nil, err
		}
		// A version of the file that does not read ends each run there: what
		// stands now was then written again after it.
		held, perr := parse(body)
		if perr != nil {
			held = nil
		}
		open = slices.DeleteFunc(open, func(r ruling) bool { return !slices.Contains(held, r) })
		for _, r := range open {
			added[r] = sha
		}
	}
	merges := map[string]*liveswitch.Ruling{}
	var out []liveswitch.Ruling
	for _, r := range standing {
		sha := added[r]
		if sha == "" {
			continue
		}
		m, seen := merges[sha]
		if !seen {
			if m, err = mergedBy(ctx, f, repo, owner, branch, sha); err != nil {
				return nil, err
			}
			merges[sha] = m
		}
		if m != nil {
			out = append(out, liveswitch.Ruling{Call: r.call, Verdict: r.verdict, Merged: m.Merged, From: m.From})
		}
	}
	return out, nil
}

// mergedBy is the owner's merge that brought sha into branch, nil when there
// is none. A commit that several merges brought in counts by the first of
// them.
func mergedBy(ctx context.Context, f Forge, repo, owner, branch, sha string) (*liveswitch.Ruling, error) {
	pulls, err := f.PullsFor(ctx, repo, sha)
	if err != nil {
		return nil, err
	}
	var first *forge.Merge
	number := ""
	for _, p := range pulls {
		if !p.Merged || p.Base != branch {
			continue
		}
		m, ok, err := f.MergeOf(ctx, repo, p.Number)
		if err != nil {
			return nil, err
		}
		if ok && m.Base == branch && (first == nil || m.At.Before(first.At)) {
			first, number = &m, p.Number
		}
	}
	if first == nil || first.By == "" || !strings.EqualFold(first.By, owner) {
		return nil, nil //nolint:nilnil // no merge of the owner's is an answer, not a failure
	}
	return &liveswitch.Ruling{Merged: first.At, From: "pull request " + number + ", merged by the operator"}, nil
}
