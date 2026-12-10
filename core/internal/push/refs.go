// Package push judges a push by what git resolved, never by how the command
// was spelled: the ref updates a pre-push check receives, the settings that
// redirect the transport by where they are read from, and the publish of a
// spec branch by what its commits hold.
package push

import (
	"bufio"
	"fmt"
	"io"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Zero is the object name git gives a ref that does not exist.
const Zero = "0000000000000000000000000000000000000000"

var objectName = regexp.MustCompile(`^(?:[0-9a-f]{40}|[0-9a-f]{64})$`)

func zero(sha string) bool { return strings.Trim(sha, "0") == "" }

// Update is one ref a push moves, as git hands it to a pre-push check.
type Update struct {
	LocalRef, LocalSHA, RemoteRef, RemoteSHA string
}

// Deletes reports whether the update removes the ref on the remote.
func (u Update) Deletes() bool { return zero(u.LocalSHA) }

// Creates reports whether the ref is new on the remote.
func (u Update) Creates() bool { return zero(u.RemoteSHA) }

// ParseUpdates reads a pre-push check's input: one update a line, as
// `<local ref> <local object> <remote ref> <remote object>`.
func ParseUpdates(r io.Reader) ([]Update, error) {
	var out []Update
	lines := bufio.NewScanner(r)
	for lines.Scan() {
		f := strings.Split(lines.Text(), " ")
		if len(f) != 4 || f[0] == "" || f[2] == "" || !objectName.MatchString(f[1]) || !objectName.MatchString(f[3]) {
			return nil, fmt.Errorf("not a ref update: %q", lines.Text())
		}
		out = append(out, Update{LocalRef: f[0], LocalSHA: f[1], RemoteRef: f[2], RemoteSHA: f[3]})
	}
	if err := lines.Err(); err != nil {
		return nil, fmt.Errorf("reading the ref updates: %w", err)
	}
	return out, nil
}

// Intent is what the verb set out to push: its one branch or its one tag,
// and, where the verb read them beforehand, the commit it sends and the one
// it found on the remote.
type Intent struct {
	Verb   string
	Branch string
	Tag    string
	Head   string
	Remote string
}

// Ancestry reports whether tip descends from old.
type Ancestry func(old, tip string) (bool, error)

// Judge holds every update of a push to the session's row and the verb's
// intent. One refused update refuses the push, an act the floor holds first.
func Judge(row *call.Session, in Intent, ups []Update, descends Ancestry) *verb.Refusal {
	if row == nil || row.ID == "" || !call.KnownType(row.Type) {
		return verb.Refuse(in.Verb, verb.BySession, call.HeadlessWorker, "the session has no readable row")
	}
	var first *verb.Refusal
	for _, u := range ups {
		r := judge(row, in, u, descends)
		if r != nil && r.Kind != "" {
			return r
		}
		if first == nil {
			first = r
		}
	}
	return first
}

func judge(row *call.Session, in Intent, u Update, descends Ancestry) *verb.Refusal {
	if tag, ok := strings.CutPrefix(u.RemoteRef, "refs/tags/"); ok {
		return judgeTag(row, in, u, tag)
	}
	name, ok := strings.CutPrefix(u.RemoteRef, "refs/heads/")
	if !ok {
		return verb.Refuse(in.Verb, verb.ByVerb, verb.Push, "%s is neither a branch nor a release's tag, and the push verb sends nothing else", u.RemoteRef)
	}
	if rewrites(u, descends) {
		if row.Branch != "" && name == row.Branch && !verb.Protected(row, name) {
			return verb.Refuse(in.Verb, verb.BySession, call.Tower, "a rewrite or deletion of the unit's own branch is not this verb's; the tower's force-push takes it")
		}
		return verb.Held(in.Verb, floor.ClassBranch, "the push would rewrite or delete %s on the forge", name)
	}
	if in.Branch == "" || name != in.Branch {
		if r := foreign(row, in.Verb, name); r != nil {
			return r
		}
		return verb.Refuse(in.Verb, verb.ByVerb, verb.Push, "%s is not what the verb set out to push", name)
	}
	if in.Verb != verb.KickoffPublish {
		if r := foreign(row, in.Verb, name); r != nil {
			return r
		}
	} else if !verb.SpecBranch(name) {
		return foreign(row, in.Verb, name)
	}
	return pinned(in, u)
}

// rewrites reports a deletion, or an update the remote's commit is not an
// ancestor of. Ancestry that cannot be read counts as a rewrite.
func rewrites(u Update, descends Ancestry) bool {
	if u.Deletes() {
		return true
	}
	if u.Creates() {
		return false
	}
	ok, err := descends(u.RemoteSHA, u.LocalSHA)
	return err != nil || !ok
}

// foreign refuses a destination that is not the unit branch the row names,
// with where its change goes instead; the row's own unit branch passes.
func foreign(row *call.Session, v, name string) *verb.Refusal {
	switch {
	case verb.SpecBranch(name):
		return verb.Refuse(v, verb.ByVerb, verb.KickoffPublish, "%s is a spec branch, which only the kickoff publish pushes, and only as its own", name)
	case verb.Protected(row, name):
		return verb.Refuse(v, verb.ByVerb, verb.PRWrite, "%s is protected: a change reaches it through a pull request", name)
	case row.Branch == "" || name != row.Branch:
		return verb.Refuse(v, verb.BySession, call.HeadlessWorker, "%s is not the branch this session's row names", name)
	}
	return nil
}

// pinned holds the update to the commits the verb read before it pushed, so
// nothing that moved in between is sent unjudged.
func pinned(in Intent, u Update) *verb.Refusal {
	if in.Head != "" && u.LocalSHA != in.Head {
		return verb.Refuse(in.Verb, verb.ByVerb, in.Verb, "the commit git would send to %s is not the one the verb judged", u.RemoteRef)
	}
	if in.Remote != "" && u.RemoteSHA != in.Remote {
		return verb.Refuse(in.Verb, verb.ByVerb, in.Verb, "%s moved on the forge after the verb judged it", u.RemoteRef)
	}
	return nil
}

// judgeTag passes one push of a tag: a release worker's, of the version its
// launch record names, new on the forge.
func judgeTag(row *call.Session, in Intent, u Update, tag string) *verb.Refusal {
	const who = "only a release worker, launched for the release it publishes, pushes a tag, and only that version's"
	switch {
	case u.Deletes() || !u.Creates():
		return verb.Refuse(in.Verb, verb.BySession, call.HeadlessWorker, "the tag %s is on the forge already, and a tag there is neither moved nor deleted; %s", tag, who)
	case row.Type != call.HeadlessWorker || row.Release == "" || tag != "v"+row.Release:
		return verb.Refuse(in.Verb, verb.BySession, call.HeadlessWorker, "%s", who)
	case in.Verb != verb.Push || in.Tag == "" || tag != in.Tag:
		return verb.Refuse(in.Verb, verb.ByVerb, verb.Push, "the tag %s is not what the verb set out to push", tag)
	}
	return pinned(in, u)
}
