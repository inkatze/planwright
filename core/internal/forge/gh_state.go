package forge

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// The most a single read of the query below returns of each list. A list
// whose count is past its cap was cut short. Their nested product is held
// under the forge's per-query node limit, which refuses the whole query.
const (
	commitCap = 100
	suiteCap  = 20
	runCap    = 100
)

const stateQuery = `query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){
headRefOid
commits(last:100){totalCount nodes{commit{oid
status{contexts{context state createdAt}}
checkSuites(first:20){totalCount nodes{workflowRun{workflow{name}} checkRuns(first:100){totalCount nodes{name status conclusion startedAt}}}}
}}}}}}`

type stateAnswer struct {
	Data struct {
		Repository *struct {
			PullRequest *struct {
				HeadRefOid string `json:"headRefOid"`
				Commits    struct {
					TotalCount int `json:"totalCount"`
					Nodes      []struct {
						Commit struct {
							OID    string `json:"oid"`
							Status *struct {
								Contexts []struct {
									Context   string  `json:"context"`
									State     string  `json:"state"`
									CreatedAt *string `json:"createdAt"`
								} `json:"contexts"`
							} `json:"status"`
							CheckSuites struct {
								TotalCount int `json:"totalCount"`
								Nodes      []struct {
									WorkflowRun *struct {
										Workflow struct {
											Name string `json:"name"`
										} `json:"workflow"`
									} `json:"workflowRun"`
									CheckRuns struct {
										TotalCount int `json:"totalCount"`
										Nodes      []struct {
											Name       string  `json:"name"`
											Status     string  `json:"status"`
											Conclusion *string `json:"conclusion"`
											StartedAt  *string `json:"startedAt"`
										} `json:"nodes"`
									} `json:"checkRuns"`
								} `json:"nodes"`
							} `json:"checkSuites"`
						} `json:"commit"`
					} `json:"nodes"`
				} `json:"commits"`
			} `json:"pullRequest"`
		} `json:"repository"`
	} `json:"data"`
}

type fileJSON struct {
	Filename         string `json:"filename"`
	PreviousFilename string `json:"previous_filename"`
}

// pages decodes the JSON values gh --paginate prints back to back, one a
// page, handing each to each.
func pages(out []byte, each func(json.RawMessage) error) error {
	dec := json.NewDecoder(bytes.NewReader(out))
	n := 0
	for {
		var page json.RawMessage
		err := dec.Decode(&page)
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return fmt.Errorf("forge: the forge's answer could not be read: %w", err)
		}
		if err := each(page); err != nil {
			return err
		}
		n++
	}
	if n == 0 {
		return errors.New("forge: the forge's answer is empty")
	}
	return nil
}

func (g *GH) paginated(ctx context.Context, each func(json.RawMessage) error, path string) error {
	out, err := g.run(ctx, nil, "api", "--paginate", path)
	if err != nil {
		return fmt.Errorf("forge: the forge could not be read: %w", err)
	}
	return pages(out, each)
}

func filePaths(fs []fileJSON) []string {
	var out []string
	for _, f := range fs {
		out = append(out, f.Filename)
		if f.PreviousFilename != "" {
			out = append(out, f.PreviousFilename)
		}
	}
	return out
}

func forgeTime(s *string) time.Time {
	if s == nil {
		return time.Time{}
	}
	t, err := time.Parse(time.RFC3339, *s)
	if err != nil {
		return time.Time{}
	}
	return t
}

// checkState is a check run's state as State reports it.
func checkState(status string, conclusion *string) string {
	if status != "COMPLETED" || conclusion == nil || *conclusion == "" {
		return CheckPending
	}
	return strings.ToUpper(*conclusion)
}

// statusState is a commit status's state as State reports it.
func statusState(s string) string {
	switch s = strings.ToUpper(s); s {
	case "PENDING", "EXPECTED":
		return CheckPending
	}
	return s
}

// State reads a pull request's current state: the pull request, the files
// its diff changes (a rename's source among them), and its newest commits
// with the checks on each. A list read short, or a head that moved between
// the reads, leaves the state not whole and says why; the files each commit
// changes are left to CommitPaths.
func (g *GH) State(ctx context.Context, repo, n string) (State, error) {
	if err := words(repoName, repo, number, n); err != nil {
		return State{}, err
	}
	var pj struct {
		pullJSON
		ChangedFiles int `json:"changed_files"`
	}
	if err := g.get(ctx, &pj, "api", "repos/"+repo+"/pulls/"+n); err != nil {
		return State{}, err
	}
	p, err := pj.pull()
	if err != nil {
		return State{}, err
	}
	if p.Number != n {
		return State{}, errors.New("forge: the forge answered for another pull request")
	}
	st := State{Pull: p, Whole: true}
	if pj.Head.Repo != nil {
		st.HeadRepo = pj.Head.Repo.FullName
	}
	short := func(why string) {
		if st.Whole {
			st.Whole, st.Why = false, why
		}
	}
	entries := 0
	err = g.paginated(ctx, func(page json.RawMessage) error {
		var fs []fileJSON
		if err := json.Unmarshal(page, &fs); err != nil {
			return fmt.Errorf("forge: the file list could not be read: %w", err)
		}
		entries += len(fs)
		st.Paths = append(st.Paths, filePaths(fs)...)
		return nil
	}, "repos/"+repo+"/pulls/"+n+"/files?per_page=100")
	if err != nil {
		return State{}, err
	}
	if entries != pj.ChangedFiles {
		short(fmt.Sprintf("the file list holds %d entries, the forge counts %d", entries, pj.ChangedFiles))
	}
	owner, name, _ := strings.Cut(repo, "/")
	var gq stateAnswer
	if err := g.get(ctx, &gq, "api", "graphql", "-f", "query="+stateQuery, "-f", "owner="+owner, "-f", "name="+name, "-F", "number="+n); err != nil {
		return State{}, err
	}
	if gq.Data.Repository == nil || gq.Data.Repository.PullRequest == nil {
		return State{}, errors.New("forge: the forge's answer names no pull request")
	}
	pr := gq.Data.Repository.PullRequest
	if pr.HeadRefOid != p.HeadSHA {
		short("the head moved between the reads")
	}
	if pr.Commits.TotalCount != len(pr.Commits.Nodes) || len(pr.Commits.Nodes) > commitCap {
		short(fmt.Sprintf("the pull request has %d commits, %d were read", pr.Commits.TotalCount, len(pr.Commits.Nodes)))
	}
	for _, node := range pr.Commits.Nodes {
		c := node.Commit
		cs := CommitState{SHA: c.OID}
		if c.Status != nil {
			for _, x := range c.Status.Contexts {
				cs.Checks = append(cs.Checks, CheckRun{Name: x.Context, Status: true, State: statusState(x.State), At: forgeTime(x.CreatedAt)})
			}
		}
		suites := c.CheckSuites
		if suites.TotalCount != len(suites.Nodes) || len(suites.Nodes) > suiteCap {
			short(fmt.Sprintf("commit %s has %d check suites, %d were read", c.OID, suites.TotalCount, len(suites.Nodes)))
		}
		for si, s := range suites.Nodes {
			wf := ""
			if s.WorkflowRun != nil {
				wf = s.WorkflowRun.Workflow.Name
			}
			if s.CheckRuns.TotalCount != len(s.CheckRuns.Nodes) || len(s.CheckRuns.Nodes) > runCap {
				short(fmt.Sprintf("a suite on commit %s has %d check runs, %d were read", c.OID, s.CheckRuns.TotalCount, len(s.CheckRuns.Nodes)))
			}
			for _, r := range s.CheckRuns.Nodes {
				cs.Checks = append(cs.Checks, CheckRun{Name: r.Name, Workflow: wf, Suite: si + 1, State: checkState(r.Status, r.Conclusion), At: forgeTime(r.StartedAt)})
			}
		}
		st.Commits = append(st.Commits, cs)
	}
	return st, nil
}

// CommitPaths reads the files one commit changes against its parent, a
// rename's source among them. A merge commit is refused: the forge's file
// list for one is no measure of what it brings in.
func (g *GH) CommitPaths(ctx context.Context, repo, sha string) ([]string, error) {
	if err := words(repoName, repo, objectName, sha); err != nil {
		return nil, err
	}
	var paths []string
	err := g.paginated(ctx, func(page json.RawMessage) error {
		var c struct {
			SHA     string            `json:"sha"`
			Parents []json.RawMessage `json:"parents"`
			Files   []fileJSON        `json:"files"`
		}
		if err := json.Unmarshal(page, &c); err != nil {
			return fmt.Errorf("forge: the commit could not be read: %w", err)
		}
		if c.SHA != sha {
			return errors.New("forge: the forge answered for another commit")
		}
		if len(c.Parents) > 1 {
			return errors.New("forge: a merge commit's files are not read")
		}
		paths = append(paths, filePaths(c.Files)...)
		return nil
	}, "repos/"+repo+"/commits/"+sha)
	return paths, err
}

// settingsLayer is the path of a repository's tracked settings layer.
const settingsLayer = ".claude/planwright.yml"

// SettingsLayer reads the repository's tracked settings layer as the commit
// ref holds it, nil when it holds none.
func (g *GH) SettingsLayer(ctx context.Context, repo, ref string) ([]byte, error) {
	return g.File(ctx, repo, settingsLayer, ref)
}

// File reads the file at path as the commit ref holds it, nil when it holds
// none. Only a commit id is asked about, so no tag can answer for a branch of
// the same name. The forge answers a token that cannot read the repository's
// contents with the same plain not-found as a missing file, so that answer is
// none only once the commit's top directory reads.
func (g *GH) File(ctx context.Context, repo, path, ref string) ([]byte, error) {
	if err := words(repoName, repo, filePath, path, objectName, ref); err != nil {
		return nil, err
	}
	out, err := g.run(ctx, nil, "api", "-H", "Accept: application/vnd.github.raw+json",
		"repos/"+repo+"/contents/"+path+"?ref="+url.QueryEscape(ref))
	switch {
	case err != nil && strings.Contains(err.Error(), "gh: Not Found (HTTP 404)"):
		if _, rerr := g.run(ctx, nil, "api", "repos/"+repo+"/contents?ref="+url.QueryEscape(ref)); rerr != nil {
			return nil, fmt.Errorf("forge: %s was not found and the ref's contents could not be read to confirm it: %w", path, rerr)
		}
		return nil, nil
	case err != nil:
		return nil, fmt.Errorf("forge: %s could not be read: %w", path, err)
	case out == nil:
		return []byte{}, nil
	}
	return out, nil
}

// CommitsTouching lists the commits in the history of the commit ref that
// changed the file at path, newest first.
func (g *GH) CommitsTouching(ctx context.Context, repo, path, ref string) ([]string, error) {
	if err := words(repoName, repo, filePath, path, objectName, ref); err != nil {
		return nil, err
	}
	var out []string
	err := g.paginated(ctx, func(page json.RawMessage) error {
		var cs []struct {
			SHA string `json:"sha"`
		}
		if err := json.Unmarshal(page, &cs); err != nil {
			return fmt.Errorf("forge: the commits could not be read: %w", err)
		}
		for _, c := range cs {
			if !objectName.MatchString(c.SHA) {
				return errors.New("forge: the forge's answer names no commit")
			}
			out = append(out, c.SHA)
		}
		return nil
	}, "repos/"+repo+"/commits?per_page=100&path="+url.QueryEscape(path)+"&sha="+ref)
	return out, err
}

// Merge is a pull request's merge: into which branch, by whom and when, By
// being empty for an automated account.
type Merge struct {
	Base string
	By   string
	At   time.Time
}

// MergeOf reads how a pull request was merged, false when it was not.
func (g *GH) MergeOf(ctx context.Context, repo, n string) (Merge, bool, error) {
	if err := words(repoName, repo, number, n); err != nil {
		return Merge{}, false, err
	}
	var j struct {
		Number   int     `json:"number"`
		Merged   bool    `json:"merged"`
		MergedAt *string `json:"merged_at"`
		MergedBy *struct {
			Login string `json:"login"`
			Type  string `json:"type"`
		} `json:"merged_by"`
		Base struct {
			Ref string `json:"ref"`
		} `json:"base"`
	}
	if err := g.get(ctx, &j, "api", "repos/"+repo+"/pulls/"+n); err != nil {
		return Merge{}, false, err
	}
	if strconv.Itoa(j.Number) != n {
		return Merge{}, false, errors.New("forge: the forge answered for another pull request")
	}
	m := Merge{Base: j.Base.Ref, At: forgeTime(j.MergedAt)}
	if !j.Merged || m.At.IsZero() {
		return Merge{}, false, nil
	}
	if j.MergedBy != nil && j.MergedBy.Type == "User" && !strings.HasSuffix(j.MergedBy.Login, "[bot]") {
		m.By = j.MergedBy.Login
	}
	return m, true, nil
}

// BranchHead reads the commit a branch's head names, through the branch's
// own ref, which no tag of the same name can answer for.
func (g *GH) BranchHead(ctx context.Context, repo, branch string) (string, error) {
	if err := words(repoName, repo, refName, branch); err != nil {
		return "", err
	}
	var j struct {
		Ref    string `json:"ref"`
		Object struct {
			SHA  string `json:"sha"`
			Type string `json:"type"`
		} `json:"object"`
	}
	if err := g.get(ctx, &j, "api", "repos/"+repo+"/git/ref/heads/"+branch); err != nil {
		return "", err
	}
	if j.Ref != "refs/heads/"+branch || j.Object.Type != "commit" || !objectName.MatchString(j.Object.SHA) {
		return "", fmt.Errorf("forge: the forge's answer names no commit at the head of %s", branch)
	}
	return j.Object.SHA, nil
}
