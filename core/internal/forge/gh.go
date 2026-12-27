package forge

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

// Run runs the forge's command line with the arguments given, each a word of
// its own, and returns what it printed.
type Run func(ctx context.Context, stdin []byte, args ...string) ([]byte, error)

// GH is the forge through the `gh` command line.
type GH struct {
	run Run
}

// NewGH returns the forge over run.
func NewGH(run Run) *GH { return &GH{run: run} }

var (
	repoName   = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$`)
	number     = regexp.MustCompile(`^[1-9][0-9]{0,9}$`)
	objectName = regexp.MustCompile(`^[0-9a-f]{40}$`)
	refName    = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._/+-]{0,199}$`)
	filePath   = regexp.MustCompile(`^[A-Za-z0-9._][A-Za-z0-9._-]*(/[A-Za-z0-9._][A-Za-z0-9._-]*)*$`)
	nodeID     = regexp.MustCompile(`^[A-Za-z0-9_=-]{1,128}$`)
	methods    = map[string]bool{"squash": true, "merge": true, "rebase": true}
	states     = map[string]bool{"pending": true, "success": true, "failure": true, "error": true}
)

// words refuses an identifier that is not of its form before it becomes part
// of a request's path or a command's word.
func words(checks ...any) error {
	for i := 0; i+1 < len(checks); i += 2 {
		re, _ := checks[i].(*regexp.Regexp)
		s, _ := checks[i+1].(string)
		if re == nil || !re.MatchString(s) || strings.Contains(s, "..") {
			return fmt.Errorf("forge: %q is not an identifier the forge is asked about", s)
		}
	}
	return nil
}

func (g *GH) get(ctx context.Context, into any, args ...string) error {
	out, err := g.run(ctx, nil, args...)
	if err != nil {
		return fmt.Errorf("forge: the forge could not be read: %w", err)
	}
	if err := json.Unmarshal(out, into); err != nil {
		return fmt.Errorf("forge: the forge's answer could not be read: %w", err)
	}
	return nil
}

func (g *GH) post(ctx context.Context, body any, args ...string) error {
	var stdin []byte
	if body != nil {
		var err error
		if stdin, err = json.Marshal(body); err != nil {
			return err
		}
	}
	if _, err := g.run(ctx, stdin, args...); err != nil {
		return fmt.Errorf("forge: the forge refused the act or could not be reached: %w", err)
	}
	return nil
}

type pullJSON struct {
	Number int `json:"number"`
	User   *struct {
		Login string `json:"login"`
		Type  string `json:"type"`
	} `json:"user"`
	Draft    bool    `json:"draft"`
	State    string  `json:"state"`
	Merged   bool    `json:"merged"`
	MergedAt *string `json:"merged_at"`
	Head     struct {
		Ref  string `json:"ref"`
		SHA  string `json:"sha"`
		Repo *struct {
			FullName string `json:"full_name"`
		} `json:"repo"`
	} `json:"head"`
	Base struct {
		Ref  string `json:"ref"`
		Repo *struct {
			FullName string `json:"full_name"`
		} `json:"repo"`
	} `json:"base"`
	Title  string `json:"title"`
	Labels []struct {
		Name string `json:"name"`
	} `json:"labels"`
}

func (j pullJSON) pull() (Pull, error) {
	if j.Number <= 0 || j.User == nil || j.User.Login == "" || j.State == "" {
		return Pull{}, errors.New("forge: the forge's answer is not a pull request")
	}
	p := Pull{
		Number: strconv.Itoa(j.Number), Author: j.User.Login,
		Automated: j.User.Type == "Bot" || strings.HasSuffix(j.User.Login, "[bot]"),
		Draft:     j.Draft, Open: j.State == "open", Merged: j.Merged || j.MergedAt != nil,
		Head: j.Head.Ref, HeadSHA: j.Head.SHA, Base: j.Base.Ref, Title: j.Title,
	}
	for _, l := range j.Labels {
		p.Labels = append(p.Labels, l.Name)
	}
	return p, nil
}

// Pull reads one pull request.
func (g *GH) Pull(ctx context.Context, repo, n string) (Pull, error) {
	if err := words(repoName, repo, number, n); err != nil {
		return Pull{}, err
	}
	var j pullJSON
	if err := g.get(ctx, &j, "api", "repos/"+repo+"/pulls/"+n); err != nil {
		return Pull{}, err
	}
	p, err := j.pull()
	if err == nil && p.Number != n {
		err = errors.New("forge: the forge answered for another pull request")
	}
	return p, err
}

// PullsFor lists the pull requests a commit belongs to.
func (g *GH) PullsFor(ctx context.Context, repo, sha string) ([]Pull, error) {
	if err := words(repoName, repo, objectName, sha); err != nil {
		return nil, err
	}
	var js []pullJSON
	if err := g.get(ctx, &js, "api", "repos/"+repo+"/commits/"+sha+"/pulls"); err != nil {
		return nil, err
	}
	out := make([]Pull, 0, len(js))
	for _, j := range js {
		p, err := j.pull()
		if err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, nil
}

// TagCommit resolves a tag on the forge to the commit it names.
func (g *GH) TagCommit(ctx context.Context, repo, tag string) (string, error) {
	if err := words(repoName, repo, refName, tag); err != nil {
		return "", err
	}
	var j struct {
		SHA string `json:"sha"`
	}
	if err := g.get(ctx, &j, "api", "repos/"+repo+"/commits/tags/"+tag); err != nil {
		return "", err
	}
	if !objectName.MatchString(j.SHA) {
		return "", errors.New("forge: the forge's answer names no commit")
	}
	return j.SHA, nil
}

const threadQuery = `query($id: ID!) { node(id: $id) { ... on PullRequestReviewThread {
  pullRequest { number repository { nameWithOwner } }
  comments(first: 100) { pageInfo { hasNextPage } nodes { author { __typename login } } } } } }`

// Thread reads a review thread's pull request and the people who wrote in it.
// A thread with more comments than one page holds is not read: who wrote the
// rest is unknown.
func (g *GH) Thread(ctx context.Context, id string) (Thread, error) {
	if err := words(nodeID, id); err != nil {
		return Thread{}, err
	}
	var j struct {
		Data struct {
			Node *struct {
				PullRequest *struct {
					Number     int `json:"number"`
					Repository struct {
						NameWithOwner string `json:"nameWithOwner"`
					} `json:"repository"`
				} `json:"pullRequest"`
				Comments struct {
					PageInfo struct {
						HasNextPage bool `json:"hasNextPage"`
					} `json:"pageInfo"`
					Nodes []struct {
						Author *struct {
							Typename string `json:"__typename"`
							Login    string `json:"login"`
						} `json:"author"`
					} `json:"nodes"`
				} `json:"comments"`
			} `json:"node"`
		} `json:"data"`
	}
	if err := g.get(ctx, &j, "api", "graphql", "-f", "query="+threadQuery, "-f", "id="+id); err != nil {
		return Thread{}, err
	}
	n := j.Data.Node
	if n == nil || n.PullRequest == nil || n.PullRequest.Number <= 0 || len(n.Comments.Nodes) == 0 || n.Comments.PageInfo.HasNextPage {
		return Thread{}, errors.New("forge: the forge's answer is not a review thread whose every comment is read")
	}
	t := Thread{Repo: n.PullRequest.Repository.NameWithOwner, Pull: strconv.Itoa(n.PullRequest.Number)}
	seen := map[string]bool{}
	for _, c := range n.Comments.Nodes {
		// A comment whose author the forge no longer names was a person's.
		who := "ghost"
		if c.Author != nil {
			if c.Author.Typename == "Bot" || strings.HasSuffix(c.Author.Login, "[bot]") {
				continue
			}
			who = c.Author.Login
		}
		if !seen[who] {
			seen[who] = true
			t.People = append(t.People, who)
		}
	}
	return t, nil
}

// DefaultBranch reads the repository's default branch.
func (g *GH) DefaultBranch(ctx context.Context, repo string) (string, error) {
	if err := words(repoName, repo); err != nil {
		return "", err
	}
	var j struct {
		DefaultBranch string `json:"default_branch"`
	}
	if err := g.get(ctx, &j, "api", "repos/"+repo); err != nil {
		return "", err
	}
	if err := words(refName, j.DefaultBranch); err != nil {
		return "", errors.New("forge: the forge's answer names no default branch")
	}
	return j.DefaultBranch, nil
}

// Rules reads the holds on a branch: the rules that apply to it, and where
// those do not hold all three, the branch's own protection. A branch with no
// protection adds nothing; one whose protection cannot be read is an error.
func (g *GH) Rules(ctx context.Context, repo, branch string) (Rules, error) {
	if err := words(repoName, repo, refName, branch); err != nil {
		return Rules{}, err
	}
	var rules []struct {
		Type string `json:"type"`
	}
	if err := g.get(ctx, &rules, "api", "repos/"+repo+"/rules/branches/"+branch); err != nil {
		return Rules{}, err
	}
	var r Rules
	for _, rule := range rules {
		switch rule.Type {
		case "pull_request", "update":
			r.DirectPush = true
		case "non_fast_forward":
			r.ForcePush = true
		case "deletion":
			r.Deletion = true
		}
	}
	if len(r.Missing()) == 0 {
		return r, nil
	}
	var p struct {
		Reviews *json.RawMessage `json:"required_pull_request_reviews"`
		Force   *struct {
			Enabled bool `json:"enabled"`
		} `json:"allow_force_pushes"`
		Deletions *struct {
			Enabled bool `json:"enabled"`
		} `json:"allow_deletions"`
	}
	err := g.get(ctx, &p, "api", "repos/"+repo+"/branches/"+branch+"/protection")
	switch {
	case err == nil:
		r.DirectPush = r.DirectPush || p.Reviews != nil
		r.ForcePush = r.ForcePush || (p.Force != nil && !p.Force.Enabled)
		r.Deletion = r.Deletion || (p.Deletions != nil && !p.Deletions.Enabled)
	case !unprotected(err):
		return Rules{}, fmt.Errorf("reading the branch's protection: %w", err)
	}
	return r, nil
}

// unprotected reports the forge answering that a branch has no protection.
// Its plain 404 is no such answer: it also hides protection from a token
// that may not read it.
func unprotected(err error) bool {
	return strings.Contains(err.Error(), "Branch not protected (HTTP 404)")
}

// OpenPull opens a draft pull request.
func (g *GH) OpenPull(ctx context.Context, repo, head, base, title, body string) error {
	if err := words(repoName, repo, refName, head, refName, base); err != nil {
		return err
	}
	_, err := g.run(ctx, []byte(body), "pr", "create", "--draft", "--repo", repo, "--head", head, "--base", base,
		"--title", title, "--body-file", "-")
	if err != nil {
		return fmt.Errorf("forge: the forge refused the act or could not be reached: %w", err)
	}
	return nil
}

// EditPull changes a pull request's title, body and labels. A label it adds
// that the repository lacks is created by the forge.
func (g *GH) EditPull(ctx context.Context, repo, n string, e Edit) error {
	if err := words(repoName, repo, number, n); err != nil {
		return err
	}
	for _, l := range e.Remove {
		// Each would name another path than the one label, the bare collection
		// path removing every label.
		if l == "" || l == "." || l == ".." {
			return fmt.Errorf("%q is not a label to remove", l)
		}
	}
	patch := map[string]string{}
	if e.Title != nil {
		patch["title"] = *e.Title
	}
	if e.Body != nil {
		patch["body"] = *e.Body
	}
	if len(patch) > 0 {
		if err := g.post(ctx, patch, "api", "--method", "PATCH", "repos/"+repo+"/pulls/"+n, "--input", "-"); err != nil {
			return fmt.Errorf("writing the title or body: %w", err)
		}
	}
	if len(e.Add) > 0 {
		if err := g.post(ctx, map[string][]string{"labels": e.Add}, "api", "--method", "POST", "repos/"+repo+"/issues/"+n+"/labels", "--input", "-"); err != nil {
			return fmt.Errorf("adding the labels: %w", err)
		}
	}
	if len(e.Remove) == 0 {
		return nil
	}
	for _, l := range e.Remove {
		err := g.post(ctx, nil, "api", "--method", "DELETE", "repos/"+repo+"/issues/"+n+"/labels/"+url.PathEscape(l))
		// A label already gone is removed; the forge matches names in any case.
		if err != nil && !strings.Contains(err.Error(), "Label does not exist (HTTP 404)") {
			return fmt.Errorf("removing the label %q: %w", l, err)
		}
	}
	return nil
}

// Review posts a comment review.
func (g *GH) Review(ctx context.Context, repo, n, body string, comments json.RawMessage) error {
	if err := words(repoName, repo, number, n); err != nil {
		return err
	}
	review := map[string]any{"event": "COMMENT", "body": body}
	if len(comments) > 0 {
		var list []map[string]any
		if err := json.Unmarshal(comments, &list); err != nil {
			return errors.New("forge: a review's comments are a list of comments")
		}
		review["comments"] = list
	}
	return g.post(ctx, review, "api", "--method", "POST", "repos/"+repo+"/pulls/"+n+"/reviews", "--input", "-")
}

// Ready marks a draft pull request ready for review.
func (g *GH) Ready(ctx context.Context, repo, n string) error {
	if err := words(repoName, repo, number, n); err != nil {
		return err
	}
	return g.post(ctx, nil, "pr", "ready", n, "--repo", repo)
}

// Merge merges a pull request whose head is still the commit given.
func (g *GH) Merge(ctx context.Context, repo, n, method, head string) error {
	if err := words(repoName, repo, number, n, objectName, head); err != nil {
		return err
	}
	if !methods[method] {
		return fmt.Errorf("forge: %q is not a way to merge", method)
	}
	return g.post(ctx, nil, "pr", "merge", n, "--repo", repo, "--"+method, "--match-head-commit", head)
}

const replyMutation = `mutation($id: ID!, $body: String!) {
  addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $id, body: $body}) { comment { id } } }`

// Reply writes a reply in a review thread.
func (g *GH) Reply(ctx context.Context, thread, body string) error {
	if err := words(nodeID, thread); err != nil {
		return err
	}
	return g.post(ctx, nil, "api", "graphql", "-f", "query="+replyMutation, "-f", "id="+thread, "-f", "body="+body)
}

// Comment writes a comment on an issue or pull request.
func (g *GH) Comment(ctx context.Context, repo, issue, body string) error {
	if err := words(repoName, repo, number, issue); err != nil {
		return err
	}
	return g.post(ctx, map[string]string{"body": body}, "api", "--method", "POST", "repos/"+repo+"/issues/"+issue+"/comments", "--input", "-")
}

// Record writes one of planwright's records on a commit.
func (g *GH) Record(ctx context.Context, repo string, s Status) error {
	if err := words(repoName, repo, objectName, s.SHA); err != nil {
		return err
	}
	if !states[s.State] || !strings.HasPrefix(s.Context, "planwright/") {
		return errors.New("forge: a record carries planwright's context and one of the forge's states")
	}
	body := map[string]string{"state": s.State, "context": s.Context}
	if s.Description != "" {
		body["description"] = s.Description
	}
	return g.post(ctx, body, "api", "--method", "POST", "repos/"+repo+"/statuses/"+s.SHA, "--input", "-")
}

// Release creates the forge's release on a tag already there.
func (g *GH) Release(ctx context.Context, repo, tag, title, notes string) error {
	if err := words(repoName, repo, refName, tag); err != nil {
		return err
	}
	_, err := g.run(ctx, []byte(notes), "release", "create", tag, "--repo", repo, "--verify-tag", "--title", title, "--notes-file", "-")
	if err != nil {
		return fmt.Errorf("forge: the forge refused the act or could not be reached: %w", err)
	}
	return nil
}
