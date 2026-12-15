package act

import (
	"context"
	"errors"
	"os/exec"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

// remote reads the push's remote: its settings, held to the transport check,
// and its URL, held to the row's repository. It returns the push URL git
// resolves, which the pre-push check holds git's own to.
func (r *Runner) remote(v string) (string, *verb.Refusal) {
	if r.Git == nil {
		return "", unreadable(v, errNoGit)
	}
	out, err := r.Git("", "config", "--list", "--show-scope", "--show-origin", "-z")
	if err != nil {
		return "", unreadable(v, err)
	}
	settings, err := push.ParseSettings(out)
	if err != nil {
		return "", unreadable(v, err)
	}
	if refusal := push.Transport(v, r.Remote, settings, r.Env); refusal != nil {
		return "", refusal
	}
	url := ""
	for _, s := range settings {
		if s.Key == "remote."+r.Remote+".url" {
			url = s.Value
		}
	}
	if !push.Names(url, r.Host, r.Row.Repo) {
		return "", verb.Refuse(v, verb.BySession, call.HeadlessWorker, "the remote %s is not the repository this session's row names", r.Remote)
	}
	resolved, err := r.Git("", "remote", "get-url", "--push", "--all", r.Remote)
	if err != nil {
		return "", unreadable(v, err)
	}
	urls := push.URLs(resolved)
	if len(urls) != 1 {
		return "", verb.Refuse(v, verb.ByVerb, v, "git would push to the remote %s at %d URLs; the same verb pushes once it has exactly one", r.Remote, len(urls))
	}
	return urls[0], nil
}

// check is what the pre-push check holds the push of in to.
func (r *Runner) check(in push.Intent, url string) Check {
	return Check{Row: r.Row, Intent: in, URL: url, Remote: r.Remote, Home: r.Env.Home}
}

var errNoGit = errors.New("the session's checkout cannot be read")

func (r *Runner) object(ref string) (string, error) { return Object(r.Git, ref) }

// Object resolves a ref to its object name, "" when the repository lacks it
// (git's exit 1); any other failure is an error.
func Object(git push.Git, ref string) (string, error) {
	out, err := git("", "rev-parse", "--verify", "--quiet", "--end-of-options", ref)
	var exit *exec.ExitError
	switch {
	case err == nil:
		return strings.TrimSpace(out), nil
	case errors.As(err, &exit) && exit.ExitCode() == 1:
		return "", nil
	}
	return "", err
}

func (r *Runner) pushBranch(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	url, refusal := r.remote(a.Verb)
	if refusal != nil {
		return refusal, nil
	}
	b := a.Get(verb.Branch)
	head, err := r.object("refs/heads/" + b + "^{commit}")
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	if head == "" {
		return verb.Refuse(a.Verb, verb.ByVerb, a.Verb, "the checkout has no branch %s to push", b), nil
	}
	in := push.Intent{Verb: verb.Push, Branch: b, Head: head}
	return nil, r.done(r.Push(ctx, r.Remote, "refs/heads/"+b+":refs/heads/"+b, r.check(in, url)))
}

func (r *Runner) pushTag(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	url, refusal := r.remote(a.Verb)
	if refusal != nil {
		return refusal, nil
	}
	t := a.Get(verb.Tag)
	commit, err := r.object("refs/tags/" + t + "^{commit}")
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	object, err := r.object("refs/tags/" + t)
	if err != nil {
		return unreadable(a.Verb, err), nil
	}
	if commit == "" || object == "" {
		return verb.Refuse(a.Verb, verb.ByVerb, a.Verb, "the checkout has no tag %s to push", t), nil
	}
	if refusal := r.mergedRelease(ctx, a.Verb, a.Get(verb.Repo), commit); refusal != nil {
		return refusal, nil
	}
	in := push.Intent{Verb: verb.Push, Tag: t, Head: object}
	return nil, r.done(r.Push(ctx, r.Remote, "refs/tags/"+t+":refs/tags/"+t, r.check(in, url)))
}

// SpecDir is the folder of a spec's files, relative to the repository's root.
func SpecDir(spec string) string { return "specs/" + spec }

// PublishBranch reads which spec branch of spec the checkout is on, as the
// kickoff publish takes it: the spec's sign-off branch or one of its
// amendment branches.
func PublishBranch(git push.Git, spec string) (string, error) {
	out, err := git("", "symbolic-ref", "--quiet", "--short", "HEAD")
	if err != nil {
		return "", errors.New("HEAD is detached")
	}
	b := strings.TrimSpace(out)
	if !regexp.MustCompile(`^planwright/` + regexp.QuoteMeta(spec) + `/(?:spec|amendment-[0-9]+)$`).MatchString(b) {
		return b, errors.New("this checkout is on '" + b + "', not planwright/" + spec + "/spec or planwright/" + spec + "/amendment-<n>")
	}
	return b, nil
}

// lsRemote reads a branch's head on the forge, Zero when it has none.
func (r *Runner) lsRemote(branch string) (string, error) {
	out, err := r.Git("", "ls-remote", "--end-of-options", r.Remote, "refs/heads/"+branch)
	if err != nil {
		return "", err
	}
	for line := range strings.SplitSeq(strings.TrimSpace(out), "\n") {
		if sha, ref, ok := strings.Cut(line, "\t"); ok && ref == "refs/heads/"+branch {
			return sha, nil
		}
	}
	return push.Zero, nil
}

// publish is the kickoff publish: a signed spec branch on the sign-off record
// for that branch and commit, or a fast-forward that brings the default
// branch's tip onto a spec branch already on the forge.
func (r *Runner) publish(ctx context.Context, a verb.Args) (*verb.Refusal, error) {
	v, spec := a.Verb, a.Get(verb.Spec)
	if r.Git == nil {
		return unreadable(v, errNoGit), nil
	}
	b, err := PublishBranch(r.Git, spec)
	if err != nil {
		return verb.Refuse(v, verb.ByVerb, v, "%v", err), nil
	}
	url, refusal := r.remote(v)
	if refusal != nil {
		return refusal, nil
	}
	head, err := r.object("refs/heads/" + b + "^{commit}")
	if err != nil {
		return unreadable(v, err), nil
	}
	if head == "" {
		return verb.Refuse(v, verb.ByVerb, v, "the branch %s has no commit to publish", b), nil
	}
	in := push.Intent{Verb: v, Branch: b, Head: head}
	refspec := "refs/heads/" + b + ":refs/heads/" + b
	if a.Has(verb.Approval) {
		if refusal := r.approved(ctx, a, Approval{Act: v, Target: b, Commit: head}); refusal != nil {
			return refusal, nil
		}
		return nil, r.done(r.Push(ctx, r.Remote, refspec, r.check(in, url)))
	}
	forgeHead, err := r.lsRemote(b)
	if err != nil {
		return unreadable(v, err), nil
	}
	def, err := r.Forge.DefaultBranch(ctx, r.Row.Repo)
	if err != nil {
		return unreadable(v, err), nil
	}
	tip, err := r.lsRemote(def)
	if err != nil {
		return unreadable(v, err), nil
	}
	if tip == push.Zero {
		return unreadable(v, errors.New("the forge holds no default branch "+def)), nil
	}
	fetch := []string{"fetch", "--quiet", "--no-tags", "--end-of-options", r.Remote, "refs/heads/" + def}
	if forgeHead != push.Zero {
		fetch = append(fetch, "refs/heads/"+b)
	}
	if _, err := r.Git("", fetch...); err != nil {
		return unreadable(v, err), nil
	}
	facts, err := push.Facts(r.Git, b, SpecDir(spec), head, forgeHead, tip)
	if err != nil {
		return unreadable(v, err), nil
	}
	if refusal := push.JudgePublish(r.Row, facts); refusal != nil {
		return refusal, nil
	}
	if head == forgeHead {
		return nil, nil //nolint:nilnil // no refusal and nothing failed: the forge already holds the head
	}
	in.Remote = forgeHead
	return nil, r.done(r.Push(ctx, r.Remote, refspec, r.check(in, url)))
}
