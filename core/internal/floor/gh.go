package floor

import (
	_ "embed"
	"fmt"
	"regexp"
	"strconv"
	"strings"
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
	for _, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Split(line, "\t")
		if len(f) != 5 || f[0] == "" || f[1] == "" || (f[3] != "deny" && f[3] != "ask") || !isKind(Class(f[2])) || f[4] == "" {
			return nil, fmt.Errorf("gh-acts.tsv row is malformed: %q", line)
		}
		if _, dup := m[f[0]+" "+f[1]]; dup {
			return nil, fmt.Errorf("gh-acts.tsv names %q twice", f[0]+" "+f[1])
		}
		m[f[0]+" "+f[1]] = namedAct{Class(f[2]), f[3] == "deny", f[4]}
	}
	if len(m) == 0 {
		return nil, fmt.Errorf("gh-acts.tsv holds no row")
	}
	return m, nil
}

func isKind(c Class) bool {
	for _, k := range Kinds {
		if c == k {
			return true
		}
	}
	return false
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

// gh judges a gh command's arguments, the program name removed. gh's parser
// takes the word after an option a command group does not define as that
// option's value, and the floor does not know which options a group defines,
// so the words are read both ways and each reading is judged.
func (h *hits) gh(args []word) {
	pos, opts, apiAt, ok := ghWords(args, false)
	switch {
	case !ok:
		h.unsure("the gh subcommand is an expansion", Kinds...)
		return
	case apiAt >= 0:
		h.ghAPI(args[apiAt+1:])
		return
	case len(pos) == 0:
		return
	case !ghBuiltins[pos[0].text]:
		h.unsure("gh "+pos[0].text+" is an alias or an extension the floor does not know", Kinds...)
		return
	}
	for _, o := range opts {
		if !o.lit && strings.HasPrefix(o.text, "-$") {
			h.unsure("a gh option is an expansion", Kinds...)
		}
	}
	h.ghVerb(pos, args)
	valued, _, _, ok := ghWords(args, true)
	switch {
	case !ok:
		h.unsure("the gh subcommand is an expansion", Kinds...)
	case ghText(valued) != ghText(pos):
		h.ghVerb(valued, args)
	}
}

// ghWords splits gh's arguments into its subcommand words and its options.
// With valued set, an option without = between the group and the verb takes
// the next word as its value. apiAt is the index of an api group, or -1; ok
// is false where a subcommand word is an expansion.
func ghWords(args []word, valued bool) (pos, opts []word, apiAt int, ok bool) {
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a.text == "-R" || a.text == "--repo" || a.text == "--hostname":
			i++ // gh accepts these before, between and after its subcommands
		case len(pos) < 2 && !a.lit:
			return nil, nil, -1, false
		case strings.HasPrefix(a.text, "-"):
			opts = append(opts, a)
			if valued && len(pos) >= 1 && len(pos) < 3 && !strings.Contains(a.text, "=") &&
				(strings.HasPrefix(a.text, "--") || len(a.text) == 2) {
				i++
			}
		default:
			pos = append(pos, a)
			if a.text == "api" && len(pos) == 1 {
				return pos, opts, i, true
			}
		}
	}
	return pos, opts, -1, true
}

// ghText is the subcommand words that name an act, joined.
func ghText(pos []word) string {
	var t []string
	for _, p := range pos[:min(len(pos), 3)] {
		t = append(t, p.text)
	}
	return strings.Join(t, " ")
}

// ghVerb judges the act a gh group and verb name.
func (h *hits) ghVerb(pos, args []word) {
	group, verb := pos[0].text, ""
	if len(pos) > 1 {
		verb = pos[1].text
	}
	key := group + " " + verb
	if act, ok := ghActs[key]; ok {
		h.out = append(h.out, Hit{act.class, act.certain, act.reason})
	}
	if len(pos) > 2 {
		if act, ok := ghActs[key+" "+pos[2].text]; ok {
			h.out = append(h.out, Hit{act.class, act.certain, act.reason})
		}
	}
	switch key {
	case "pr review", "pr comment", "issue comment":
		h.deny(ClassMessage, "gh "+key+" sends a message to a person")
	case "pr close", "issue close", "issue reopen", "pr reopen":
		h.ghClose(key, args)
	case "issue create", "issue new", "issue edit", "issue transfer":
		h.ask(ClassMessage, "an issue can reach a person")
	case "alias set", "alias import":
		h.unsure("a gh alias may rename an act", Kinds...)
	case "repo sync":
		h.repoSync(args)
	case "auth status":
		for _, a := range args {
			if strings.ContainsRune(shortLetters(a.text, "h"), 't') || strings.HasPrefix(a.text, "--show-t") ||
				!a.lit && strings.HasPrefix(a.text, "-") {
				h.deny(ClassSecret, "gh auth status prints the forge token")
			}
		}
	}
	if group == "extension" && verb == "exec" {
		h.unsure("a gh extension can perform any act", Kinds...)
	}
}

// shortLetters returns the letters of a short-option bundle up to the first
// one that takes a value, which takes the rest of the word or the next one;
// "" for any other word.
func shortLetters(t, valued string) string {
	if len(t) < 2 || t[0] != '-' || t[1] == '-' {
		return ""
	}
	for i := 1; i < len(t); i++ {
		if strings.IndexByte(valued, t[i]) >= 0 {
			return t[1 : i+1]
		}
	}
	return t[1:]
}

// ghClose judges closing or reopening: a comment is a message, and closing a
// pull request with -d deletes its head branch, which the call does not name.
// An argument that is an expansion may be either option, so it asks.
func (h *hits) ghClose(key string, args []word) {
	pr := strings.HasPrefix(key, "pr ")
	// -R takes the rest of its word as the repository.
	valued := "cR"
	if key == "issue close" {
		valued = "crR"
	}
	for _, a := range args {
		if !a.lit {
			if pr {
				h.unsure("a close argument is an expansion, which may comment or delete the branch", ClassMessage, ClassBranch)
			} else {
				h.unsure("a close argument is an expansion, which may comment", ClassMessage)
			}
			continue
		}
		letters := shortLetters(a.text, valued)
		if strings.ContainsRune(letters, 'c') || strings.HasPrefix(a.text, "--c") {
			h.deny(ClassMessage, "a closing comment is a message to a person")
		}
		if key == "pr close" && (strings.ContainsRune(letters, 'd') || strings.HasPrefix(a.text, "--delete")) {
			h.unsure("closing deletes the pull request's head branch, which the call does not name", ClassBranch)
		}
	}
}

// repoSync judges gh repo sync: --force resets the branch it syncs, and a
// repository operand syncs a fork's branch on the forge rather than a local
// one, so the two together force a branch on the forge.
func (h *hits) repoSync(args []word) {
	seen, remote, forced := 0, false, false
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case t == "--force" || strings.HasPrefix(t, "--force="):
			forced = true
		case t == "-b" || t == "--branch" || t == "-s" || t == "--source" || t == "-R" || t == "--repo" || t == "--hostname":
			i++
		case strings.HasPrefix(t, "-"):
		case seen < 2:
			seen++ // the repo and sync words
		default:
			remote = true
		}
	}
	if forced && remote {
		h.deny(ClassBranch, "a forced sync of a fork resets its branch on the forge")
	}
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
	// hosted is set by --hostname: another host's {owner}/{repo} is another
	// repository.
	hosted bool
}

// ghAPI judges a raw request.
func (h *hits) ghAPI(args []word) {
	r := parseAPI(args)
	h.elsewhereIf(r.hosted, func() { h.request(r) })
}

func (h *hits) request(r apiCall) {
	if r.opaque != "" {
		h.unsure(r.opaque, Kinds...)
		return
	}
	if !r.endpoint.lit {
		h.unsure("the request's endpoint is an expansion", Kinds...)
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
		h.unsure("the request's method is an expansion", Kinds...)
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
			h.unsure("a request field is read from a file", Kinds...)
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
		case 'o':
			r.hosted = true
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

// mutations are the GraphQL mutations that perform a floor act. A forced
// ref update or a ref deletion names its ref by an id the call does not
// resolve, so those ask.
var mutations = []struct {
	re      *regexp.Regexp
	class   Class
	certain bool
	why     string
}{
	{regexp.MustCompile(`\b(mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest)\b`), ClassMerge, true, "merging a pull request no setting turned on is a human gate"},
	{regexp.MustCompile(`\b(add|submit|update)PullRequestReview\b`), ClassMessage, true, "a review is a message to a person"},
	{regexp.MustCompile(`\b(addComment|addPullRequestReview(Comment|Thread|ThreadReply)|addDiscussionComment|createIssue|updateIssueComment)\b`), ClassMessage, true, "the request sends a message to a person"},
	{regexp.MustCompile(`\bdeleteRef\b`), ClassBranch, false, "the request deletes a ref it names by an id the call does not resolve"},
	{regexp.MustCompile(`\bupdateRefs?\b[\s\S]*\bforce\s*:\s*(true|\$)`), ClassBranch, false, "the request forces a ref it names by an id the call does not resolve"},
}

// benignMutations are the mutations known to perform none of the four kinds
// of act.
var benignMutations = wordSet(`resolveReviewThread unresolveReviewThread addReaction removeReaction
markPullRequestReadyForReview convertPullRequestToDraft mergeBranch updatePullRequestBranch createRef
updateRef updateRefs createCommitOnBranch createRelease updateRelease deleteRelease`)

func (h *hits) graphql(r apiCall) {
	// Every field is looked at for a file before the query is judged: a map's
	// order is random, and so would be the reason a request wrong both ways got.
	for _, v := range r.fields {
		if strings.Contains(v.text, "\x00file") {
			h.unsure("a GraphQL field is read from a file", Kinds...)
			return
		}
	}
	q, ok := r.fields["query"]
	switch {
	case !ok:
		h.unsure("the GraphQL request has no readable query", Kinds...)
		return
	case !q.lit:
		h.unsure("the GraphQL query is an expansion", Kinds...)
		return
	}
	// A document that does not lex is still scanned whole, so its mutations
	// are held as well as asked about.
	body, strs, lexed := lexGraphQL(q.text)
	scan := body
	if !lexed {
		scan = q.text
	}
	for _, m := range mutations {
		if m.re.MatchString(scan) {
			h.out = append(h.out, Hit{m.class, m.certain, m.why})
		}
	}
	switch {
	case strings.Contains(q.text, "{owner}") || strings.Contains(q.text, "{repo}") || strings.Contains(q.text, "{branch}"):
		h.unsure("gh fills placeholders into the GraphQL query", Kinds...)
		return
	case !lexed || strings.Contains(body, `\`):
		h.unsure("the GraphQL query does not read as GraphQL", Kinds...)
		return
	}
	for _, m := range mergeBranchArgs.FindAllStringSubmatch(body, -1) {
		base := word{"", false}
		if b := baseArg.FindStringSubmatch(m[1]); b != nil {
			if i, err := strconv.Atoi(b[1]); err == nil && i < len(strs) && !strings.Contains(strs[i], `\`) {
				base = word{strs[i], true}
			}
		}
		h.forgeMerge(base, "a mergeBranch mutation")
	}
	fields, readable := mutationFields(body)
	if !readable {
		h.unsure("the GraphQL request is neither a readable query nor a readable mutation", Kinds...)
		return
	}
	for _, f := range fields {
		if !benignMutations[f] && !floorMutation(f) {
			h.unsure("the GraphQL mutation "+f+" is not one the floor knows", Kinds...)
			return
		}
	}
}

// mergeBranchArgs are a mergeBranch mutation's arguments, and baseArg the
// base it names as a string, in a lexed document.
var (
	mergeBranchArgs = regexp.MustCompile(`\bmergeBranch\s*\(([^)]*)\)`)
	baseArg         = regexp.MustCompile(`\bbase\s*:\s*"([0-9]+)"`)
)

// forgeMerge judges a merge on the forge outside any pull request: one into
// a protected branch is held as a merge nobody turned on, and one whose base
// the call does not name asks.
func (h *hits) forgeMerge(base word, what string) {
	switch {
	case !base.lit || base.text == "":
		h.unsure(what+" names a base the floor cannot read, which may be a protected branch", ClassMerge)
	case h.isProtected(base.text) || specBranch.MatchString(strings.ToLower(branchName(base.text))):
		h.ask(ClassMerge, what+" merges into a protected branch outside any pull request")
	}
}

// lexGraphQL reads a GraphQL document's tokens the way a server does: it
// drops comments, which run from # to the line's end, and replaces each
// string with a quoted index into strs, its text as written. ok is false for
// an unterminated string.
func lexGraphQL(doc string) (text string, strs []string, ok bool) {
	var b strings.Builder
	for i := 0; i < len(doc); i++ {
		switch {
		case doc[i] == '#':
			for i < len(doc) && doc[i] != '\n' && doc[i] != '\r' {
				i++
			}
			b.WriteByte(' ')
		case strings.HasPrefix(doc[i:], `"""`):
			end := strings.Index(doc[i+3:], `"""`)
			if end < 0 {
				return "", nil, false
			}
			strs = append(strs, doc[i+3:i+3+end])
			fmt.Fprintf(&b, `"%d"`, len(strs)-1)
			i += 3 + end + 2
		case doc[i] == '"':
			j := i + 1
			for j < len(doc) && doc[j] != '"' && doc[j] != '\n' {
				if doc[j] == '\\' {
					j++
				}
				j++
			}
			if j >= len(doc) || doc[j] != '"' {
				return "", nil, false
			}
			strs = append(strs, doc[i+1:j])
			fmt.Fprintf(&b, `"%d"`, len(strs)-1)
			i = j
		default:
			b.WriteByte(doc[i])
		}
	}
	return b.String(), strs, true
}

func floorMutation(name string) bool {
	for _, m := range mutations {
		if m.re.MatchString(name) {
			return true
		}
	}
	return name == "deleteRef" || name == "updateRef" || name == "updateRefs"
}

// mutationFields reads a GraphQL document's operations and returns the
// top-level fields of each mutation. A document it cannot follow (an
// unterminated string, unbalanced braces, a fragment or a spread, an
// operation keyword it does not know) is unreadable.
func mutationFields(doc string) ([]string, bool) {
	var b strings.Builder
	for i := 0; i < len(doc); i++ {
		if doc[i] != '"' {
			b.WriteByte(doc[i])
			continue
		}
		if strings.HasPrefix(doc[i:], `"""`) {
			end := strings.Index(doc[i+3:], `"""`)
			if end < 0 {
				return nil, false
			}
			i += 3 + end + 2
		} else {
			i++
			for i < len(doc) && doc[i] != '"' {
				if doc[i] == '\\' {
					i++
				}
				i++
			}
			if i >= len(doc) {
				return nil, false
			}
		}
		b.WriteString(`""`)
	}
	text := b.String()
	if strings.Contains(text, "...") || strings.Contains(text, "fragment") {
		return nil, false
	}
	var fields []string
	depth, parens := 0, 0
	op := ""
	for i := 0; i < len(text); {
		c := text[i]
		switch {
		case c == '{':
			if depth == 0 && op == "" {
				op = "query"
			}
			depth++
			i++
		case c == '}':
			depth--
			if depth < 0 {
				return nil, false
			}
			if depth == 0 {
				op = ""
			}
			i++
		case c == '(':
			parens++
			i++
		case c == ')':
			parens--
			if parens < 0 {
				return nil, false
			}
			i++
		case c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z':
			j := i
			for j < len(text) && (text[j] == '_' || text[j] >= 'a' && text[j] <= 'z' || text[j] >= 'A' && text[j] <= 'Z' || text[j] >= '0' && text[j] <= '9') {
				j++
			}
			name := text[i:j]
			next := strings.TrimLeft(text[j:], " \t\r\n,")
			switch {
			case depth == 0 && parens == 0 && op == "":
				switch name {
				case "query", "mutation", "subscription":
					op = name
				default:
					return nil, false
				}
				// An operation name and its variables follow until the brace.
				k := strings.IndexByte(text[j:], '{')
				if k < 0 {
					return nil, false
				}
				j += k
			case depth == 1 && parens == 0 && op == "mutation" && !strings.HasPrefix(next, ":"):
				fields = append(fields, name)
			}
			i = j
		default:
			i++
		}
	}
	if depth != 0 || parens != 0 {
		return nil, false
	}
	return fields, true
}

// rest judges a writing REST request by its path.
func (h *hits) rest(method string, seg []string, fields map[string]word) {
	for _, s := range seg {
		if s == ".." || s == "." || s == "" || strings.Contains(s, "%") {
			h.unsure("the request's path is encoded or climbs", Kinds...)
			return
		}
	}
	account := strings.ToLower(strings.Join(seg, "/"))
	switch {
	case accountSecrets.MatchString(account):
		h.deny(ClassSecret, "the request writes a credential or a secret on the forge")
		return
	case accountSettings.MatchString(account):
		h.ask(ClassSecret, "an organization settings write changes who or what may act on it")
		return
	}
	// gh fills {owner}/{repo} with the session's own repository; any other
	// names one the floor cannot tell is the session's.
	if len(seg) > 0 && seg[0] == "repos" && len(seg) >= 3 {
		if seg[1] != "{owner}" || seg[2] != "{repo}" {
			prev := h.elsewhere
			h.elsewhere = true
			defer func() { h.elsewhere = prev }()
		}
		seg = seg[3:]
	} else if len(seg) > 0 && seg[0] == "repositories" && len(seg) >= 2 {
		prev := h.elsewhere
		h.elsewhere = true
		defer func() { h.elsewhere = prev }()
		seg = seg[2:]
	} else {
		h.unsure("the request writes outside a repository path", Kinds...)
		return
	}
	p := strings.ToLower(strings.Join(seg, "/"))
	last := ""
	if len(seg) > 0 {
		last = strings.ToLower(seg[len(seg)-1])
	}
	switch {
	case p == "" && method == "DELETE":
		h.deny(ClassBranch, "deleting a repository deletes every branch on the forge")
	case p == "merges":
		base, ok := fields["base"]
		if !ok {
			base = word{"", false}
		}
		h.forgeMerge(base, "a forge merge")
	case p == "merge-upstream":
		// A fork's sync merges its upstream into the branch the request names.
		base, ok := fields["branch"]
		if !ok {
			base = word{"", false}
		}
		h.forgeMerge(base, "a fork's sync with its upstream")
	case strings.HasPrefix(p, "pulls/") && last == "merge":
		h.deny(ClassMerge, "merging a pull request no setting turned on is a human gate")
	case strings.HasSuffix(p, "/reviews") || strings.Contains(p, "/reviews/"):
		h.deny(ClassMessage, "a review is a message to a person")
	case strings.HasSuffix(p, "comments") || strings.Contains(p, "comments/") || last == "replies":
		h.deny(ClassMessage, "a comment is a message to a person")
	case p == "issues" || strings.HasPrefix(p, "issues/") && strings.Count(p, "/") == 1:
		h.ask(ClassMessage, "an issue can reach a person")
	case strings.HasPrefix(p, "git/ref"):
		h.refUpdate(method, seg, fields)
	case strings.HasPrefix(p, "branches/") && last == "rename" && len(seg) >= 3:
		h.otherBranch(word{strings.Join(seg[1:len(seg)-1], "/"), true}, "renaming a branch on the forge")
	case strings.HasPrefix(p, "branches/") || strings.HasPrefix(p, "rulesets") || strings.HasPrefix(p, "actions/permissions"):
		h.ask(ClassSecret, "a branch protection or ruleset write edits a guard the forge holds")
	case secretsPath.MatchString(p) || strings.HasPrefix(p, "keys"):
		h.deny(ClassSecret, "the request writes a secret or a credential on the forge")
	case p == "" || repoSettings.MatchString(p):
		h.ask(ClassSecret, "a repository settings write changes who or what may act on it")
	}
}

// accountSecrets are the credentials and secret stores of a user or an
// organization, outside any repository.
var accountSecrets = regexp.MustCompile(`^(user/(keys|gpg_keys|ssh_signing_keys)|(orgs/[^/]+|user)/(actions|dependabot|codespaces)/secrets|` +
	`authorizations|applications/[^/]+/(token|grant))(/|$)`)

// accountSettings are an organization's settings: who or what may act in it.
var accountSettings = regexp.MustCompile(`^orgs/[^/]+/(hooks|members|memberships|outside_collaborators|invitations|` +
	`teams|rulesets|actions/(variables|runners|permissions))(/|$)`)

// secretsPath are a repository's secret stores.
var secretsPath = regexp.MustCompile(`(^|/)(actions|dependabot|codespaces|agents)/secrets(/|$)|^environments/[^/]+/secrets(/|$)`)

// repoSettings are a repository's own settings: who may act on it, its
// variables, runners, hooks and environments.
var repoSettings = regexp.MustCompile(`^(collaborators|invitations|teams|actions/(variables|runners)|` +
	`environments|hooks|transfer|autolinks|pages|properties|vulnerability-alerts|automated-security-fixes|` +
	`private-vulnerability-reporting|interaction-limits)(/|$)`)

// refUpdate judges a write under git/refs: a deletion or a forced update of
// a branch other than the session's own.
func (h *hits) refUpdate(method string, seg []string, fields map[string]word) {
	ref := word{"", true}
	if len(seg) > 2 {
		ref.text = strings.Join(seg[2:], "/")
	} else if v, ok := fields["ref"]; ok {
		ref = v
	}
	force, given := fields["force"]
	switch {
	case method == "DELETE":
		h.otherBranch(ref, "deleting a branch on the forge")
	case given && !force.lit:
		h.unsure("a ref update's force field is an expansion", ClassBranch)
	case given && force.text != "false":
		h.otherBranch(ref, "a forced ref update")
	}
}
