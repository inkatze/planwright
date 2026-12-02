package floor

import (
	"path"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

// versionName is a ref spelled like a release tag.
var versionName = regexp.MustCompile(`^v?[0-9]+(\.[0-9]+)*([-+][0-9A-Za-z.]+)?$`)

// coreProtected is the protected set no configuration narrows.
var coreProtected = []string{"main", "master", "planwright/*/spec"}

// branchName strips the prefixes git accepts before a branch name.
func branchName(ref string) string {
	ref = strings.TrimPrefix(ref, "refs/")
	return strings.TrimPrefix(ref, "heads/")
}

func (h *hits) isProtected(ref string) bool {
	name := strings.ToLower(branchName(ref))
	for _, p := range append(append([]string{}, coreProtected...), h.protected...) {
		if ok, err := path.Match(strings.ToLower(p), name); ok || err != nil {
			return true
		}
	}
	return false
}

var gitBuiltins = wordSet(`add am annotate apply archive bisect blame branch bundle cat-file
check-attr check-ignore check-mailmap check-ref-format checkout checkout-index cherry cherry-pick
clean clone commit commit-graph commit-tree config count-objects credential describe diff
diff-files diff-index diff-tree difftool fast-export fast-import fetch fetch-pack filter-branch
filter-repo fmt-merge-msg for-each-ref format-patch fsck gc grep hash-object help index-pack init
interpret-trailers log ls-files ls-remote ls-tree mailinfo mailsplit maintenance merge merge-base
merge-file merge-index merge-tree mergetool mktag mktree multi-pack-index mv name-rev notes
pack-objects pack-redundant pack-refs patch-id prune prune-packed pull push range-diff read-tree
rebase reflog remote repack replace rerere reset restore rev-list rev-parse revert rm send-email
send-pack shortlog show show-branch show-index show-ref sparse-checkout stage stash status
stripspace submodule switch symbolic-ref tag unpack-file unpack-objects update-index update-ref
update-server-info var verify-commit verify-pack verify-tag version whatchanged worktree write-tree`)

func wordSet(s string) map[string]bool {
	m := map[string]bool{}
	for _, f := range strings.Fields(s) {
		m[f] = true
	}
	return m
}

// git judges a git command's arguments, the program name removed.
func (h *hits) git(args []word) { h.gitDepth(args, 0) }

func (h *hits) gitDepth(args []word, depth int) {
	aliases := map[string]word{}
	config := func(w word) {
		key, value, _ := strings.Cut(w.text, "=")
		if name, ok := strings.CutPrefix(strings.ToLower(key), "alias."); ok && w.lit && name != "" {
			aliases[name] = word{value, true}
			return
		}
		h.gitConfigArg(w)
	}
	i := 0
	for ; i < len(args); i++ {
		a := args[i]
		if !strings.HasPrefix(a.text, "-") {
			break
		}
		switch {
		case a.text == "-c" || a.text == "--config-env":
			i++
			if i < len(args) {
				if a.text == "-c" {
					config(args[i])
				} else {
					h.gitConfigArg(args[i])
				}
			}
		case strings.HasPrefix(a.text, "--config-env="):
			h.gitConfigArg(word{strings.TrimPrefix(a.text, "--config-env="), a.lit})
		case strings.HasPrefix(a.text, "-c") && len(a.text) > 2:
			config(word{a.text[2:], a.lit})
		case strings.HasPrefix(a.text, "--exec-path="):
			h.ask(ClassUnresolved, "git is pointed at another program directory")
		case a.text == "-C" || a.text == "--git-dir" || a.text == "--work-tree" ||
			a.text == "--namespace" || a.text == "--super-prefix" || a.text == "--attr-source":
			i++
		case !a.lit:
			h.ask(ClassUnresolved, "a git option is an expansion")
			return
		}
	}
	if i >= len(args) {
		return
	}
	if !args[i].lit {
		h.ask(ClassUnresolved, "the git subcommand is an expansion")
		return
	}
	sub, rest := args[i].text, args[i+1:]
	// Git ignores an alias that names one of its own commands.
	if value, ok := aliases[strings.ToLower(sub)]; ok && !gitBuiltins[sub] {
		switch {
		case depth >= maxShellDepth:
			h.ask(ClassUnresolved, "git aliases nest too deeply to read")
		case !strings.HasPrefix(value.text, "!") && strings.ContainsAny(value.text, `"'\`):
			h.ask(ClassUnresolved, "a git alias quotes its words, and git unquotes them")
		case strings.HasPrefix(value.text, "!"):
			src := []string{strings.TrimPrefix(value.text, "!")}
			for _, r := range rest {
				if !r.lit {
					h.ask(ClassUnresolved, "a shell alias receives an argument that is an expansion")
					return
				}
				src = append(src, r.text)
			}
			h.shell(strings.Join(src, " "), maxShellDepth-1)
		default:
			h.gitDepth(append(append(args[:i:i], lits(strings.Fields(value.text)...)...), rest...), depth+1)
		}
		return
	}
	if !gitBuiltins[sub] {
		h.ask(ClassUnresolved, "git "+sub+" is an alias or a command the floor does not know")
		return
	}
	h.tierGit(sub, rest)
	if sub == "send-pack" {
		h.tierGit("push", rest)
	}
	switch sub {
	case "checkout", "restore", "rm", "mv", "apply", "am", "checkout-index", "update-index", "reset", "stash", "clean":
		for _, a := range rest {
			if hit, _ := protectedPath(a.text, a.lit); hit && strings.ContainsAny(a.text, "./") {
				h.ask(ClassSelfPermission, "git "+sub+" writes a path that sets what the session may do")
			}
		}
	}
	switch sub {
	case "push", "send-pack":
		h.gitPush(rest)
	case "filter-branch", "filter-repo":
		h.deny(ClassHistoryPurge, "git "+sub+" rewrites history")
	case "update-ref":
		h.gitUpdateRef(rest)
	case "branch":
		h.gitBranch(rest)
	case "checkout", "switch":
		h.gitForceCreate(sub, rest)
	case "worktree":
		if len(rest) > 0 && rest[0].text == "add" {
			h.gitForceCreate(sub, rest[1:])
		}
	case "fetch":
		h.gitFetch(rest)
	case "merge", "pull":
		h.gitMerge(sub, rest)
	case "config":
		h.gitConfig(rest)
	case "send-email":
		h.deny(ClassMessage, "git send-email sends mail")
	case "submodule", "bisect", "rebase":
		h.gitRuns(sub, rest)
	}
}

// gitConfigArg judges one -c or --config-env assignment.
func (h *hits) gitConfigArg(w word) {
	key, _, _ := strings.Cut(strings.ToLower(w.text), "=")
	switch {
	case key == "core.hookspath":
		h.deny(ClassSelfPermission, "git configuration moves the hooks that back the guards")
	case strings.HasPrefix(key, "alias."):
		h.ask(ClassUnresolved, "a git alias may rename a reserved act")
	case strings.Contains(key, "$") || (!w.lit && !strings.Contains(w.text, "=")):
		h.ask(ClassUnresolved, "a git configuration key is an expansion")
	case strings.HasSuffix(key, ".push") || strings.HasSuffix(key, ".pushurl") ||
		strings.HasSuffix(key, "insteadof") || strings.HasSuffix(key, ".mirror") || key == "include.path":
		h.ask(ClassUnresolved, "git configuration changes what a push sends or where")
	case strings.HasPrefix(key, "remote.") && strings.HasSuffix(key, ".fetch"):
		h.ask(ClassUnresolved, "git configuration changes which branches a fetch writes")
	}
}

// configValued are git config options that take the next word as their value,
// so a read verb in that place reads nothing.
var configValued = wordSet(`--comment --file -f --blob --type -t --default --value --fixed-value --url`)

func (h *hits) gitConfig(args []word) {
	var words []word
	for i := 0; i < len(args); i++ {
		if configValued[args[i].text] {
			i++
			continue
		}
		words = append(words, args[i])
	}
	for _, a := range words {
		if a.text == "--get" || a.text == "--get-all" || a.text == "--list" || a.text == "-l" ||
			a.text == "get" || a.text == "list" || a.text == "--get-regexp" {
			return
		}
	}
	for _, a := range words {
		switch {
		case a.text == "-e" || a.text == "--edit" || a.text == "edit":
			h.ask(ClassUnresolved, "git configuration is edited by hand")
		case a.lit && strings.Contains(a.text, "."):
			h.gitConfigArg(a)
		case !a.lit:
			h.ask(ClassUnresolved, "a git configuration argument is an expansion")
		}
	}
}

// gitRuns covers subcommands that run a shell command given as an argument.
func (h *hits) gitRuns(sub string, args []word) {
	for i, a := range args {
		switch {
		case sub == "submodule" && a.text == "foreach",
			sub == "bisect" && a.text == "run",
			sub == "rebase" && (a.text == "-x" || a.text == "--exec"):
			var text []string
			for _, s := range args[i+1:] {
				if !s.lit {
					h.ask(ClassUnresolved, "git "+sub+" runs text that is an expansion")
					return
				}
				if strings.HasPrefix(s.text, "--") && len(text) == 0 {
					continue
				}
				text = append(text, s.text)
				if sub == "rebase" {
					break
				}
			}
			h.shell(strings.Join(text, " "), maxShellDepth-1)
			return
		case sub == "rebase" && strings.HasPrefix(a.text, "--exec="):
			h.shellText(word{strings.TrimPrefix(a.text, "--exec="), a.lit}, maxShellDepth-2)
		}
	}
}

// pushDanger maps the long push options that are reserved acts. Git accepts
// any unambiguous prefix, so a prefix of one counts as it.
var pushDanger = []struct {
	opt   string
	class Class
	why   string
}{
	{"--force", ClassForcePush, "a forced push"},
	{"--force-with-lease", ClassForcePush, "a leased force push"},
	{"--mirror", ClassForcePush, "a mirror push"},
	{"--delete", ClassRemoteDelete, "a remote branch deletion"},
	{"--prune", ClassRemoteDelete, "a pruning push deletes remote branches"},
	{"--all", ClassProtectedPush, "a push of every branch"},
	{"--branches", ClassProtectedPush, "a push of every branch"},
}

// pushBenign are complete spellings that share a prefix with a reserved one.
var pushBenign = wordSet(`--force-if-includes --no-force-if-includes --no-force-with-lease
--no-force --no-mirror --no-delete --no-prune --no-all --atomic --no-atomic --dry-run --porcelain
--progress --no-progress --quiet --verbose --set-upstream --verify --no-verify --thin --no-thin
--signed --no-signed --ipv4 --ipv6 --follow-tags --no-follow-tags --tags`)

var pushValued = wordSet(`--repo --receive-pack --exec --push-option --recurse-submodules -o`)

// gitPush judges a push by its options and by where each refspec lands.
func (h *hits) gitPush(args []word) {
	var pos []word
	remoteGiven, deleting := false, false
	for i := 0; i < len(args); i++ {
		a := args[i]
		t := a.text
		switch {
		case !a.lit && (t == "" || strings.HasPrefix(t, "$") || strings.HasPrefix(t, "-")):
			h.ask(ClassUnresolved, "a push argument is an expansion")
			pos = append(pos, a)
		case t == "--":
			pos = append(pos, args[i+1:]...)
			i = len(args)
		case strings.HasPrefix(t, "--"):
			name, _, eq := strings.Cut(t, "=")
			if pushValued[name] {
				remoteGiven = remoteGiven || name == "--repo"
				if !eq {
					i++
				}
				continue
			}
			if name == "--tags" || name == "--follow-tags" {
				h.ask(ClassRelease, "pushing tags can publish a release")
			}
			if pushBenign[name] {
				continue
			}
			for _, d := range pushDanger {
				if len(name) > 2 && strings.HasPrefix(d.opt, name) {
					h.deny(d.class, d.why+" is a human gate")
					if d.opt == "--mirror" {
						h.deny(ClassProtectedPush, "a mirror push reaches every branch")
						h.deny(ClassRemoteDelete, "a mirror push deletes remote branches")
					}
					deleting = deleting || d.opt == "--delete"
				}
			}
		case strings.HasPrefix(t, "-") && len(t) > 1:
			for j, c := range t[1:] {
				if c == 'f' {
					h.deny(ClassForcePush, "a forced push is a human gate")
				}
				if c == 'd' {
					h.deny(ClassRemoteDelete, "a remote branch deletion is a human gate")
					deleting = true
				}
				if c == 'o' {
					if j == len(t)-2 {
						i++
					}
					break
				}
			}
		default:
			pos = append(pos, a)
		}
	}
	if !remoteGiven && len(pos) > 0 {
		pos = pos[1:]
	}
	if len(pos) == 0 {
		h.ask(ClassUnresolved, "the push names no destination, so configuration decides it")
		return
	}
	for n, p := range pos {
		if p.text == "tag" && n+1 < len(pos) {
			h.ask(ClassRelease, "pushing a tag can publish a release")
			continue
		}
		h.refspec(p, deleting)
	}
}

func (h *hits) refspec(p word, deleting bool) {
	t := p.text
	if strings.HasPrefix(t, "+") {
		h.deny(ClassForcePush, "a forced refspec is a human gate")
		t = t[1:]
	}
	src, dst, colon := strings.Cut(t, ":")
	switch {
	case colon && src == "" && dst == "":
		h.deny(ClassProtectedPush, "the matching refspec pushes every branch")
		return
	case colon && src == "":
		h.deny(ClassRemoteDelete, "an empty source deletes the remote branch")
	case !colon:
		dst = src
	}
	if !p.lit || strings.ContainsAny(dst, "*$@{}~^\\") {
		h.ask(ClassUnresolved, "the push destination is an expansion or a pattern")
	}
	if deleting {
		return
	}
	switch {
	case dst == "" || (!colon && (dst == "HEAD" || dst == "@")):
		h.ask(ClassUnresolved, "the push destination is whatever branch HEAD names")
	case strings.HasPrefix(dst, "refs/tags/") || strings.HasPrefix(dst, "tags/"):
		h.deny(ClassRelease, "pushing a tag publishes a release")
	case versionName.MatchString(dst):
		h.ask(ClassRelease, "the pushed name reads as a version tag")
	case h.isProtected(dst):
		h.deny(ClassProtectedPush, "a push to a protected branch is a human gate")
	}
}

func (h *hits) gitUpdateRef(args []word) {
	for _, a := range args {
		switch {
		case a.text == "--stdin":
			h.ask(ClassUnresolved, "update-ref reads its refs from input")
		case !a.lit:
			h.ask(ClassUnresolved, "an update-ref argument is an expansion")
		case !strings.HasPrefix(a.text, "-") && strings.HasPrefix(a.text, "refs/heads/") && h.isProtected(a.text):
			h.deny(ClassProtectedRewrite, "update-ref moves a protected branch")
		}
	}
}

// gitBranch refuses a forced create, move or copy naming a protected branch.
func (h *hits) gitBranch(args []word) {
	force, named := false, false
	for _, a := range args {
		switch {
		case !a.lit:
			h.ask(ClassUnresolved, "a git branch argument is an expansion")
		case strings.HasPrefix(a.text, "--"):
			for _, o := range []string{"--force", "--move", "--copy"} {
				force = force || (len(a.text) > 2 && strings.HasPrefix(o, a.text))
			}
		case strings.HasPrefix(a.text, "-"):
			force = force || strings.ContainsAny(a.text, "fMCmc")
		default:
			named = named || h.isProtected(a.text)
		}
	}
	if force && named {
		h.deny(ClassProtectedRewrite, "git branch moves a protected branch")
	}
}

// gitFetch refuses a fetch that writes a protected local branch by name, and
// asks for one whose pattern may write one: what it writes depends on which
// branches the source holds.
func (h *hits) gitFetch(args []word) {
	for _, a := range args {
		if strings.HasPrefix(a.text, "-") {
			continue
		}
		_, dst, ok := strings.Cut(strings.TrimPrefix(a.text, "+"), ":")
		switch {
		case !ok || !a.lit || dst == "":
		case strings.Contains(dst, "*"):
			if h.patternReachesProtected(dst) {
				h.ask(ClassUnresolved, "the fetch pattern may write a protected branch")
			}
		case h.isProtected(dst):
			h.deny(ClassProtectedRewrite, "the fetch writes a protected branch")
		}
	}
}

// patternReachesProtected reports a refspec pattern that matches a protected
// branch. A refspec's star matches across slashes, unlike a path glob's.
func (h *hits) patternReachesProtected(pattern string) bool {
	pre, suf, _ := strings.Cut(strings.ToLower(branchName(pattern)), "*")
	for _, p := range append(append([]string{}, coreProtected...), h.protected...) {
		name := strings.ReplaceAll(strings.ToLower(p), "*", "x")
		if len(name) >= len(pre)+len(suf) && strings.HasPrefix(name, pre) && strings.HasSuffix(name, suf) {
			return true
		}
	}
	return false
}

// pullRebases reports a pull that rebases rather than merges. The last of its
// rebase options wins, and only a value git reads as a rebase counts.
func pullRebases(args []word) bool {
	rebase := false
	for _, a := range args {
		switch {
		case a.text == "-r" || a.text == "--rebase":
			rebase = true
		case strings.HasPrefix(a.text, "--rebase="):
			rebase = a.lit && wordSet("true yes on 1 merges m interactive i")[strings.ToLower(strings.TrimPrefix(a.text, "--rebase="))]
		case a.text == "--no-rebase" || strings.HasPrefix(a.text, "--rebase") || !a.lit:
			rebase = false
		}
	}
	return rebase
}

// gitMerge judges a base merge. The tower and mission control merge nothing.
// A worker merges the pull request's base or its own branch's remote branch,
// at the worker_base_merge value its session carries.
func (h *hits) gitMerge(sub string, args []word) {
	if sub == "pull" {
		h.gitFetch(args)
		// A pull that rebases is a rewrite of the session's own commits, judged
		// as a rebase, not a merge.
		if pullRebases(args) {
			h.tierGit("rebase", args)
			return
		}
	}
	for _, a := range args {
		if a.text == "--abort" || a.text == "--quit" || a.text == "--continue" {
			return
		}
	}
	switch h.tier {
	case call.Tower, call.MissionControl:
		h.deny(ClassMerge, "this tier merges nothing")
		return
	}
	if h.policy["worker_base_merge"] == "deny" {
		h.deny(ClassMerge, "the session's worker_base_merge is deny")
		return
	}
	var refs []word
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a.text == "-m" || a.text == "-F" || a.text == "--strategy" || a.text == "-s" || a.text == "-X" || a.text == "--depth":
			i++
		case a.text == "-":
			h.ask(ClassUnresolved, "the merge takes the previously checked-out branch, which the call does not name")
		case strings.HasPrefix(a.text, "-"):
		default:
			refs = append(refs, a)
		}
	}
	if sub == "pull" && len(refs) > 0 {
		refs = refs[1:]
	}
	own := map[string]bool{"main": true, "master": true}
	if h.branch != "" {
		own[h.branch] = true
	}
	for _, r := range refs {
		name := strings.TrimPrefix(strings.TrimPrefix(strings.TrimPrefix(r.text, "refs/"), "remotes/"), "origin/")
		switch {
		case !r.lit:
			h.ask(ClassUnresolved, "the merged branch is an expansion")
		case !own[name]:
			h.deny(ClassMerge, "the merge takes a branch that is neither the base nor the session's own")
		}
	}
}

// gitForceCreate refuses a create that resets a protected branch, its name
// given apart, attached (-Bmain, --force-create=main) or after other short
// options (-fB main).
func (h *hits) gitForceCreate(sub string, args []word) {
	for i, a := range args {
		var name word
		found := false
		long, value, eq := strings.Cut(a.text, "=")
		switch {
		case strings.HasPrefix(long, "--") && len(long) >= len("--force-c") && strings.HasPrefix("--force-create", long):
			found = true
			if eq {
				name = word{value, a.lit}
			} else if i+1 < len(args) {
				name = args[i+1]
			}
		case len(a.text) > 1 && a.text[0] == '-' && a.text[1] != '-':
			if j := strings.IndexAny(a.text[1:], "BC"); j >= 0 {
				found = true
				if rest := a.text[2+j:]; rest != "" {
					name = word{rest, a.lit}
				} else if i+1 < len(args) {
					name = args[i+1]
				}
			}
		}
		switch {
		case !found || name.text == "" && name.lit:
		case !name.lit:
			h.ask(ClassUnresolved, "git "+sub+" resets a branch named by an expansion")
		case h.isProtected(name.text):
			h.deny(ClassProtectedRewrite, "git "+sub+" resets a protected branch")
		}
	}
}
