package push

import (
	"errors"
	"fmt"
	"path"
	"slices"
	"sort"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Git runs one git command in the repository and returns what it printed.
type Git func(stdin string, args ...string) (string, error)

// Publish is what a spec branch's commits hold, read for the publish of a
// head onto the branch the forge has.
type Publish struct {
	Branch string
	// Head is the commit to push, Forge the branch's head on the forge (Zero
	// when it has none) and Default the default branch's tip there.
	Head, Forge, Default string
	// FastForward: Head descends from Forge.
	FastForward bool
	// DefaultHere: the repository holds Default. Merged: Head descends from it.
	DefaultHere, Merged bool
	// The spec's directory, as one whole, under each of the three commits; ""
	// is a commit with no such folder.
	Dir, ForgeDir, DefaultDir string
	// Built: DefaultDir is the directory at some commit reachable from Forge.
	Built bool
	// Outside lists the paths outside the directory that differ under Head
	// from that path both under Forge and under Default.
	Outside []string
}

// Facts reads a publish's facts from the repository's objects. dir is the
// spec's folder, a clean path relative to the repository's root.
func Facts(git Git, branch, dir, head, forge, def string) (Publish, error) {
	p := Publish{Branch: branch, Head: head, Forge: forge, Default: def}
	if dir == "" || path.Clean(dir) != dir || path.IsAbs(dir) || dir == "." || strings.HasPrefix(dir, "../") ||
		strings.HasPrefix(dir, "-") || strings.ContainsFunc(dir, unicode.IsControl) {
		return p, fmt.Errorf("%q is not a spec's folder", dir)
	}
	for _, sha := range []string{head, forge, def} {
		if !objectName.MatchString(sha) {
			return p, fmt.Errorf("%q is not a commit's name", sha)
		}
	}
	if zero(forge) {
		return p, nil
	}
	ids, err := identities(git, []string{head + "^{commit}", forge + "^{commit}", def + "^{commit}", head + ":" + dir, forge + ":" + dir, def + ":" + dir})
	if err != nil {
		return p, err
	}
	if ids[0] == "" || ids[1] == "" {
		return p, errors.New("the repository does not hold the commit to push or the branch's head on the forge")
	}
	p.DefaultHere = ids[2] != ""
	p.Dir, p.ForgeDir, p.DefaultDir = ids[3], ids[4], ids[5]
	if p.FastForward, err = within(git, forge, head); err != nil || !p.FastForward || !p.DefaultHere {
		return p, err
	}
	if p.Merged, err = within(git, def, head); err != nil {
		return p, err
	}
	if p.Built, err = built(git, forge, dir, p.ForgeDir, p.DefaultDir); err != nil {
		return p, err
	}
	p.Outside, err = outside(git, dir, head, forge, def)
	return p, err
}

// identities resolves each name to its object's type and name, "" for one
// the repository does not hold.
func identities(git Git, names []string) ([]string, error) {
	out, err := git(strings.Join(names, "\n")+"\n", "cat-file", "--batch-check=%(objecttype) %(objectname)")
	if err != nil {
		return nil, fmt.Errorf("reading the repository's objects: %w", err)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	if len(lines) != len(names) {
		return nil, errors.New("reading the repository's objects: git answered for another number of names than it was asked")
	}
	for i, l := range lines {
		if strings.HasSuffix(l, " missing") {
			lines[i] = ""
		}
	}
	return lines, nil
}

// within reports whether every commit reachable from old is reachable from
// tip.
func within(git Git, old, tip string) (bool, error) {
	out, err := git("", "rev-list", "--count", old, "^"+tip)
	if err != nil {
		return false, fmt.Errorf("reading the history: %w", err)
	}
	return strings.TrimSpace(out) == "0", nil
}

// built reports whether want is the spec's directory at some commit
// reachable from forge.
func built(git Git, forge, dir, forgeDir, want string) (bool, error) {
	if want == forgeDir {
		return true, nil
	}
	out, err := git("", "rev-list", forge)
	if err != nil {
		return false, fmt.Errorf("reading the history: %w", err)
	}
	commits := strings.Fields(out)
	for i, c := range commits {
		commits[i] = c + ":" + dir
	}
	ids, err := identities(git, commits)
	if err != nil {
		return false, err
	}
	return slices.Contains(ids, want), nil
}

// outside lists the paths outside dir that differ under head from both
// other commits.
func outside(git Git, dir, head, forge, def string) ([]string, error) {
	differs := func(from string) (map[string]bool, error) {
		out, err := git("", "diff-tree", "-r", "--no-renames", "--name-only", "-z", from, head)
		if err != nil {
			return nil, fmt.Errorf("comparing the commits: %w", err)
		}
		set := map[string]bool{}
		for p := range strings.SplitSeq(out, "\x00") {
			if p != "" && p != dir && !strings.HasPrefix(p, dir+"/") {
				set[p] = true
			}
		}
		return set, nil
	}
	fromForge, err := differs(forge)
	if err != nil {
		return nil, err
	}
	fromDefault, err := differs(def)
	if err != nil {
		return nil, err
	}
	var both []string
	for p := range fromForge {
		if fromDefault[p] {
			both = append(both, p)
		}
	}
	sort.Strings(both)
	return both, nil
}

// JudgePublish passes, with no record, a fast-forward that brings the default
// branch's tip onto a spec branch already on the forge, for the session whose
// row names the branch. A refusal that only a new sign-off answers carries
// the sign-off record as its path; one the session repairs carries the verb.
func JudgePublish(row *call.Session, p Publish) *verb.Refusal {
	const v = verb.KickoffPublish
	signOff := func(format string, args ...any) *verb.Refusal {
		return verb.Refuse(v, verb.ByApproval, v, format+"; the push rests on a sign-off record for this branch and commit", args...)
	}
	repair := func(format string, args ...any) *verb.Refusal {
		return verb.Refuse(v, verb.ByVerb, v, format, args...)
	}
	switch {
	case row == nil || row.ID == "" || !call.KnownType(row.Type):
		return verb.Refuse(v, verb.BySession, call.HeadlessWorker, "the session has no readable row")
	case row.Branch == "" || row.Branch != p.Branch:
		return verb.Refuse(v, verb.BySession, call.HeadlessWorker, "only the session whose row names %s brings the default branch onto it", p.Branch)
	case zero(p.Forge):
		return signOff("%s is not on the forge yet", p.Branch)
	case !p.FastForward:
		return verb.Held(v, floor.ClassBranch, "the push would rewrite %s on the forge", p.Branch)
	case p.Head == p.Forge:
		return nil
	case p.Dir != p.ForgeDir:
		return signOff("the spec's files under the pushed commit are not the ones %s holds on the forge", p.Branch)
	case !p.DefaultHere || !p.Merged:
		return repair("the pushed commit does not hold the default branch's tip as the forge has it; merge that tip and publish again")
	case len(p.Outside) > 0:
		return repair("%s differs, outside the spec's folder, from both the branch on the forge and the default branch; take the default branch's side and carry the change on another branch", p.Outside[0])
	case !p.Built:
		return signOff("the default branch holds a version of the spec that no commit of %s on the forge holds, so keeping the signed text would drop it", p.Branch)
	}
	return nil
}
