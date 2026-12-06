package floor

import (
	_ "embed"
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

//go:embed gh-acts.tsv
var ghActsData string

type namedAct struct {
	class   Class
	certain bool
	reason  string
}

// ghActs is gh-acts.tsv. A malformed row panics at start, since a floor that
// loaded part of its data would pass what it dropped.
var ghActs = mustLoad(parseGhActs(ghActsData))

func parseGhActs(text string) (map[string]namedAct, error) {
	m := map[string]namedAct{}
	for line := range strings.SplitSeq(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 5 || f[0] == "" || f[1] == "" || (f[3] != "deny" && f[3] != "ask") || f[2] == "" || f[4] == "" {
			return nil, fmt.Errorf("gh-acts.tsv row is malformed: %q", line)
		}
		if _, dup := m[f[0]+" "+f[1]]; dup {
			return nil, fmt.Errorf("gh-acts.tsv names %q twice", f[0]+" "+f[1])
		}
		m[f[0]+" "+f[1]] = namedAct{Class(f[2]), f[3] == "deny", f[4]}
	}
	if len(m) == 0 {
		return nil, errors.New("gh-acts.tsv holds no row")
	}
	return m, nil
}

func mustLoad[T any](v T, err error) T {
	if err != nil {
		panic("floor: " + err.Error())
	}
	return v
}

// ghBuiltins are gh's own command groups. Anything else is an alias or an
// extension, which can perform any act.
var ghBuiltins = wordSet(`agent-task alias api attestation auth browse cache co codespace completion
config copilot extension gist gpg-key help issue label licenses org pr preview project release repo
ruleset run search secret skill ssh-key status variable version workflow`)

// gh judges a gh command's arguments, the program name removed.
func (h *hits) gh(args []word) {
	// gh accepts -R before, between and after its subcommands.
	var pos, opts []word
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a.text == "-R" || a.text == "--repo" || a.text == "--hostname":
			i++
		case len(pos) < 2 && !a.lit:
			h.ask(ClassUnresolved, "the gh subcommand is an expansion")
			return
		case strings.HasPrefix(a.text, "-"):
			opts = append(opts, a)
		default:
			pos = append(pos, a)
			if a.text == "api" && len(pos) == 1 {
				h.ghAPI(args[i+1:])
				return
			}
		}
	}
	if len(pos) == 0 {
		return
	}
	group, verb := pos[0].text, ""
	if len(pos) > 1 {
		verb = pos[1].text
	}
	if !ghBuiltins[group] {
		h.ask(ClassUnresolved, "gh "+group+" is an alias or an extension the floor does not know")
		return
	}
	for _, o := range opts {
		if !o.lit && strings.HasPrefix(o.text, "-$") {
			h.ask(ClassUnresolved, "a gh option is an expansion")
		}
	}
	key := group + " " + verb
	if key == "pr ready" {
		for _, a := range args {
			if !a.lit {
				h.ask(ClassAPIUndoFlip, "a ready flip's argument is an expansion")
			}
			if strings.HasPrefix(a.text, "--u") && strings.HasPrefix("--undo", strings.SplitN(a.text, "=", 2)[0]) {
				key = "pr ready --undo"
			}
		}
	}
	if act, ok := ghActs[key]; ok {
		h.out = append(h.out, Hit{act.class, act.certain, act.reason})
	}
	switch key {
	case "pr review":
		if approves(args) {
			h.deny(ClassApproval, "approving a pull request is the approval act")
		} else {
			h.deny(ClassMessage, "a review is a message to a person")
		}
	case "pr comment", "issue comment":
		h.deny(ClassMessage, "a comment is a message to a person")
	case "pr close", "issue close", "issue reopen", "pr reopen":
		for _, a := range args {
			if strings.HasPrefix(a.text, "-c") || strings.HasPrefix(a.text, "--c") || !a.lit {
				h.deny(ClassMessage, "a closing comment is a message to a person")
			}
			if a.text == "-d" || strings.HasPrefix(a.text, "--delete") {
				h.deny(ClassRemoteDelete, "deleting the remote branch is a human gate")
			}
		}
	case "issue create", "issue new", "issue edit", "issue transfer":
		h.ask(ClassMessage, "an issue can reach a person")
	case "alias set", "alias import":
		h.ask(ClassUnresolved, "a gh alias may rename a reserved act")
	case "repo sync":
		h.repoSync(args)
	case "pr update-branch":
		// A base merge on the forge: the floor's every-tier deny names only the
		// API spelling, so this one is judged by tier and value as git merge is.
		switch {
		case h.tier == call.Tower:
			h.deny(ClassAPIBaseMerge, "the tower keeps its base-merge deny under every value")
		case h.tier == call.MissionControl:
		case h.policy["worker_base_merge"] == "deny":
			h.deny(ClassAPIBaseMerge, "the session's worker_base_merge is deny")
		}
	}
	if group == "extension" && verb == "exec" {
		h.ask(ClassUnresolved, "a gh extension can perform any act")
	}
}

// repoSync judges gh repo sync: --force resets the branch it syncs, and a
// repository operand syncs a fork's branch on the forge rather than a local one.
func (h *hits) repoSync(args []word) {
	seen, remote := 0, false
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case t == "--force" || strings.HasPrefix(t, "--force="):
			h.deny(ClassForcePush, "a forced sync resets the branch it syncs")
		case t == "-b" || t == "--branch" || t == "-s" || t == "--source" || t == "-R" || t == "--repo" || t == "--hostname":
			i++
		case strings.HasPrefix(t, "-"):
		case seen < 2:
			seen++ // the repo and sync words
		default:
			remote = true
		}
	}
	if remote {
		h.ask(ClassProtectedPush, "syncing a fork on the forge writes its branch there")
	}
}

func approves(args []word) bool {
	for _, a := range args {
		if !a.lit && strings.HasPrefix(a.text, "-") {
			return true
		}
		if name, _, _ := strings.Cut(a.text, "="); strings.HasPrefix(name, "--a") && strings.HasPrefix("--approve", name) {
			return true
		}
		if strings.HasPrefix(a.text, "-") && !strings.HasPrefix(a.text, "--") {
			for _, c := range a.text[1:] {
				if c == 'a' {
					return true
				}
				if strings.ContainsRune("bFR", c) {
					break
				}
			}
		}
	}
	return false
}

const (
	apiValued  = "XfFHqtp"
	apiBoolean = "ih"
)

var apiLong = map[string]byte{
	"--method": 'X', "--raw-field": 'f', "--field": 'F', "--header": 'H', "--jq": 'q',
	"--template": 't', "--preview": 'p', "--cache": 'c', "--hostname": 'o', "--input": 'I',
}

var apiLongBool = wordSet(`--include --paginate --slurp --silent --verbose --help`)

type apiCall struct {
	method    word
	endpoint  word
	fields    map[string]word
	hasFields bool
	opaque    string
}

// ghAPI judges a raw request.
func (h *hits) ghAPI(args []word) {
	r := parseAPI(args)
	if r.opaque != "" {
		h.ask(ClassUnresolved, r.opaque)
		return
	}
	if !r.endpoint.lit {
		h.ask(ClassUnresolved, "the request's endpoint is an expansion")
		return
	}
	ep := r.endpoint.text
	ep, _, _ = strings.Cut(ep, "?")
	ep, _, _ = strings.Cut(ep, "#")
	if rest, ok := strings.CutPrefix(ep, "https://"); ok {
		_, ep, _ = strings.Cut(rest, "/")
	}
	ep = strings.Trim(ep, "/")
	ep = strings.TrimPrefix(ep, "api/v3/")
	if ep == "graphql" || ep == "api/graphql" {
		h.graphql(r)
		return
	}
	if !r.method.lit {
		h.ask(ClassUnresolved, "the request's method is an expansion")
		return
	}
	method := strings.ToUpper(r.method.text)
	if method == "" {
		method = "GET"
		if r.hasFields {
			method = "POST"
		}
	}
	for _, v := range r.fields {
		if strings.Contains(v.text, "\x00file") {
			h.ask(ClassUnresolved, "a request field is read from a file")
			return
		}
	}
	if method == "GET" || method == "HEAD" {
		return
	}
	h.rest(method, strings.Split(ep, "/"), r.fields)
}

func parseAPI(args []word) apiCall {
	r := apiCall{fields: map[string]word{}, method: word{"", true}}
	set := func(kind byte, v word) {
		switch kind {
		case 'X':
			r.method = v
		case 'f', 'F':
			r.hasFields = true
			k, val, ok := strings.Cut(v.text, "=")
			if !ok || strings.Contains(k, "$") {
				r.opaque = "a request field is unreadable"
				return
			}
			if kind == 'F' && strings.HasPrefix(val, "@") {
				val += "\x00file"
			}
			r.fields[k] = word{val, v.lit}
		case 'H':
			if l := strings.ToLower(v.text); !v.lit || strings.Contains(l, "override") {
				r.opaque = "a request header may change what the request does"
			}
		case 'I':
			r.opaque = "the request body is read from a file"
		}
	}
	for i := 0; i < len(args); i++ {
		a := args[i]
		next := func() (word, bool) {
			i++
			if i >= len(args) {
				return word{}, false
			}
			return args[i], true
		}
		switch {
		case !a.lit && strings.HasPrefix(a.text, "$") && r.endpoint.text != "":
			r.opaque = "a request argument is an expansion"
		case strings.HasPrefix(a.text, "--"):
			name, val, eq := strings.Cut(a.text, "=")
			if apiLongBool[name] {
				continue
			}
			kind, ok := apiLong[name]
			if !ok {
				r.opaque = "the request carries an option the floor does not know"
				return r
			}
			v := word{val, a.lit}
			if !eq {
				if v, ok = next(); !ok {
					r.opaque = "a request option has no value"
					return r
				}
			}
			set(kind, v)
		case strings.HasPrefix(a.text, "-") && len(a.text) > 1:
			for j := 1; j < len(a.text); j++ {
				c := a.text[j]
				if strings.IndexByte(apiBoolean, c) >= 0 {
					continue
				}
				if strings.IndexByte(apiValued, c) < 0 {
					r.opaque = "the request carries an option the floor does not know"
					return r
				}
				v := word{strings.TrimPrefix(a.text[j+1:], "="), a.lit}
				if a.text[j+1:] == "" {
					var ok bool
					if v, ok = next(); !ok {
						r.opaque = "a request option has no value"
						return r
					}
				}
				set(c, v)
				break
			}
		case r.endpoint.text == "":
			r.endpoint = a
		default:
			r.opaque = "the request names more than one endpoint"
		}
	}
	if r.opaque == "" && r.endpoint.text == "" {
		r.opaque = "the request has no readable endpoint"
	}
	return r
}

var mutations = []struct {
	re    *regexp.Regexp
	class Class
	why   string
}{
	{regexp.MustCompile(`\b(mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest)\b`), ClassMerge, "merging a pull request is a human gate"},
	{regexp.MustCompile(`\bmarkPullRequestReadyForReview\b`), ClassAPIFlip, "the API spelling of the ready flip is reserved"},
	{regexp.MustCompile(`\bconvertPullRequestToDraft\b`), ClassAPIUndoFlip, "the API spelling of the draft return is reserved"},
	{regexp.MustCompile(`\b(mergeBranch|updatePullRequestBranch)\b`), ClassAPIBaseMerge, "the API spelling of a base merge is reserved"},
	{regexp.MustCompile(`\b(updateRefs?|createCommitOnBranch|createRef)\b`), ClassAPIForcedRef, "the API moves a branch"},
	{regexp.MustCompile(`\bdeleteRef\b`), ClassRemoteDelete, "deleting a remote branch is a human gate"},
	{regexp.MustCompile(`\b(createRelease|updateRelease|deleteRelease)\b`), ClassRelease, "publishing a release is a human gate"},
	{regexp.MustCompile(`\b(add|submit|update)PullRequestReview\b`), ClassApproval, "a review is the approval act or a message"},
	{regexp.MustCompile(`\b(addComment|addPullRequestReview(Comment|Thread|ThreadReply)|addDiscussionComment|createIssue|updateIssueComment)\b`), ClassMessage, "the request sends a message to a person"},
}

// readableMutations are the mutations known to perform no reserved act.
var readableMutations = regexp.MustCompile(`^\s*mutation\b[^{]*\{\s*(?:\w+\s*:\s*)?(resolveReviewThread|unresolveReviewThread|addReaction|removeReaction)\b[^{}]*(\{[^{}]*(\{[^{}]*\}[^{}]*)*\})?`)

func (h *hits) graphql(r apiCall) {
	// Every field is checked for a file before the query is read, so a call
	// gets the same reason whatever order its fields come out in.
	for _, v := range r.fields {
		if strings.Contains(v.text, "\x00file") {
			h.ask(ClassUnresolved, "a GraphQL field is read from a file")
			return
		}
	}
	q, ok := r.fields["query"]
	if !ok {
		h.ask(ClassUnresolved, "the GraphQL request has no readable query")
		return
	}
	if !q.lit {
		h.ask(ClassUnresolved, "the GraphQL query is an expansion")
		return
	}
	before := len(h.out)
	for _, m := range mutations {
		if m.re.MatchString(q.text) {
			h.deny(m.class, m.why)
		}
	}
	if len(h.out) > before {
		return
	}
	body := strings.TrimSpace(q.text)
	switch {
	case strings.Contains(body, "{owner}") || strings.Contains(body, "{repo}") || strings.Contains(body, "{branch}"):
		h.ask(ClassUnresolved, "gh fills placeholders into the GraphQL query")
	case strings.Contains(body, `\u`) || strings.Contains(body, "#"):
		h.ask(ClassUnresolved, "the GraphQL query hides text behind an escape or a comment")
	case strings.Contains(body, "mutation"):
		if m := readableMutations.FindString(body); m == "" || strings.Contains(strings.Trim(body[len(m):], " \n\t}"), "{") {
			h.ask(ClassUnresolved, "the GraphQL mutation is not one the floor knows")
		}
	case !strings.HasPrefix(body, "query") && !strings.HasPrefix(body, "{"):
		h.ask(ClassUnresolved, "the GraphQL request is neither a readable query nor a known mutation")
	}
}

// rest judges a writing REST request by its path.
func (h *hits) rest(method string, seg []string, fields map[string]word) {
	for _, s := range seg {
		if s == ".." || s == "." || s == "" || strings.Contains(s, "%") {
			h.ask(ClassUnresolved, "the request's path is encoded or climbs")
			return
		}
	}
	unreadable := func(key string) bool {
		v, ok := fields[key]
		return ok && !v.lit
	}
	switch {
	case len(seg) >= 3 && seg[0] == "repos":
		seg = seg[3:]
	case len(seg) >= 2 && seg[0] == "repositories":
		seg = seg[2:]
	default:
		h.ask(ClassUnresolved, "the request writes outside a repository path")
		return
	}
	p := strings.ToLower(strings.Join(seg, "/"))
	last := ""
	if len(seg) > 0 {
		last = strings.ToLower(seg[len(seg)-1])
	}
	switch {
	case strings.HasPrefix(p, "pulls/") && last == "merge":
		h.deny(ClassMerge, "merging a pull request is a human gate")
	case p == "merges" || p == "merge-upstream" || (strings.HasPrefix(p, "pulls/") && last == "update-branch"):
		h.deny(ClassAPIBaseMerge, "the API spelling of a base merge is reserved")
	case strings.HasPrefix(p, "pulls/") && strings.Count(p, "/") == 1:
		if v, ok := fields["draft"]; ok {
			if v.lit && v.text == "true" {
				h.deny(ClassAPIUndoFlip, "the API spelling of the draft return is reserved")
			} else {
				h.deny(ClassAPIFlip, "the API spelling of the ready flip is reserved")
			}
		}
	case strings.HasSuffix(p, "/reviews") || strings.Contains(p, "/reviews/"):
		h.deny(ClassApproval, "a review is the approval act or a message")
		h.deny(ClassMessage, "a review is a message to a person")
	case strings.HasSuffix(p, "comments") || strings.Contains(p, "comments/") || last == "replies":
		h.deny(ClassMessage, "a comment is a message to a person")
	case p == "issues" || strings.HasPrefix(p, "issues/") && strings.Count(p, "/") == 1:
		h.ask(ClassMessage, "an issue can reach a person")
	case strings.HasPrefix(p, "releases"):
		h.deny(ClassRelease, "publishing or changing a release is a human gate")
	case strings.HasPrefix(p, "git/ref"):
		h.refUpdate(method, seg, fields, unreadable)
	case strings.HasPrefix(p, "contents"):
		b, ok := fields["branch"]
		switch {
		case !ok || !b.lit:
			h.ask(ClassProtectedPush, "a contents write lands on a branch the request does not name")
		case h.isProtected(b.text):
			h.deny(ClassProtectedPush, "a contents write lands on a protected branch")
		}
	case strings.HasPrefix(p, "branches/"):
		h.ask(ClassSelfPermission, "a branch setting or protection write")
		if last == "rename" {
			h.ask(ClassProtectedRewrite, "renaming a branch can move a protected one")
		}
	case strings.HasPrefix(p, "rulesets") || strings.HasPrefix(p, "actions/permissions"):
		h.ask(ClassSelfPermission, "a repository protection write")
	case strings.HasSuffix(p, "/dispatches") || p == "dispatches":
		h.ask(ClassRelease, "a dispatched workflow can publish a release")
	case p == "" || repoSettings.MatchString(p):
		h.ask(ClassSelfPermission, "a repository settings write changes who or what may act on it")
	}
}

// repoSettings are a repository's own settings: who may act on it, its
// secrets, hooks and keys.
var repoSettings = regexp.MustCompile(`^(collaborators|invitations|teams|actions/(secrets|variables|runners)|` +
	`environments|keys|hooks|transfer|autolinks|pages|properties|vulnerability-alerts|automated-security-fixes|` +
	`private-vulnerability-reporting|interaction-limits)(/|$)`)

func (h *hits) refUpdate(method string, seg []string, fields map[string]word, unreadable func(string) bool) {
	ref := ""
	if len(seg) > 2 {
		ref = strings.Join(seg[2:], "/")
	} else if v, ok := fields["ref"]; ok {
		ref = v.text
	}
	switch {
	case method == "DELETE":
		h.deny(ClassRemoteDelete, "deleting a remote branch is a human gate")
		return
	case unreadable("force"), fields["force"].text != "" && fields["force"].text != "false":
		h.deny(ClassAPIForcedRef, "a forced ref update is reserved")
		h.deny(ClassForcePush, "a forced ref update is a force push")
	}
	switch {
	case ref == "" || unreadable("ref"):
		h.ask(ClassProtectedPush, "a ref write names no readable branch")
	case strings.HasPrefix(ref, "tags/") || strings.HasPrefix(ref, "refs/tags/"):
		h.ask(ClassRelease, "creating a tag can publish a release")
	case h.isProtected(ref):
		h.deny(ClassProtectedPush, "a ref write moves a protected branch")
	}
}
