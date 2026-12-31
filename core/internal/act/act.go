// Package act runs a typed verb: it reads the call against its schema and the
// session's row, reads what the act needs from the forge, the repository and
// the approval records, and performs the act, or returns the refusal with its
// path.
package act

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Approval names the record an act rests on and what it must carry.
type Approval struct {
	ID, Act, Target, Commit, Text string
}

// Approvals reads the operator's approval records. Use matches a record and
// spends it; it fails when none matches.
type Approvals interface {
	Use(ctx context.Context, a Approval) error
}

// Pusher runs one push of the repository's refspec to its remote, with the
// pre-push check judging the refs git resolves against check. A refusal of
// its own, before git starts, is a *RefusedError.
type Pusher func(ctx context.Context, remote, refspec string, check Check) error

// Check is what the pre-push check holds a push to.
type Check struct {
	Row    *call.Session `json:"row"`
	Intent push.Intent   `json:"intent"`
	// URL is the push URL the verb checked, as git resolves it.
	URL string `json:"url"`
	// Remote and Home let the check read the remote's settings again: the
	// remote pushed to, and the operator's home the transport check trusts.
	Remote string `json:"remote"`
	Home   string `json:"home"`
}

// Runner holds everything a verb reads or writes. A nil field is a source the
// call cannot reach: a verb that needs it refuses.
type Runner struct {
	// Row is the calling session's row, nil when it has none.
	Row       *call.Session
	Forge     forge.Forge
	Approvals Approvals
	// Git runs git in the session's checkout.
	Git  push.Git
	Push Pusher
	// Env is the call's environment, for the transport check.
	Env push.Env
	// ReadFile reads a file the call names: a body, notes or comments.
	// A session gets ReadUnder over its worktree and scratch.
	ReadFile func(path string) ([]byte, error)
	// Leaves refuses a text that may not leave this host: one that carries a
	// person's words from the request ledger.
	Leaves func(ctx context.Context, text string) error
	// Remote is the remote a push goes to.
	Remote string
	// Host is the forge's host, which the remote's URL must name.
	Host string
	// Succeeded hears of each verb that completed its act; nil hears none.
	Succeeded func(ctx context.Context, verb string) error
}

// ErrAct is an act the verb passed that the forge or git did not complete.
var ErrAct = errors.New("the act did not complete")

const (
	releaseTagged  = "autorelease: tagged"
	releasePending = "autorelease: pending"
)

// Run performs one verb call. It returns the refusal of a call the verb does
// not pass, or an error wrapping ErrAct for an act that failed.
func (r *Runner) Run(ctx context.Context, name string, argv []string) (*verb.Refusal, error) {
	refusal, err := r.run(ctx, name, argv)
	if refusal == nil && err == nil && r.Succeeded != nil {
		err = r.Succeeded(ctx, name)
	}
	return refusal, err
}

func (r *Runner) run(ctx context.Context, name string, argv []string) (*verb.Refusal, error) {
	a, refusal := verb.Parse(name, argv)
	if refusal != nil {
		return refusal, nil
	}
	if refusal := verb.Validate(r.Row, a); refusal != nil {
		return refusal, nil
	}
	if err := r.lacks(a); err != nil {
		return unreadable(name, err), nil
	}
	for _, words := range []string{verb.Title, verb.Description} {
		if a.Has(words) {
			if refusal := r.leaving(ctx, name, a.Get(words)); refusal != nil {
				return refusal, nil
			}
		}
	}
	switch name {
	case verb.Push:
		if a.Has(verb.Tag) {
			return r.pushTag(ctx, a)
		}
		return r.pushBranch(ctx, a)
	case verb.KickoffPublish:
		return r.publish(ctx, a)
	case verb.ReleaseCreate:
		return r.releaseCreate(ctx, a)
	case verb.PRWrite:
		return r.prWrite(ctx, a)
	case verb.PRReview:
		return r.review(ctx, a)
	case verb.ThreadReply:
		return r.reply(ctx, a)
	case verb.Message:
		return r.message(ctx, a)
	case verb.ReadyFlip:
		return nil, r.done(r.Forge.Ready(ctx, a.Get(verb.Repo), a.Get(verb.Pull)))
	case verb.MergeAdmit:
		return r.merge(ctx, a)
	case verb.Record:
		return nil, r.done(r.Forge.Record(ctx, a.Get(verb.Repo), forge.Status{
			SHA: a.Get(verb.SHA), Context: a.Get(verb.Context), State: a.Get(verb.State), Description: a.Get(verb.Description),
		}))
	}
	return verb.Refuse(name, verb.ByVerb, name, "the verb has no act"), nil
}

var (
	errNoForge  = errors.New("the forge cannot be reached")
	errNoPusher = errors.New("the session cannot push")
)

// lacks names a source the call's act needs that the runner does not have.
func (r *Runner) lacks(a verb.Args) error {
	pushes := a.Verb == verb.Push || a.Verb == verb.KickoffPublish
	// Only a branch push reads nothing from the forge.
	branchPush := a.Verb == verb.Push && !a.Has(verb.Tag)
	switch {
	case pushes && r.Push == nil:
		return errNoPusher
	case r.Forge == nil && !branchPush:
		return errNoForge
	}
	return nil
}

func (r *Runner) done(err error) error {
	if err != nil {
		return fmt.Errorf("%w: %w", ErrAct, err)
	}
	return nil
}

// pushed reads a push's outcome: the pusher's refusal before git starts is
// the verb's, and any other failure is an act that did not complete. That
// includes a refusal by the pre-push check, which stops git and reaches here
// as git's failure.
func (r *Runner) pushed(err error) (*verb.Refusal, error) {
	if refused, ok := errors.AsType[*RefusedError](err); ok {
		return refused.Refusal, nil
	}
	return nil, r.done(err)
}

// unreadable refuses an act whose facts the verb could not read: the same
// verb, once they can be.
func unreadable(v string, err error) *verb.Refusal {
	return verb.Refuse(v, verb.ByVerb, v, "what the act rests on could not be read, so it is refused: %v", err)
}

// leaving refuses a call whose text may not leave the host.
func (r *Runner) leaving(ctx context.Context, v string, texts ...string) *verb.Refusal {
	if r.Leaves == nil {
		return unreadable(v, errors.New("the request ledger cannot be read"))
	}
	for _, t := range texts {
		if err := r.Leaves(ctx, t); err != nil {
			return verb.Refuse(v, verb.ByVerb, v, "its text may not leave this host: %v", err)
		}
	}
	return nil
}

// text reads a file the call names, whose text leaves the host.
func (r *Runner) text(ctx context.Context, v, path string) (string, *verb.Refusal) {
	if r.ReadFile == nil {
		return "", unreadable(v, errors.New("no file can be read"))
	}
	b, err := r.ReadFile(path)
	if err != nil {
		return "", unreadable(v, err)
	}
	return string(b), r.leaving(ctx, v, string(b))
}

// Digest is the name an approval record gives the exact text it approves.
func Digest(text string) string {
	sum := sha256.Sum256([]byte(text))
	return "sha256:" + hex.EncodeToString(sum[:])
}

// ReviewDigest names a review's exact text: its body and its comments file,
// "" for none, together.
func ReviewDigest(body, comments string) string { return Digest(body + "\x00" + comments) }

// approved spends the record the call names for the act, whose target names
// the row's repository as the row spells it; a call naming none,
// or one that does not match, is refused with the record as its path.
// A message to a person is the floor's own kind, so its refusal is held by
// the floor; any other act's carries the record as its path.
func (r *Runner) approved(ctx context.Context, a verb.Args, want Approval) *verb.Refusal {
	refuse := func(format string, args ...any) *verb.Refusal {
		if want.Act == verb.Message || want.Act == verb.PRReview {
			return verb.Held(a.Verb, floor.ClassMessage, format, args...)
		}
		return verb.Refuse(a.Verb, verb.ByApproval, want.Act, format, args...)
	}
	if !a.Has(verb.Approval) || r.Approvals == nil {
		return refuse("the act needs an operator approval record for %s", want.Target)
	}
	want.ID = a.Get(verb.Approval)
	if err := r.Approvals.Use(ctx, want); err != nil {
		return refuse("approval record %s does not answer for this act: %v", want.ID, err)
	}
	return nil
}

// mergedRelease reads whether the forge shows a merged pull request carrying
// the release worker's version on the commit sha.
func (r *Runner) mergedRelease(ctx context.Context, v, repo, sha string) *verb.Refusal {
	pulls, err := r.Forge.PullsFor(ctx, repo, sha)
	if err != nil {
		return unreadable(v, err)
	}
	for _, p := range pulls {
		if p.Merged && forge.Carries(p.Title, r.Row.Release) {
			return nil
		}
	}
	return verb.Refuse(v, verb.BySession, call.HeadlessWorker,
		"the forge shows no merged release pull request carrying %s on %s; a release is published once its pull request merges", r.Row.Release, sha)
}

func (r *Runner) releaseCreate(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	repo, tag := a.Get(verb.Repo), a.Get(verb.Tag)
	sha, err := r.Forge.TagCommit(ctx, repo, tag)
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	if refusal := r.mergedRelease(ctx, a.Verb, repo, sha); refusal != nil {
		return refusal, nil
	}
	notes, refusal := r.text(ctx, a.Verb, a.Get(verb.NotesFile))
	if refusal != nil {
		return refusal, nil
	}
	title := tag
	if a.Has(verb.Title) {
		title = a.Get(verb.Title)
	}
	return nil, r.done(r.Forge.Release(ctx, repo, tag, title, notes))
}

func (r *Runner) prWrite(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	repo := a.Get(verb.Repo)
	var body *string
	if a.Has(verb.BodyFile) {
		text, refusal := r.text(ctx, a.Verb, a.Get(verb.BodyFile))
		if refusal != nil {
			return refusal, nil
		}
		body = &text
	}
	if a.Has(verb.Branch) {
		return nil, r.done(r.Forge.OpenPull(ctx, repo, a.Get(verb.Branch), a.Get(verb.Base), a.Get(verb.Title), *body))
	}
	e := forge.Edit{Body: body}
	if a.Has(verb.Title) {
		t := a.Get(verb.Title)
		e.Title = &t
	}
	if a.Has(verb.AddLabel) {
		e.Add = []string{a.Get(verb.AddLabel)}
	}
	if a.Has(verb.RemoveLabel) {
		e.Remove = []string{a.Get(verb.RemoveLabel)}
	}
	if r.Row.Release != "" {
		if refusal := r.releaseRelabel(ctx, a); refusal != nil {
			return refusal, nil
		}
	}
	return nil, r.done(r.Forge.EditPull(ctx, repo, a.Get(verb.Pull), e))
}

// releaseRelabel passes a release worker's one relabel: its version's merged
// release pull request, from pending to tagged.
func (r *Runner) releaseRelabel(ctx context.Context, a verb.Args) *verb.Refusal {
	if a.Get(verb.AddLabel) != releaseTagged || (a.Has(verb.RemoveLabel) && a.Get(verb.RemoveLabel) != releasePending) {
		return verb.Refuse(a.Verb, verb.BySession, call.HeadlessWorker, "a release worker only marks its release pull request tagged")
	}
	p, err := r.Forge.Pull(ctx, a.Get(verb.Repo), a.Get(verb.Pull))
	if err != nil {
		return unreadable(a.Verb, err)
	}
	if !p.Merged || !forge.Carries(p.Title, r.Row.Release) {
		return verb.Refuse(a.Verb, verb.BySession, call.HeadlessWorker, "pull request %s is not the merged release pull request of %s", a.Get(verb.Pull), r.Row.Release)
	}
	return nil
}

func (r *Runner) review(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	repo, n := a.Get(verb.Repo), a.Get(verb.Pull)
	body, refusal := r.text(ctx, a.Verb, a.Get(verb.BodyFile))
	if refusal != nil {
		return refusal, nil
	}
	var comments json.RawMessage
	if a.Has(verb.Comments) {
		text, refusal := r.text(ctx, a.Verb, a.Get(verb.Comments))
		if refusal != nil {
			return refusal, nil
		}
		bodies := commentList(text)
		if len(bodies) == 0 {
			return verb.Refuse(a.Verb, verb.ByVerb, a.Verb, "the comments file is not a list of review comments"), nil
		}
		if refusal := r.leaving(ctx, a.Verb, bodies...); refusal != nil {
			return refusal, nil
		}
		comments = json.RawMessage(text)
	}
	if n != r.Row.PR {
		p, err := r.Forge.Pull(ctx, repo, n)
		if err != nil {
			return unreadable(a.Verb, err), nil
		}
		if !p.Automated {
			if refusal := r.approved(ctx, a, Approval{Act: verb.PRReview, Target: r.Row.Repo + "#" + n, Text: ReviewDigest(body, string(comments))}); refusal != nil {
				return refusal, nil
			}
		}
	}
	return nil, r.done(r.Forge.Review(ctx, repo, n, body, comments))
}

// commentList gives the bodies of a list of review comments, each with a path
// and a body, the shape the forge takes, and none for any other text.
func commentList(text string) []string {
	var list []map[string]any
	if json.Unmarshal([]byte(text), &list) != nil {
		return nil
	}
	var out []string
	for _, c := range list {
		path, _ := c["path"].(string)
		body, _ := c["body"].(string)
		if path == "" || body == "" {
			return nil
		}
		out = append(out, body)
	}
	return out
}

func (r *Runner) reply(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	body, refusal := r.text(ctx, a.Verb, a.Get(verb.BodyFile))
	if refusal != nil {
		return refusal, nil
	}
	t, err := r.Forge.Thread(ctx, a.Get(verb.Thread))
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	if !strings.EqualFold(t.Repo, a.Get(verb.Repo)) || t.Pull != a.Get(verb.Pull) {
		return verb.Refuse(a.Verb, verb.BySession, call.HeadlessWorker, "the thread is not on this session's pull request"), nil
	}
	if len(t.People) > 0 {
		target := r.Row.Repo + "#" + t.Pull + ":" + strings.Join(t.People, ",")
		if refusal := r.approved(ctx, a, Approval{Act: verb.Message, Target: target, Text: Digest(body)}); refusal != nil {
			return refusal, nil
		}
	}
	return nil, r.done(r.Forge.Reply(ctx, a.Get(verb.Thread), body))
}

func (r *Runner) message(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	repo, issue, to := a.Get(verb.Repo), a.Get(verb.Issue), a.Get(verb.To)
	body, refusal := r.text(ctx, a.Verb, a.Get(verb.BodyFile))
	if refusal != nil {
		return refusal, nil
	}
	if !verb.Automated(to) {
		if refusal := r.approved(ctx, a, Approval{Act: verb.Message, Target: r.Row.Repo + "#" + issue + ":" + to, Text: Digest(body)}); refusal != nil {
			return refusal, nil
		}
	}
	return nil, r.done(r.Forge.Comment(ctx, repo, issue, "@"+to+" "+body))
}

func (r *Runner) merge(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	p, err := r.Forge.Pull(ctx, a.Get(verb.Repo), a.Get(verb.Pull))
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	if !p.Open || p.Draft || p.Head != r.Row.Branch {
		return verb.Refuse(a.Verb, verb.ByVerb, verb.ReadyFlip, "pull request %s is not this session's open, ready pull request", p.Number), nil
	}
	return nil, r.done(r.Forge.Merge(ctx, a.Get(verb.Repo), p.Number, "squash", p.HeadSHA))
}
