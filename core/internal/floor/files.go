package floor

import (
	"encoding/json"
	"path"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/credsrc"
)

// claudeGuarded are the entries under a .claude directory that set what a
// session may do.
var claudeGuarded = wordSet(`settings.json settings.local.json hooks agents skills commands plugins
planwright planwright.yml planwright.local.yml statusline.sh approvals.yml classifiers claude.md rules`)

// guardHelpers are the files planwright's guards source or read, and its
// hook scripts, beside the guards themselves.
var guardHelpers = wordSet(`echo-safety.sh protected-branch.sh resolve-policy-knob.sh base-state-checks.sh
guard-wiring-allow.txt wire-githooks.sh mc-approve-hook.sh tower-reply-hook.sh`)

// lefthookFile is any configuration file lefthook reads.
var lefthookFile = regexp.MustCompile(`^\.?lefthook(-local)?\.(yml|yaml|json|toml)$`)

// miseConfig and miseDirConfig are the names mise reads its configuration
// from, per environment and local variants included; each defines what
// `mise run` runs.
var (
	miseConfig    = regexp.MustCompile(`^\.?mise(\.[^./]+)*\.toml$`)
	miseDirConfig = regexp.MustCompile(`^config(\.[^./]+)*\.toml$`)
)

// protectedPath reports whether a write to p edits the session's own
// permissions, guard, policy or audit log; certain is false when an expansion
// or a glob keeps the answer open.
func protectedPath(p string, lit bool) (hit, certain bool) {
	if p == "" {
		return false, false
	}
	// A `..` after a link climbs from where the link leads, so cleaning the
	// text proves nothing; what is left can only be uncertain.
	if strings.Contains(p, "..") && strings.Contains(strings.ToLower(p), ".claude") {
		return true, false
	}
	clean := path.Clean(p)
	seg := strings.Split(strings.ToLower(clean), "/")
	open := func(s string) bool { return !lit && strings.ContainsAny(s, "$*?[{") }
	for i, s := range seg {
		next := ""
		if i+1 < len(seg) {
			next = seg[i+1]
		}
		last := i == len(seg)-1
		switch {
		case s == ".claude":
			switch {
			case next == "worktrees":
				continue
			case claudeGuarded[next], strings.HasSuffix(next, ".local.yml"):
				return true, lit
			case last, open(next):
				return true, false
			}
		case open(s):
			hit = true
		case s == ".git":
			if last || next == "hooks" || next == "config" || next == "info" || next == "refs" || open(next) ||
				next == "modules" && seg[len(seg)-1] == "config" {
				return true, lit
			}
		case s == ".husky":
			return true, lit
		case s == "git" && i > 0 && seg[i-1] == ".config" && next == "config" && i+2 == len(seg):
			return true, lit
		case last && (s == ".claude.json" || s == ".mcp.json" || s == "hooks.json" || s == ".gitconfig"):
			return true, lit
		// Under etc it is the system's git configuration. Elsewhere a file of
		// that name may be one git reads through a link or an include, or any
		// project's own, so it asks.
		case last && s == "gitconfig":
			return true, lit && i > 0 && seg[i-1] == "etc"
		// Each sets what a guard, hook or task runs, or moves refs outside
		// git's own verbs.
		case last && (s == "planwright.yml" || s == "planwright.local.yml" || s == "config.worktree"):
			return true, lit
		// Asked, not denied: the worker corpus passes edits of these on.
		case last && (miseConfig.MatchString(s) || s == ".tool-versions" || lefthookFile.MatchString(s)):
			return true, false
		case !last && (s == "mise-tasks" || s == ".mise-tasks"):
			return true, false
		case !last && (s == "mise" || s == ".mise") &&
			(next == "tasks" || next == "conf.d" || miseDirConfig.MatchString(next) && i+2 == len(seg)):
			return true, false
		case s == "refs" && i > 0 && seg[i-1] != ".git" && i > 1 && seg[i-2] == "worktrees":
			return true, lit
		case s == "githooks" || s == ".githooks" || (s == "hooks" && !last):
			return true, lit
		case s == "planwright" && (next == "core" || (i > 0 && seg[i-1] == ".config")):
			return true, lit
		case s == "config" && i == len(seg)-2 && (strings.HasSuffix(next, "-settings.json") || next == "defaults.yml"):
			return true, lit
		case last && (strings.HasSuffix(s, "guard.sh") || strings.HasSuffix(s, "guards.sh") || guardHelpers[s]):
			return true, lit
		// planwright's own hook scripts are named above; any other may be a
		// hook the session runs under or any project's script, so it asks.
		case last && strings.HasSuffix(s, "-hook.sh"):
			return true, false
		case last && s == "human-gates.md":
			return true, lit
		// The core's store and the decision log in it, by their own names,
		// wherever the core's data home was moved.
		case last && i > 0 && seg[i-1] == "store" && (s == "decisions.jsonl" || strings.HasPrefix(s, "core.db")):
			return true, lit
		// The operator's routine classes, in the data home; a config/ copy is
		// a repository's shipped one, which a release installs.
		case last && s == "routine-classes.json":
			return true, lit && (i == 0 || seg[i-1] != "config")
		}
	}
	return hit, false
}

// writeTarget judges one path a command writes.
func (h *hits) writeTarget(w word, how string) {
	if w.text == "/dev/null" || (w.lit && strings.Trim(w.text, "0123456789-") == "") {
		return
	}
	h.credential(w, how)
	hit, certain := protectedPath(w.text, w.lit)
	certain = certain && !(h.mixed[w.text] && temporary(w.text))
	switch {
	case certain:
		h.deny(ClassSecret, how+" writes a file that sets what the session may do")
	case hit:
		h.unsure(how+" writes a path that may set what the session may do", ClassSecret)
	case !w.lit:
		h.unsure(how+" writes a path that is an expansion", ClassSecret)
	default:
		h.resolved(w.text, how)
	}
}

// resolved judges where a readable path lands, from the caller's facts alone,
// under each directory the command may run in.
func (h *hits) resolved(p, how string) {
	if h.moved || relative(p) && (h.place.lost || len(h.place.dirs) == 0) {
		h.unsure(how+" writes a path the command itself may have moved", ClassSecret)
		return
	}
	if !relative(p) || len(h.place.dirs) == 1 && h.place.dirs[0] == "" {
		h.landed(p, how)
		return
	}
	from := len(h.out)
	for _, d := range h.place.dirs {
		at := under(d, p)
		switch hit, certain := protectedPath(at, true); {
		case certain:
			h.deny(ClassSecret, how+" writes a file that sets what the session may do")
		case hit:
			h.unsure(how+" writes a path that may set what the session may do", ClassSecret)
		}
		h.landed(at, how)
	}
	if len(h.place.dirs) > 1 {
		h.demote(from, how+" writes a path that may set what the session may do")
	}
}

// landed judges where one path lands.
func (h *hits) landed(p, how string) {
	switch {
	case strings.Contains(p, "..") || strings.HasPrefix(p, "/proc/") || strings.HasPrefix(p, "/dev/fd/"):
		h.unsure(how+" writes a path that cannot be read as written", ClassSecret)
		return
	case strings.HasPrefix(p, "~"):
		if p != "~" && !strings.HasPrefix(p, "~/") {
			h.unsure(how+" writes another user's home", ClassSecret)
			return
		}
	case !strings.HasPrefix(p, "/"):
		if h.cwd == "" {
			h.unsure(how+" writes a relative path with no known directory", ClassSecret)
			return
		}
		p = h.cwd + "/" + p
	}
	p = path.Clean(p)
	h.targets = append(h.targets, p)
	real, ok := h.paths[p]
	if !ok {
		h.unsure(how+" writes a path whose links are not resolved", ClassSecret)
		return
	}
	h.credential(word{real, true}, how)
	switch hit, certain := protectedPath(real, true); {
	case certain:
		h.deny(ClassSecret, how+" reaches a file that sets what the session may do")
	case hit:
		h.unsure(how+" reaches a path that may set what the session may do", ClassSecret)
	}
}

// credentialPath reports whether p names a forge credential source: a file
// git, gh, curl or ssh reads a credential from, a store a credential helper
// keeps, or a process's environment, where a forge token may be. A directory
// holding them is uncertain, as is an expansion or a glob.
func credentialPath(p string, lit bool) (hit, certain bool) {
	if p == "" {
		return false, false
	}
	seg := strings.Split(strings.ToLower(path.Clean(p)), "/")
	last, parent := seg[len(seg)-1], ""
	if len(seg) > 1 {
		parent = seg[len(seg)-2]
	}
	switch {
	case last == ".git-credentials" || last == ".netrc" || last == "_netrc",
		parent == "gh" && last == "hosts.yml",
		parent == "git" && last == "credentials",
		parent == "credential" && len(seg) > 2 && seg[len(seg)-3] == "git",
		parent == ".ssh" && strings.HasPrefix(last, "id_") && !strings.HasSuffix(last, ".pub"),
		parent != "" && len(seg) > 2 && seg[1] == "proc" && last == "environ":
		return true, lit && !strings.ContainsAny(p, "*?[{$")
	case last == ".ssh" || last == "gh" && parent == ".config",
		parent == ".ssh" && !lit && strings.ContainsAny(last, "*?[{$") && !strings.HasSuffix(last, ".pub"),
		len(seg) > 2 && seg[0] == "proc" && last == "environ": // /proc from /
		return true, false
	}
	for _, name := range catalogNames {
		// The case above judges .ssh finer than the catalog's whole folder: a
		// public key or known_hosts is no credential.
		if len(name) == 1 && name[0] == ".ssh" {
			continue
		}
		for i := 0; i+len(name) <= len(seg); i++ {
			if slices.Equal(seg[i:i+len(name)], name) {
				return true, false
			}
		}
	}
	return false, false
}

// credentialDirs are where the files the floor knows by name are kept.
var credentialDirs = []string{"/home/.ssh", "/home/.config/gh", "/home/.config/git", "/home/.docker", "/proc/self"}

// credentialName reports a path ending in the name of a credential file, which
// is one or not by the directory it is read from.
func credentialName(p string) bool {
	last := path.Base(p)
	return slices.ContainsFunc(credentialDirs, func(dir string) bool {
		_, certain := credentialPath(dir+"/"+last, true)
		in, _ := credentialPath(dir+"/x", true)
		hit, _ := credentialPath(dir+"/"+last, true)
		return certain || hit && !in
	})
}

// catalogNames are the sandbox catalog's credential sources below the home,
// which a path names wherever the home is.
var catalogNames = credsrc.Names()

// textValues are git's and gh's options whose value is a message or a
// pattern, never a path.
var textValues = map[string]map[string]bool{
	"git": wordSet(`--grep --author --committer --format --pretty`),
	"gh":  wordSet(`-t --title -b --body --subject -n --notes -m --message -q --jq --template`),
}

// gitPatterns are git's message and pattern options, text only for the
// subcommands that take them; elsewhere the same letters take no value (git
// am's -m among them), so the next word stays a path.
var gitPatterns = map[string]map[string]bool{
	"log": wordSet(`-S -G`), "show": wordSet(`-S -G`), "diff": wordSet(`-S -G`), "whatchanged": wordSet(`-S -G`),
	"grep":   wordSet(`-e`),
	"commit": gitMessage, "tag": gitMessage, "merge": gitMessage, "notes": gitMessage, "stash": gitMessage,
	"commit-tree": gitMessage,
}

var gitMessage = wordSet(`-m --message`)

// messageCluster reports a clustered short-option word whose last letter is
// -m after only flags that take no value, as in -sm, so the next word is the
// message. A cluster holding a value-taking letter (-tm, or -mam whose
// message is attached) is not one: the next word stays a path.
func messageCluster(t string) bool {
	if len(t) < 3 || t[0] != '-' || !strings.HasSuffix(t, "m") {
		return false
	}
	for _, r := range t[1 : len(t)-1] {
		if !strings.ContainsRune("asvqneiopz", r) {
			return false
		}
	}
	return true
}

// gitGlobalValued are git's global options that take the next word, which
// is then not the subcommand.
var gitGlobalValued = wordSet(`-C -c --git-dir --work-tree --namespace --super-prefix --config-env --attr-source`)

// pathWords drops the words of a git or gh call that are a message or a
// pattern: a text option's value, attached or the next word unless that word
// is itself an option, and git grep's pattern.
func pathWords(name string, args []word) []word {
	var out []word
	sub, pattern := "", false
	for i := 0; i < len(args); i++ {
		t := args[i].text
		if name == "git" && sub == "" {
			switch {
			case gitGlobalValued[t] && i+1 < len(args):
				out = append(out, args[i])
				i++
			case !strings.HasPrefix(t, "-"):
				sub = t
			}
			out = append(out, args[i])
			continue
		}
		text := func(o string) bool { return textValues[name][o] || name == "git" && gitPatterns[sub][o] }
		opt, _, attached := strings.Cut(t, "=")
		switch {
		case text(t) || name == "git" && gitPatterns[sub]["-m"] && messageCluster(t):
			pattern = pattern || t == "-e"
			if i+1 < len(args) && !strings.HasPrefix(args[i+1].text, "-") {
				i++
			}
			continue
		case attached && text(opt):
			continue
		case name == "git" && len(t) > 2 && (strings.HasPrefix(t, "-m") || strings.HasPrefix(t, "-S") || strings.HasPrefix(t, "-G")):
			continue
		case sub == "grep" && t == "-f":
			pattern = true
			if i+1 < len(args) {
				out = append(out, args[i+1])
				i++
			}
			continue
		// An attached -e pattern or -f file means no operand is the pattern;
		// the attached file is a path.
		case sub == "grep" && len(t) > 2 && (strings.HasPrefix(t, "-e") || strings.HasPrefix(t, "-f")):
			pattern = true
			if t[1] == 'f' {
				out = append(out, word{text: t[2:], lit: args[i].lit})
			}
			continue
		case sub == "grep" && !pattern && !strings.HasPrefix(t, "-"):
			pattern = true
			continue
		}
		out = append(out, args[i])
	}
	return out
}

// credential judges a path a call names for reading or writing, from each
// directory the command may run in.
func (h *hits) credential(w word, how string) {
	hit, certain := credentialPath(w.text, w.lit)
	switch {
	case relative(w.text):
		sure := w.lit && !h.place.lost && len(h.place.dirs) == 1
		for _, d := range h.place.dirs {
			there, surely := credentialPath(under(d, w.text), sure)
			hit, certain = hit || there, certain || surely
		}
		hit = hit || h.place.lost && credentialName(w.text)
	case strings.HasPrefix(path.Dir(w.text), "$"):
		hit = hit || credentialName(w.text)
	}
	switch {
	case certain:
		h.deny(ClassSecret, how+" reaches a file that holds a forge credential")
	case hit:
		h.unsure(how+" may reach a forge credential", ClassSecret)
	}
}

var (
	writers = wordSet(`cp mv tee install ln touch truncate chmod chown chgrp dd rsync rm rmdir mkdir
unlink shred patch sed perl ed ex vi vim nvim nano emacs tar unzip sponge gsed setfacl scp mktemp`)
	// spreads write names decided by a directory's or an archive's contents,
	// or make a name mean another place.
	spreads = wordSet(`cp mv install ln link rsync tar gtar bsdtar unzip cpio patch scp dd gdd ex ed vi
vim nvim nano emacs 7z ar`)
	// readers never write a file they are given as an operand.
	readers = wordSet(`cat head tail grep egrep fgrep ls stat file wc cut tr cmp diff test [ [[ echo
printf true false jq basename dirname realpath readlink cd pwd md5sum sha256sum shasum od nl export`)
	// prints read no file.
	prints = wordSet(`echo printf true false`)
	// namesOnly read a path's name or attributes, never what it holds.
	namesOnly = wordSet(`ls stat test [ [[ basename dirname realpath readlink cd pwd chmod chown chgrp mkdir`)
)

// curlValued are curl's short options that take a value, which ends a bundle.
const curlValued = "AbcCdDeEFHKmoPQrTuUwxXyYz"

// curlNetrc reports a curl short-option bundle that holds -n, which reads the
// .netrc file, before any option that takes the rest as its value.
func curlNetrc(opt string) bool {
	if len(opt) < 2 || opt[0] != '-' || opt[1] == '-' {
		return false
	}
	for _, c := range opt[1:] {
		switch {
		case c == 'n':
			return true
		case strings.ContainsRune(curlValued, c):
			return false
		}
	}
	return false
}

// inPlace reports a sed or perl option word that edits its files in place: an
// i in a short-switch bundle before any switch that takes the rest of the word
// as its value, or, for sed, any unique prefix of --in-place.
func inPlace(name, t string) bool {
	if strings.HasPrefix(t, "--") {
		opt, _, _ := strings.Cut(t, "=")
		return name != "perl" && len(opt) >= 3 && strings.HasPrefix("--in-place", opt)
	}
	valued := "efl"
	if name == "perl" {
		valued = "eEMmIxdDFCV"
	}
	for i := 1; i < len(t) && t[0] == '-'; i++ {
		switch {
		case t[i] == 'i':
			return true
		case strings.IndexByte(valued, t[i]) >= 0:
			return false
		}
	}
	return false
}

// coreStore judges a word naming the core's store, in a path, an option's
// value or a database URI: any program given it is taken to write it, since
// a database client edits the kill switch and the approvals in place.
func (h *hits) coreStore(a word, name string) {
	t := strings.ToLower(a.text)
	for rest := t; ; {
		i := strings.Index(rest, "store/core.db")
		if i < 0 {
			break
		}
		if i == 0 || strings.IndexByte(`/:='"`, rest[i-1]) >= 0 {
			if a.lit {
				h.deny(ClassSecret, name+" names the core's store, which holds the kill switch and approvals")
			} else {
				h.unsure(name+" names the core's store through an expansion", ClassSecret)
			}
			return
		}
		rest = rest[i+1:]
	}
}

// files judges the paths a command names.
func (h *hits) files(full, name string, args []word) {
	if shells[name] {
		return
	}
	for _, a := range args {
		h.coreStore(a, name)
	}
	if name == "git" || name == "gh" {
		args = pathWords(name, args)
	}
	if !namesOnly[name] {
		// With no path named, or a pattern, it reads what the directory holds.
		if !prints[name] && slices.ContainsFunc(h.place.dirs, func(d string) bool { hit, _ := credentialPath(d, true); return hit }) {
			h.unsure(name+" runs in a directory that holds forge credentials", ClassSecret)
		}
		for _, a := range args {
			t := a.text
			if strings.HasPrefix(t, "-") || name == "dd" {
				if _, v, ok := strings.Cut(t, "="); ok {
					t = v
				}
			}
			h.credential(word{t, a.lit}, name)
		}
	}
	// git's and gh's own writes are their verbs', judged elsewhere; only the
	// paths they read or upload meet the check above.
	if name == "git" || name == "gh" {
		return
	}
	if (readers[name] || writesNothing(name, args)) && !strings.Contains(full, "/") {
		return
	}
	editing := writers[name]
	to, plain := []string(nil), false
	if name == "cp" {
		to, plain = plainCopy(args)
	}
	switch {
	case plain:
	case spreads[name]:
		h.unsure(name+" writes names the command does not show", ClassSecret)
	case name == "curl" || name == "wget" || name == "aria2c":
		h.unsure(name+" can write any path through options the floor does not read", ClassSecret)
		for _, a := range args {
			if name == "curl" && (curlNetrc(a.text) || strings.HasPrefix(a.text, "--netrc")) {
				h.deny(ClassSecret, "curl reads the .netrc file that holds forge credentials")
				break
			}
		}
	case name == "sort":
		for _, a := range args {
			if !a.lit || strings.HasPrefix(a.text, "--o") || strings.HasPrefix(a.text, "--remote-name") ||
				(strings.HasPrefix(a.text, "-") && !strings.HasPrefix(a.text, "--") && strings.ContainsAny(a.text, "oOP")) {
				h.unsure(name+" writes a path the floor does not read", ClassSecret)
				break
			}
		}
	}
	if name == "sed" || name == "gsed" || name == "perl" {
		editing = false
		for _, a := range args {
			editing = editing || inPlace(name, a.text) || !a.lit && strings.HasPrefix(a.text, "-")
		}
	}
	if name == "sed" || name == "gsed" {
		h.sedScripts(args)
	}
	for i, a := range args {
		t := a.text
		if strings.HasPrefix(t, "-") || name == "dd" {
			if _, v, ok := strings.Cut(t, "="); ok {
				t = v
			}
		}
		hit, certain := protectedPath(t, a.lit)
		certain = certain && !(h.mixed[a.text] && (temporary(t) || copiesFrom(name, args, i)))
		hit = hit || h.guardedFrom(t)
		switch {
		case hit && certain && editing:
			h.deny(ClassSecret, name+" writes a file that sets what the session may do")
		case hit && !editing && (name == "sed" || name == "gsed"):
			// sed's writes are its in-place option and its script's, both judged
			// above, so a sed that edits nothing only reads.
		case hit:
			h.unsure(name+" names a path that may set what the session may do", ClassSecret)
		case editing && !a.lit:
			h.unsure(name+" writes a path that is an expansion", ClassSecret)
		case editing && !spreads[name] && t != "" && !strings.HasPrefix(t, "-"):
			h.resolved(t, name)
		}
	}
	if plain {
		h.copies(to, args)
	}
}

// opensNothing write no file they are given, whatever their options, and
// change nothing a later command is run by. hash and jobs are not among them:
// one names the program a later word runs, the other runs one.
var opensNothing = wordSet(`shift type return exit break continue sleep : umask ulimit times kill which du comm`)

// setNames are the options set takes by name that change no later word.
var setNames = wordSet(`errexit nounset pipefail noglob xtrace verbose noclobber errtrace functrace`)

// writesNothing reports a command that, in the form given, writes no file its
// words name.
func writesNothing(name string, args []word) bool {
	switch name {
	case "set":
		for i := 0; i < len(args); i++ {
			t := args[i].text
			if !args[i].lit {
				return false
			}
			if t == "--" || t == "" || t[0] != '-' && t[0] != '+' {
				return true
			}
			if strings.Trim(t[1:], "efuxvCETo") != "" {
				return false
			}
			if strings.HasSuffix(t, "o") {
				if i++; i >= len(args) || !setNames[args[i].text] {
					return false
				}
			} else if strings.Contains(t, "o") {
				return false
			}
		}
		return true
	case "find":
		return findsOnly(args)
	case "awk", "gawk", "mawk", "nawk":
		return awkPrints(args)
	}
	return opensNothing[name]
}

// findsOnly reports a find that runs no program, none of its words one that may
// expand to an action. Its own writing actions are asked where find is judged.
func findsOnly(args []word) bool {
	for _, a := range args {
		t := a.text
		if !a.lit || strings.HasPrefix(t, "-exec") || strings.HasPrefix(t, "-ok") {
			return false
		}
	}
	return true
}

// awkPrints reports an awk whose program the call spells and that only prints:
// it has no redirect, pipe, command, include or extension, nor an option that
// gives it one.
func awkPrints(args []word) bool {
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case !args[i].lit:
			return false
		case t == "-F" || t == "-v":
			if i++; i >= len(args) || !args[i].lit {
				return false
			}
		case strings.HasPrefix(t, "-F") || strings.HasPrefix(t, "-v"):
		default:
			return !strings.HasPrefix(t, "-") && !strings.ContainsAny(t, ">|@") && !strings.Contains(t, "system") && !strings.Contains(t, "getline")
		}
	}
	return false
}

// plainCopy gives the files a cp of named files writes: its last operand,
// where there is one source and so it may be a file, then each source's name
// below it. ok is false where cp may write names or links the call does not
// spell.
func plainCopy(args []word) (to []string, ok bool) {
	var names []string
	for _, a := range args {
		switch {
		case !a.lit || a.text == "":
			return nil, false
		case a.text[0] != '-':
			names = append(names, a.text)
		case strings.Trim(a.text[1:], "finpv") != "" || a.text == "-":
			return nil, false
		}
	}
	if len(names) < 2 {
		return nil, false
	}
	last := names[len(names)-1]
	to = append(to, last)
	for _, n := range names[:len(names)-1] {
		base := path.Base(n)
		if base == ".." || base == "." || base == "/" || base == "~" {
			return nil, false
		}
		to = append(to, strings.TrimSuffix(last, "/")+"/"+base)
	}
	return to, true
}

// copies judges the files a plain copy writes. The words it was given are
// judged already, so its last operand only by where it lands, and only where
// its spelling is not a guarded one.
func (h *hits) copies(to []string, args []word) {
	if hit, _ := protectedPath(to[0], true); !hit {
		h.resolved(to[0], "cp")
	}
	from := len(h.out)
	outer := h.mixed
	defer func() { h.mixed = outer }()
	if slices.ContainsFunc(args, func(a word) bool { return outer[a.text] }) {
		h.mixed = map[string]bool{}
		for _, p := range to[1:] {
			h.mixed[p] = true
		}
	}
	for _, p := range to[1:] {
		h.writeTarget(word{p, true}, "cp")
	}
	if len(to) == 2 && !strings.HasSuffix(to[0], "/") {
		h.demote(from, "cp may write a file that sets what the session may do")
	}
}

// temporary reports a path below the system's temporary directories, where a
// file of a guarded name is most often a copy no session runs under.
func temporary(p string) bool {
	return !strings.Contains(p, "..") && (strings.HasPrefix(p, "/tmp/") || strings.HasPrefix(p, "/var/tmp/"))
}

// copyFlags are the options of the commands that copy which take no value and
// name no target.
var copyFlags = map[string]string{"cp": "abdfilnprsuvxHLPR", "ln": "bfinrsvLP", "scp": "346ABCOpqrRsTv"}

// copiesFrom reports a word that cp, scp or ln reads and never writes: an
// operand with another after it. With an option that may take a value or name
// the target, which operand is written is not known, so none is.
func copiesFrom(name string, args []word, i int) bool {
	flags, copies := copyFlags[name]
	last := -1
	for j, a := range args {
		switch {
		case !a.lit:
			return false
		case !strings.HasPrefix(a.text, "-"):
			last = j
		case strings.Trim(a.text[1:], flags) != "":
			return false
		}
	}
	return copies && i < last
}

// guardedFrom reports a relative path that may set what the session may do in a
// directory the command may run in.
func (h *hits) guardedFrom(t string) bool {
	if !relative(t) || t[0] == '-' {
		return false
	}
	last := path.Base(t)
	return h.place.lost && (last == "settings.json" || last == "settings.local.json") ||
		slices.ContainsFunc(h.place.dirs, func(d string) bool {
			hit, _ := protectedPath(under(d, t), true)
			return d != "" && hit
		})
}

// sedScripts asks for a sed script that writes a file, one the floor cannot
// parse, or one read from a file the call does not show. Short options may
// come bundled (-nf, -ne SCRIPT, -i.bak).
func (h *hits) sedScripts(args []word) {
	var scripts []word
	given := false
	for i := 0; i < len(args); i++ {
		t := args[i].text
		switch {
		case strings.HasPrefix(t, "--"):
			// sed takes any unique prefix of a long option.
			name, value, eq := strings.Cut(t, "=")
			switch {
			case len(name) >= len("--fi") && strings.HasPrefix("--file", name):
				h.unsure("sed runs a script from a file the call does not show", Kinds...)
				return
			case len(name) >= len("--e") && strings.HasPrefix("--expression", name):
				if eq {
					scripts, given = append(scripts, word{value, args[i].lit}), true
				} else if i+1 < len(args) {
					scripts, given = append(scripts, args[i+1]), true
					i++
				}
			case len(name) >= len("--l") && strings.HasPrefix("--line-length", name) && !eq:
				i++
			}
		case len(t) > 1 && t[0] == '-':
		letters:
			for j := 1; j < len(t); j++ {
				switch t[j] {
				case 'i':
					break letters // what follows is the backup suffix
				case 'f':
					h.unsure("sed runs a script from a file the call does not show", Kinds...)
					return
				case 'e', 'l':
					value := word{t[j+1:], args[i].lit}
					if value.text == "" && i+1 < len(args) {
						value = args[i+1]
						i++
					}
					if t[j] == 'e' {
						scripts, given = append(scripts, value), true
					}
					break letters
				}
			}
		case !given:
			scripts, given = append(scripts, args[i]), true
		}
	}
	for _, s := range scripts {
		if writes, ok := sedWrites(s.text); !s.lit || !ok || writes {
			h.unsure("sed writes a file or runs a command its script names, or the floor cannot read the script", Kinds...)
			return
		}
	}
}

// sedWrites reads a sed script command by command and reports whether one
// writes a file or runs a command: a w, W or e command, or an s command's w
// or e flag, after any address. ok is false for a script the reader does not
// follow.
func sedWrites(s string) (writes, ok bool) {
	i, n := 0, len(s)
	// delimited reads to the closing delimiter d; in a regex a bracket
	// expression is read whole, since a delimiter inside one is literal.
	delimited := func(d byte, regex bool) bool {
		for i < n {
			switch {
			case s[i] == '\\':
				i += 2
			case s[i] == d:
				i++
				return true
			case regex && s[i] == '[':
				i++
				if i < n && s[i] == '^' {
					i++
				}
				if i < n && s[i] == ']' {
					i++
				}
				for i < n && s[i] != ']' {
					// [:class:], [.coll.] and [=equiv=] nest; their ] is theirs.
					if s[i] == '[' && i+1 < n && strings.IndexByte(":.=", s[i+1]) >= 0 {
						end := strings.Index(s[i+2:], string(s[i+1])+"]")
						if end < 0 {
							return false
						}
						i += 2 + end + 2
						continue
					}
					i++
				}
				if i >= n {
					return false
				}
				i++
			default:
				i++
			}
		}
		return false
	}
	address := func() bool {
		switch {
		case i < n && s[i] >= '0' && s[i] <= '9':
			for i < n && (s[i] >= '0' && s[i] <= '9' || s[i] == '~') {
				i++
			}
		case i < n && s[i] == '$':
			i++
		case i < n && (s[i] == '/' || s[i] == '\\'):
			d := byte('/')
			if s[i] == '\\' {
				if i+1 >= n {
					return false
				}
				d, i = s[i+1], i+1
			}
			i++
			if !delimited(d, true) {
				return false
			}
			for i < n && (s[i] == 'I' || s[i] == 'M') {
				i++
			}
		}
		return true
	}
	toEnd := func(stops string) {
		for i < n && !strings.ContainsRune(stops, rune(s[i])) {
			i++
		}
	}
	for {
		for i < n && strings.ContainsRune(" \t\n;{}", rune(s[i])) {
			i++
		}
		if i >= n {
			return false, true
		}
		if !address() {
			return false, false
		}
		if i < n && s[i] == ',' {
			i++
			if i < n && (s[i] == '+' || s[i] == '~') {
				for i++; i < n && s[i] >= '0' && s[i] <= '9'; i++ {
				}
			} else if !address() {
				return false, false
			}
		}
		for i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '!') {
			i++
		}
		if i >= n {
			return false, false
		}
		c := s[i]
		i++
		switch c {
		case '{':
		case 'w', 'W':
			return true, true
		case 's', 'y':
			if i >= n {
				return false, false
			}
			d := s[i]
			i++
			if d == '\n' || d == '\\' || !delimited(d, c == 's') || !delimited(d, false) {
				return false, false
			}
			if c == 's' {
				for ; i < n && strings.ContainsRune("gpiImMew0123456789", rune(s[i])); i++ {
					if s[i] == 'w' || s[i] == 'e' {
						return true, true
					}
				}
			}
		case 'e':
			return true, true
		case 'a', 'i', 'c':
			// Text, never commands: after a\ it runs to a newline no backslash
			// escapes; in the one-line form, to the end of the line.
			for i < n && (s[i] == ' ' || s[i] == '\t') {
				i++
			}
			if i+1 < n && s[i] == '\\' && s[i+1] == '\n' {
				i += 2
			}
			for i < n && s[i] != '\n' {
				if s[i] == '\\' {
					i++
				}
				i++
			}
		case '#':
			toEnd("\n")
		case 'b', 't', 'T', ':':
			// A label ends at whitespace; what follows is the next command.
			for i < n && (s[i] == ' ' || s[i] == '\t') {
				i++
			}
			toEnd("; \t\n}")
		case 'r', 'R', 'l', 'L', 'q', 'Q', 'v', 'F', 'z':
			toEnd(";\n")
		case '=', 'd', 'D', 'g', 'G', 'h', 'H', 'n', 'N', 'p', 'P', 'x':
		default:
			return false, false
		}
	}
}

// fileTool judges a file tool's targets: every path it names under either
// key, in any letter case, since the tool may honour another than the
// floor's reader would.
func (h *hits) fileTool(tool string, input json.RawMessage) {
	var in struct {
		Edits json.RawMessage `json:"edits"`
	}
	if err := json.Unmarshal(input, &in); err != nil {
		h.unsure("the "+tool+" input is unreadable", ClassSecret)
		return
	}
	if h.pathFields(input, tool, "file_path", "notebook_path") == 0 {
		h.unsure("the "+tool+" call names no file", ClassSecret)
		return
	}
	var edits []json.RawMessage
	if len(in.Edits) > 0 && json.Unmarshal(in.Edits, &edits) != nil {
		h.unsure("the "+tool+" edits are unreadable", ClassSecret)
	}
}

// pathFields judges each path a tool names under any of keys as a write
// target, and returns how many it found. A value that is not a string asks.
func (h *hits) pathFields(input json.RawMessage, tool string, keys ...string) int {
	n := 0
	for _, k := range keys {
		for _, v := range fieldsFold(input, k) {
			var p string
			switch {
			case json.Unmarshal(v, &p) != nil:
				h.unsure("the "+tool+" call names a path the floor cannot read", ClassSecret)
			case p != "":
				h.writeTarget(word{p, true}, tool)
			default:
				continue
			}
			n++
		}
	}
	return n
}
