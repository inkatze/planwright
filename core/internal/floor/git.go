package floor

import (
	"path"
	"regexp"
	"strings"
)

// coreProtected is the protected set no configuration narrows.
var coreProtected = []string{"main", "master", "planwright/*/spec"}

// specBranch is a spec's branch, its amendment branches and its rework
// branch, which count as another branch even for the session they belong to.
var specBranch = regexp.MustCompile(`^planwright/[^/]+/(spec|spec-rework|amendment-[^/]+)$`)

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

// ownBranch reports the unit branch the session's row names, when it is
// neither protected nor a spec branch.
func (h *hits) ownBranch(ref string) bool {
	name := branchName(ref)
	return h.branch != "" && name == h.branch && !h.isProtected(name) && !specBranch.MatchString(strings.ToLower(name))
}

// otherBranch judges a force-push or a forge deletion of the ref w names: a
// tag or the session's own unit branch passes, an unreadable ref asks, and
// any other branch is denied.
func (h *hits) otherBranch(w word, what string) {
	ref := w.text
	switch {
	case !w.lit || ref == "" || ref == "HEAD" || ref == "@" || strings.ContainsAny(ref, "*$@{}~^\\"):
		h.unsure(what+" names a branch the floor cannot read", ClassBranch)
	case strings.HasPrefix(ref, "refs/tags/") || strings.HasPrefix(ref, "tags/"):
	case h.ownBranch(ref) && (h.elsewhere || h.repoMoved):
		h.unsure(what+" of the session's branch name may land in another repository, where it is another branch", ClassBranch)
	case h.ownBranch(ref):
	default:
		h.deny(ClassBranch, what+" of a branch other than the session's own unit branch is a human gate")
	}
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
	// pushes are the remote.<name>.push refspecs the call sets, which a push
	// naming no refspec of its own sends.
	var pushes []word
	config := func(w word) {
		key, value, _ := strings.Cut(w.text, "=")
		lower := strings.ToLower(key)
		if name, ok := strings.CutPrefix(lower, "alias."); ok && w.lit && name != "" {
			aliases[name] = word{value, true}
			return
		}
		if strings.HasPrefix(lower, "remote.") && strings.HasSuffix(lower, ".push") && strings.Count(lower, ".") >= 2 &&
			strings.Contains(w.text, "=") {
			pushes = append(pushes, word{value, w.lit})
			return
		}
		h.gitConfigArg(w)
	}
	// foreign is set when a global option points git at another repository.
	foreign := false
	i := 0
	for ; i < len(args); i++ {
		a := args[i]
		if !strings.HasPrefix(a.text, "-") {
			break
		}
		switch {
		case a.text == "-C" && i+1 < len(args):
			i++
			d := args[i]
			foreign = foreign || !d.lit || d.text != "." && (h.cwd == "" || path.Clean(d.text) != path.Clean(h.cwd))
		case a.text == "--git-dir" || strings.HasPrefix(a.text, "--git-dir="):
			foreign = true
			if a.text == "--git-dir" {
				i++
			}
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
			h.unsure("git is pointed at another program directory", Kinds...)
		case a.text == "-C" || a.text == "--work-tree" ||
			a.text == "--namespace" || a.text == "--super-prefix" || a.text == "--attr-source":
			i++
		case !a.lit:
			h.unsure("a git option is an expansion", Kinds...)
			return
		}
	}
	if i >= len(args) {
		return
	}
	if !args[i].lit {
		h.unsure("the git subcommand is an expansion", Kinds...)
		return
	}
	sub, rest := args[i].text, args[i+1:]
	// Git ignores an alias that names one of its own commands.
	if value, ok := aliases[strings.ToLower(sub)]; ok && !gitBuiltins[sub] {
		switch {
		case depth >= maxShellDepth:
			h.unsure("git aliases nest too deeply to read", Kinds...)
		case !strings.HasPrefix(value.text, "!") && strings.ContainsAny(value.text, `"'\`):
			h.unsure("a git alias quotes its words, and git unquotes them", Kinds...)
		case strings.HasPrefix(value.text, "!"):
			src := []string{strings.TrimPrefix(value.text, "!")}
			for _, r := range rest {
				if !r.lit {
					h.unsure("a shell alias receives an argument that is an expansion", Kinds...)
					return
				}
				src = append(src, r.text)
			}
			// A shell alias runs in the repository the global options name.
			h.elsewhereIf(foreign, func() { h.shell(strings.Join(src, " "), maxShellDepth-1) })
		default:
			h.gitDepth(append(append(args[:i:i], lits(strings.Fields(value.text)...)...), rest...), depth+1)
		}
		return
	}
	if sub == "credential" || strings.HasPrefix(sub, "credential-") {
		h.deny(ClassSecret, "git "+sub+" reads or writes a forge credential")
		return
	}
	if !gitBuiltins[sub] {
		h.unsure("git "+sub+" is an alias or a command the floor does not know", Kinds...)
		return
	}
	switch sub {
	case "checkout", "restore", "rm", "mv", "apply", "am", "checkout-index", "update-index", "reset", "stash", "clean":
		h.gitPaths(sub, rest)
	}
	h.gitOutputs(sub, rest)
	h.gitPrograms(sub, rest)
	switch sub {
	case "push", "send-pack":
		prev := h.elsewhere
		h.elsewhere = h.elsewhere || foreign
		h.gitPush(rest, pushes)
		h.elsewhere = prev
	case "config":
		h.gitConfig(rest)
	case "send-email":
		h.deny(ClassMessage, "git send-email sends mail")
	case "submodule", "bisect", "rebase":
		h.gitRuns(sub, rest)
	}
}

// gitPaths judges the paths a git subcommand writes into the work tree. A
// pathspec's magic prefix (:(top), :/) is read past; restoring the whole tree
// from another commit can rewrite any tracked file, settings included.
func (h *hits) gitPaths(sub string, args []word) {
	var before []word
	dashes, whole, source := false, false, false
	valued := false // the word before was a restore option taking a value
	// A checkout that makes a branch names a branch and a start point, never
	// a pathspec.
	creates, listed := false, false
	for _, a := range args {
		if a.text == "--" {
			break
		}
		short := len(a.text) > 1 && a.text[0] == '-' && a.text[1] != '-'
		creates = creates || sub == "checkout" && (short && strings.ContainsAny(a.text[1:], "bBt") ||
			a.text == "--orphan" || a.text == "--track" || strings.HasPrefix(a.text, "--track="))
	}
	for _, a := range args {
		t := a.text
		isValue := valued
		optionValue := valued && a.lit
		// Restore's operands are all pathspecs; checkout's are those after --,
		// or every one after the first, which names the commit.
		pathspec := !isValue && (dashes || !strings.HasPrefix(a.text, "-")) &&
			(sub == "restore" || sub == "checkout" && !creates && (dashes || len(before) > 0))
		long := ""
		if sub == "restore" && !dashes && strings.HasPrefix(t, "--") {
			name, _, eq := strings.Cut(t, "=")
			if long = longOption(name, restoreLong); eq {
				long += "="
			}
		}
		// A short-option bundle (-Ws, -qsREV): s names the source, taking the
		// rest of the bundle as its value, or the next word when it is last.
		shortSource, shortValued := false, false
		if sub == "restore" && !dashes && len(t) > 1 && t[0] == '-' && t[1] != '-' {
			if j := strings.IndexAny(t[1:], "sU"); j >= 0 && t[1+j] == 's' {
				shortSource, shortValued = true, j+2 == len(t)
			}
		}
		valued = !dashes && a.lit && (sub == "restore" && (shortValued || long == "--source" || long == "--pathspec-from-file") ||
			sub == "checkout" && checkoutValued(t))
		switch {
		case t == "--":
			dashes = true
			continue
		case sub == "restore" && (strings.HasPrefix(long, "--source") || shortSource):
			source = true
		case sub == "read-tree" || sub == "checkout-index":
		case !dashes && !isValue && !strings.HasPrefix(t, "-"):
			before = append(before, a)
		}
		if strings.HasPrefix(t, ":(") {
			if _, after, ok := strings.Cut(t, ")"); ok {
				t = after
			}
		} else if strings.HasPrefix(t, ":/") {
			t = strings.TrimPrefix(t, ":/")
		}
		// An operand after -- is a path, and so is any restore operand but the
		// literal value of -s, --source or --pathspec-from-file; elsewhere a bare
		// name may be a branch, so only one shaped like a path is judged. An
		// expansion or glob that may name a guarded file asks.
		isPath := strings.ContainsAny(t, "./") || dashes ||
			sub == "restore" && !optionValue && !strings.HasPrefix(a.text, "-")
		if hit, _ := protectedPath(t, a.lit); hit && isPath {
			h.unsure("git "+sub+" writes a path that sets what the session may do", ClassSecret)
		}
		// Only a plain literal path restores no more than it names: magic, an
		// exclude, the top, a .. segment, a glob or a list read from a file may
		// cover the whole tree.
		if (pathspec && (!plainPath(a) || mayHoldGuarded(a.text))) || strings.HasPrefix(long, "--pathspec-from-file") {
			whole = true
		}
		// git takes any unique prefix; --pathspec-f is shared with --pathspec-file-nul.
		listed = listed || sub == "checkout" && !dashes && strings.HasPrefix(t, "--pathspec-fr")
	}
	if sub == "checkout" && (dashes && len(before) > 0 || !dashes && len(before) > 1) {
		source = true
	}
	// A checkout from a commit whose pathspecs are read from a file.
	if listed && len(before) > 0 {
		source, whole = true, true
	}
	if whole && source {
		h.unsure("git "+sub+" restores the whole tree from another commit, settings included", ClassSecret)
	}
}

// plainPath reports a pathspec that names one path as written.
func plainPath(a word) bool {
	if !a.lit || a.text == "" || strings.HasPrefix(a.text, ":") || strings.ContainsAny(a.text, "*?[") {
		return false
	}
	clean := path.Clean(a.text)
	return clean != "." && clean != "/" && clean != ".." && !strings.HasPrefix(clean, "../")
}

// checkoutValued reports a checkout option that takes the next word as its
// value, by git's unique-prefix rule (--pathspec-f is shared with
// --pathspec-file-nul).
func checkoutValued(t string) bool {
	return len(t) >= 3 && strings.HasPrefix("--conflict", t) ||
		len(t) >= len("--pathspec-fr") && strings.HasPrefix("--pathspec-from-file", t)
}

// guardedDirs are the directories that hold the files protectedPath guards.
var guardedDirs = wordSet(`.claude .git .githooks githooks hooks config .config doctrine scripts tests planwright`)

// mayHoldGuarded reports a pathspec that may be a directory holding a guarded
// file: one written with a trailing slash, or one of guardedDirs.
func mayHoldGuarded(p string) bool {
	clean := strings.ToLower(path.Clean(p))
	seg := strings.Split(clean, "/")
	return strings.HasSuffix(p, "/") || guardedDirs[seg[len(seg)-1]]
}

// gitOutputs judges the files and directories git subcommands write by name,
// and the paths git apply and am take from a patch.
func (h *hits) gitOutputs(sub string, args []word) {
	valueOf := func(i int, short string, long ...string) (word, int, bool) {
		a := args[i]
		if short != "" && a.text == short || slicesContain(long, a.text) {
			if i+1 < len(args) {
				return args[i+1], i + 1, true
			}
			return word{}, i, false
		}
		for _, l := range long {
			if v, ok := strings.CutPrefix(a.text, l+"="); ok {
				return word{v, a.lit}, i, true
			}
		}
		if short != "" && strings.HasPrefix(a.text, short) && len(a.text) > len(short) && !strings.HasPrefix(a.text, "--") {
			return word{a.text[len(short):], a.lit}, i, true
		}
		return word{}, i, false
	}
	var pos []word
	for i := 0; i < len(args); i++ {
		var out word
		var ok bool
		switch sub {
		case "diff", "log", "show", "range-diff":
			out, i, ok = valueOf(i, "", "--output")
		case "format-patch":
			if out, i, ok = valueOf(i, "-o", "--output-directory"); !ok {
				out, i, ok = valueOf(i, "", "--output")
			}
		case "archive":
			out, i, ok = valueOf(i, "-o", "--output")
		case "clone", "init":
			if out, i, ok = valueOf(i, "", "--separate-git-dir"); ok {
				break
			}
			if t := args[i].text; strings.HasPrefix(t, "--template") {
				h.unsure("git "+sub+" copies hooks from a template directory", ClassSecret)
			} else if cloneValued[t] {
				i++
			} else if !strings.HasPrefix(t, "-") {
				pos = append(pos, args[i])
			}
		}
		if ok {
			h.writeTarget(out, "git "+sub)
		}
	}
	switch {
	case sub == "clone" && len(pos) > 1:
		h.writeTarget(pos[1], "git clone")
	case sub == "init" && len(pos) > 0:
		h.writeTarget(pos[0], "git init")
	case sub == "bundle" && len(args) > 1 && args[0].text == "create":
		for _, a := range args[1:] {
			if !strings.HasPrefix(a.text, "-") {
				h.writeTarget(a, "git bundle")
				break
			}
		}
	case sub == "apply" || sub == "am":
		for _, a := range args {
			if a.text == "--check" || a.text == "--stat" || a.text == "--numstat" || a.text == "--summary" ||
				a.text == "--abort" || a.text == "--show-current-patch" || a.text == "--continue" || a.text == "--skip" ||
				a.text == "--quit" || a.text == "--resolved" {
				return
			}
		}
		h.unsure("git "+sub+" writes the paths the patch names", ClassSecret)
	case sub == "read-tree" && hasShort(args, 'u'), sub == "checkout-index" && (hasShort(args, 'a') || hasArg(args, "--all")):
		h.unsure("git "+sub+" writes the whole tree, settings included", ClassSecret)
	}
}

// restoreLong are git restore's long options, which git accepts by any
// prefix that names one of them alone.
var restoreLong = strings.Fields(`--source --staged --worktree --ignore-unmerged --overlay --no-overlay
--quiet --recurse-submodules --no-recurse-submodules --progress --no-progress --merge --conflict --ours
--theirs --patch --unified --inter-hunk-context --ignore-skip-worktree-bits --pathspec-from-file
--pathspec-file-nul`)

// longOption resolves a long option as git's option parser does: the exact
// name, else the one option it is a unique prefix of; "" when it names none
// or is ambiguous.
func longOption(name string, opts []string) string {
	found := ""
	for _, o := range opts {
		if o == name {
			return o
		}
		if strings.HasPrefix(o, name) {
			if found != "" {
				return ""
			}
			found = o
		}
	}
	return found
}

var cloneValued = wordSet(`-b --branch -o --origin -c --config --depth --reference --reference-if-able
-u --upload-pack -j --jobs --filter --server-option --shallow-since --shallow-exclude --bundle-uri
--object-format --ref-format --initial-branch`)

func slicesContain(list []string, s string) bool {
	for _, l := range list {
		if l == s {
			return true
		}
	}
	return false
}

// hasShort reports a short option given alone or bundled (-fa holds -a).
func hasShort(args []word, c byte) bool {
	for _, a := range args {
		if len(a.text) > 1 && a.text[0] == '-' && a.text[1] != '-' && strings.IndexByte(a.text[1:], c) >= 0 {
			return true
		}
	}
	return false
}

func hasArg(args []word, s string) bool {
	for _, a := range args {
		if a.text == s {
			return true
		}
	}
	return false
}

// configValue is the value of a key=value configuration word.
func configValue(w string) string {
	_, v, _ := strings.Cut(w, "=")
	return v
}

// inertKey reports a key whose value is an editor or a pager, which an inert
// value leaves harmless.
func inertKey(key string) bool {
	return key == "core.editor" || key == "core.pager" || key == "sequence.editor" || strings.HasPrefix(key, "pager.")
}

// programKey reports a git configuration key whose value is a program or a
// command line git runs.
func programKey(key string) bool {
	switch key {
	case "core.fsmonitor", "core.pager", "core.editor", "core.sshcommand", "core.askpass", "core.gitproxy",
		"sequence.editor", "diff.external", "diff.tool", "merge.tool", "gpg.program", "credential.helper",
		"uploadpack.packobjectshook", "sendemail.sendmailcmd", "web.browser", "core.alternaterefscommand":
		return true
	}
	parts := strings.Split(key, ".")
	last := parts[len(parts)-1]
	switch {
	case len(parts) < 3:
		return false
	case parts[0] == "filter" && (last == "clean" || last == "smudge" || last == "process"),
		parts[0] == "diff" && (last == "textconv" || last == "command"),
		parts[0] == "merge" && last == "driver",
		parts[0] == "credential" && last == "helper",
		parts[0] == "gpg" && last == "program",
		(parts[0] == "difftool" || parts[0] == "mergetool") && (last == "cmd" || last == "path"),
		parts[0] == "pager":
		return true
	}
	return false
}

// gitConfigArg judges one configuration assignment or key.
func (h *hits) gitConfigArg(w word) {
	key, _, _ := strings.Cut(strings.ToLower(w.text), "=")
	switch {
	case key == "core.hookspath":
		h.deny(ClassSecret, "git configuration moves the hooks that back the guards")
	case strings.HasPrefix(key, "alias."):
		h.unsure("a git alias may rename an act", Kinds...)
	case strings.Contains(key, "$") || (!w.lit && !strings.Contains(w.text, "=")):
		h.unsure("a git configuration key is an expansion", Kinds...)
	case key == "protocol.allow" || key == "protocol.ext.allow":
		h.unsure("git configuration allows a transport that runs a command", Kinds...)
	case key == "include.path" || strings.HasPrefix(key, "includeif."):
		h.unsure("git configuration includes a file the call does not show", Kinds...)
	case strings.HasSuffix(key, ".push") || strings.HasSuffix(key, ".mirror"):
		h.unsure("git configuration changes what a push sends, which may force or delete a branch", ClassBranch)
	case strings.HasSuffix(key, ".pushurl") || strings.HasSuffix(key, "insteadof"):
		// The session's own branch is its own only in its own repository.
		h.unsure("git configuration changes where a push lands, so a push of the session's branch may force another repository's", ClassBranch)
	case (programKey(key) || strings.HasPrefix(key, "pager.")) && !(w.lit && inertKey(key) && strings.Contains(w.text, "=") && inert[configValue(w.text)]):
		h.unsure("git configuration names a program git runs", Kinds...)
	}
}

// configValued are git config options that take the next word as their value,
// so a read verb in that place reads nothing.
var configValued = wordSet(`--comment --file -f --blob --type -t --default --value --fixed-value --url`)

func (h *hits) gitConfig(args []word) {
	var words, files []word
	for i := 0; i < len(args); i++ {
		t := args[i].text
		if v, ok := strings.CutPrefix(t, "--file="); ok {
			files = append(files, word{v, args[i].lit})
			continue
		}
		if len(t) > 2 && strings.HasPrefix(t, "-f") && !strings.HasPrefix(t, "--") {
			files = append(files, word{t[2:], args[i].lit})
			continue
		}
		if configValued[t] {
			if (t == "--file" || t == "-f") && i+1 < len(args) {
				files = append(files, args[i+1])
			}
			i++
			continue
		}
		words = append(words, args[i])
	}
	verb := true // a get or list subcommand is the first word that is no option
	for _, a := range words {
		if a.text == "--get" || a.text == "--get-all" || a.text == "--list" || a.text == "-l" ||
			a.text == "--get-regexp" || verb && (a.text == "get" || a.text == "list") {
			return
		}
		verb = verb && strings.HasPrefix(a.text, "-")
	}
	for i, a := range words {
		switch a.text {
		case "--remove-section", "remove-section", "--rename-section", "rename-section":
			if i+1 < len(words) && (!words[i+1].lit || strings.EqualFold(words[i+1].text, "core")) {
				h.deny(ClassSecret, "git configuration removes the core section, which holds the hooks path that backs the guards")
			}
		}
	}
	for _, a := range words {
		switch {
		case a.text == "-e" || a.text == "--edit" || a.text == "edit":
			h.unsure("git configuration is edited by hand", Kinds...)
		case a.lit && strings.Contains(a.text, "."):
			h.gitConfigArg(a)
		case !a.lit:
			h.unsure("a git configuration argument is an expansion", Kinds...)
		}
	}
	for _, f := range files {
		h.writeTarget(f, "git config")
	}
}

// filterOptions are filter-branch's options whose value is shell text it
// evaluates; it reads them only by their full names.
var filterOptions = wordSet(`--setup --env-filter --tree-filter --index-filter --parent-filter --msg-filter
--commit-filter --tag-name-filter`)

// longPrefix reports a long option written as opt or as a prefix of it at
// least min long, as git's option parser accepts it.
func longPrefix(name, opt string, min int) bool {
	return len(name) >= min && strings.HasPrefix(opt, name)
}

// gitPrograms judges options that make git run a program the call names: a
// remote's upload or receive program, a pager, a diff command, an ext::
// transport, and filter-branch's filters, whose text is read as shell.
func (h *hits) gitPrograms(sub string, args []word) {
	ask := func(what string) { h.unsure("git "+sub+" "+what, Kinds...) }
	dashes := false
	for i, a := range args {
		t := a.text
		if strings.HasPrefix(strings.ToLower(t), "ext::") {
			ask("reaches a remote through a command the URL names")
			continue
		}
		if t == "--" {
			dashes = true
		}
		if dashes {
			continue
		}
		name, value, eq := strings.Cut(t, "=")
		switch sub {
		case "push", "send-pack", "archive":
			if longPrefix(name, "--exec", 4) || sub != "archive" && longPrefix(name, "--receive-pack", 5) {
				ask("runs a program it names for the remote")
			}
		case "fetch", "pull", "clone", "ls-remote", "fetch-pack":
			if longPrefix(name, "--upload-pack", 5) || t == "-u" && (sub == "clone" || sub == "ls-remote") {
				ask("runs a program it names for the remote")
			}
		case "grep":
			// -O takes its program only attached; -e, -f and the context counts
			// take the rest of the bundle as their value.
			if l := shortLetters(t, "efABCmO"); strings.HasSuffix(l, "O") && len(l)+1 < len(t) ||
				eq && longPrefix(name, "--open-files-in-pager", 4) {
				ask("opens its matches in a program it names")
			}
		case "difftool":
			if strings.ContainsRune(shortLetters(t, "xt"), 'x') || longPrefix(name, "--extcmd", 4) {
				ask("runs a diff command it names")
			}
		case "filter-branch":
			switch {
			case !filterOptions[name]:
			case eq:
				h.shellText(word{value, a.lit}, maxShellDepth-2)
			case i+1 < len(args):
				h.shellText(args[i+1], maxShellDepth-2)
			}
		}
	}
}

// gitRuns covers subcommands that run a command given as arguments: bisect
// run executes its words as they are, submodule foreach and rebase's exec
// hand their text to a shell.
func (h *hits) gitRuns(sub string, args []word) {
	for i, a := range args {
		name, value, eq := strings.Cut(a.text, "=")
		switch {
		case sub == "bisect" && a.text == "run":
			h.command(args[i+1:], maxShellDepth-1)
			return
		case sub == "submodule" && a.text == "foreach":
			var text []string
			for _, s := range args[i+1:] {
				if !s.lit {
					h.unsure("git "+sub+" runs text that is an expansion", Kinds...)
					return
				}
				if strings.HasPrefix(s.text, "--") && len(text) == 0 {
					continue
				}
				text = append(text, s.text)
			}
			h.shell(strings.Join(text, " "), maxShellDepth-1)
			return
		case sub != "rebase":
		case a.text == "-x" || len(name) >= len("--ex") && strings.HasPrefix("--exec", name) && !eq:
			if i+1 < len(args) {
				h.shellText(args[i+1], maxShellDepth-2)
			}
		case len(name) >= len("--ex") && strings.HasPrefix("--exec", name):
			h.shellText(word{value, a.lit}, maxShellDepth-2)
		case len(a.text) > 2 && a.text[0] == '-' && a.text[1] != '-' && strings.IndexByte(a.text, 'x') > 0:
			// -x bundled (-ix CMD) or with its value attached (-xCMD).
			if rest := a.text[strings.IndexByte(a.text, 'x')+1:]; rest != "" {
				h.shellText(word{rest, a.lit}, maxShellDepth-2)
			} else if i+1 < len(args) {
				h.shellText(args[i+1], maxShellDepth-2)
			}
		}
	}
}

// pushOptions are the long push options that force, delete or widen a push.
// Git accepts any unambiguous prefix, so a prefix of one counts as it.
var pushOptions = strings.Fields(`--force --force-with-lease --mirror --delete --prune --all --branches`)

// pushBenign are complete spellings that share a prefix with one of those.
var pushBenign = wordSet(`--force-if-includes --no-force-if-includes --no-force-with-lease
--no-force --no-mirror --no-delete --no-prune --no-all --atomic --no-atomic --dry-run --porcelain
--progress --no-progress --quiet --verbose --set-upstream --verify --no-verify --thin --no-thin
--signed --no-signed --ipv4 --ipv6 --follow-tags --no-follow-tags --tags`)

var pushValued = wordSet(`--repo --receive-pack --exec --push-option --recurse-submodules -o`)

// gitPush judges a push by whether it forces or deletes, and which branch.
// configured are the refspecs the call itself sets for the remote.
func (h *hits) gitPush(args []word, configured []word) {
	var pos []word
	var remote word
	remoteGiven, forced, deleting, mirror, prune, every := false, false, false, false, false, false
	for i := 0; i < len(args); i++ {
		a := args[i]
		t := a.text
		switch {
		case !a.lit && (t == "" || strings.HasPrefix(t, "$") || strings.HasPrefix(t, "-")):
			h.unsure("a push argument is an expansion", ClassBranch)
			pos = append(pos, a)
		case t == "--":
			pos = append(pos, args[i+1:]...)
			i = len(args)
		case strings.HasPrefix(t, "--"):
			name, value, eq := strings.Cut(t, "=")
			if pushValued[name] {
				if name == "--repo" {
					remoteGiven, remote = true, word{value, a.lit}
					if !eq && i+1 < len(args) {
						remote = args[i+1]
					}
				}
				if !eq {
					i++
				}
				continue
			}
			if pushBenign[name] {
				continue
			}
			for _, o := range pushOptions {
				if len(name) > 2 && strings.HasPrefix(o, name) {
					switch o {
					case "--force", "--force-with-lease":
						forced = true
					case "--mirror":
						mirror = true
					case "--delete":
						deleting = true
					case "--prune":
						prune = true
					default:
						every = true
					}
				}
			}
		case strings.HasPrefix(t, "-") && len(t) > 1:
			for j, c := range t[1:] {
				forced = forced || c == 'f'
				deleting = deleting || c == 'd'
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
	switch {
	case mirror:
		h.deny(ClassBranch, "a mirror push forces and deletes every branch on the remote")
		return
	case prune:
		h.deny(ClassBranch, "a pruning push deletes remote branches")
		return
	case every && forced:
		h.deny(ClassBranch, "a forced push of every branch is a human gate")
		return
	case every:
		return
	}
	if !remoteGiven && len(pos) > 0 {
		remote, pos = pos[0], pos[1:]
	}
	// Only origin is the session's own repository; another remote or a URL may
	// be a fork or another project, where the session's branch name is
	// another branch.
	if remote.text != "" && !(remote.lit && remote.text == "origin") {
		prev := h.elsewhere
		h.elsewhere = true
		defer func() { h.elsewhere = prev }()
	}
	if len(pos) == 0 {
		pos = configured
	}
	// With no refspec, configuration an earlier call wrote decides what the
	// push sends; unforced, it is a plain push.
	if len(pos) == 0 {
		if forced || deleting {
			h.unsure("the push names no destination, so configuration decides which branch it forces", ClassBranch)
		}
		return
	}
	for n := 0; n < len(pos); n++ {
		if pos[n].text == "tag" && n+1 < len(pos) {
			n++
			continue
		}
		h.refspec(pos[n], forced, deleting)
	}
}

// refspec judges one refspec of a push.
func (h *hits) refspec(p word, forced, deleting bool) {
	t := p.text
	if strings.HasPrefix(t, "+") {
		forced, t = true, t[1:]
	}
	src, dst, colon := strings.Cut(t, ":")
	switch {
	case colon && src == "" && dst == "":
		if forced {
			h.deny(ClassBranch, "a forced matching push forces every branch both sides hold")
		}
		return
	case colon && src == "":
		deleting = true
	case !colon:
		dst = src
	}
	if !forced && !deleting {
		return
	}
	what := "a forced push"
	if deleting {
		what = "a remote branch deletion"
	}
	h.otherBranch(word{dst, p.lit}, what)
}
