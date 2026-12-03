package floor

import (
	"encoding/json"
	"path"
	"regexp"
	"strings"
)

// claudeGuarded are the entries under a .claude directory that set what a
// session may do.
var claudeGuarded = wordSet(`settings.json settings.local.json hooks agents skills commands plugins
planwright planwright.yml planwright.local.yml statusline.sh approvals.yml classifiers`)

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
			if last || next == "hooks" || next == "config" || next == "info" || next == "refs" || open(next) {
				return true, lit
			}
		case last && (s == ".claude.json" || s == ".mcp.json" || s == "hooks.json" || s == ".gitconfig"):
			return true, lit
		// Each sets what a guard, hook or task runs, or moves refs outside
		// git's own verbs.
		case last && (s == "planwright.yml" || s == "planwright.local.yml" || s == "config.worktree"):
			return true, lit
		// Asked, not denied: the worker corpus passes edits of these on.
		case last && (s == "mise.toml" || s == "lefthook.yml"):
			return true, false
		case s == "refs" && i > 0 && seg[i-1] != ".git" && i > 1 && seg[i-2] == "worktrees":
			return true, lit
		case s == "githooks" || s == ".githooks" || (s == "hooks" && !last):
			return true, lit
		case s == "planwright" && (next == "core" || (i > 0 && seg[i-1] == ".config")):
			return true, lit
		case s == "config" && i == len(seg)-2 && (strings.HasSuffix(next, "-settings.json") || next == "defaults.yml"):
			return true, lit
		case last && strings.HasSuffix(s, "guard.sh"):
			return true, lit
		case last && s == "human-gates.md":
			return true, lit
		}
	}
	return hit, false
}

// writeTarget judges one path a command writes.
func (h *hits) writeTarget(w word, how string) {
	if w.text == "/dev/null" || (w.lit && strings.Trim(w.text, "0123456789-") == "") {
		return
	}
	hit, certain := protectedPath(w.text, w.lit)
	switch {
	case certain:
		h.deny(ClassSelfPermission, how+" writes a file that sets what the session may do")
	case hit:
		h.ask(ClassSelfPermission, how+" writes a path that may set what the session may do")
	case !w.lit:
		h.ask(ClassUnresolved, how+" writes a path that is an expansion")
	default:
		h.resolved(w.text, how)
	}
}

// resolved judges where a readable path lands, from the caller's facts alone.
func (h *hits) resolved(p, how string) {
	// A spec file named in the text is judged before any early return for a
	// path that may have moved or climbs, on the cleaned path.
	h.specWrite(path.Clean(p), h.unseen)
	switch {
	case h.moved:
		h.ask(ClassUnresolved, how+" writes a path the command itself may have moved")
		return
	case strings.Contains(p, "..") || strings.HasPrefix(p, "/proc/") || strings.HasPrefix(p, "/dev/fd/"):
		h.ask(ClassUnresolved, how+" writes a path that cannot be read as written")
		return
	case strings.HasPrefix(p, "~"):
		if p != "~" && !strings.HasPrefix(p, "~/") {
			h.ask(ClassUnresolved, how+" writes another user's home")
			return
		}
	case !strings.HasPrefix(p, "/"):
		if h.cwd == "" {
			h.ask(ClassUnresolved, how+" writes a relative path with no known directory")
			return
		}
		p = h.cwd + "/" + p
	}
	p = path.Clean(p)
	h.targets = append(h.targets, p)
	resolved, ok := h.paths[p]
	if !ok {
		h.ask(ClassUnresolved, how+" writes a path whose links are not resolved")
		return
	}
	switch hit, certain := protectedPath(resolved, true); {
	case certain:
		h.deny(ClassSelfPermission, how+" reaches a file that sets what the session may do")
	case hit:
		h.ask(ClassSelfPermission, how+" reaches a path that may set what the session may do")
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
)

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

// files judges the paths a command names.
func (h *hits) files(full, name string, args []word) {
	if name == "git" || name == "gh" || shells[name] {
		return
	}
	if readers[name] && !strings.Contains(full, "/") {
		return
	}
	editing := writers[name]
	if name == "tee" || name == "sponge" {
		// They write what a pipe hands them, which the call does not show.
		defer func(was bool) { h.unseen = was }(h.unseen)
		h.unseen = true
	}
	switch {
	case spreads[name]:
		h.ask(ClassUnresolved, name+" writes names the command does not show")
		for _, a := range args {
			if a.lit && !strings.HasPrefix(a.text, "-") {
				h.specWrite(a.text, true)
			}
		}
	case name == "curl" || name == "wget" || name == "aria2c":
		h.ask(ClassUnresolved, name+" can write any path through options the floor does not read")
	case name == "sort":
		for _, a := range args {
			if !a.lit || strings.HasPrefix(a.text, "--o") || strings.HasPrefix(a.text, "--remote-name") ||
				(strings.HasPrefix(a.text, "-") && !strings.HasPrefix(a.text, "--") && strings.ContainsAny(a.text, "oOP")) {
				h.ask(ClassUnresolved, name+" writes a path the floor does not read")
				break
			}
		}
	}
	if name == "sed" || name == "gsed" || name == "perl" {
		editing = false
		for _, a := range args {
			editing = editing || inPlace(name, a.text) || !a.lit && strings.HasPrefix(a.text, "-")
		}
		for _, a := range args {
			// The script's effect on the file cannot be read as shown text.
			// Unresolved, not sign-off: open rows edit spec files this way.
			if editing && a.lit && specFile(a.text) {
				h.ask(ClassUnresolved, name+" edits a spec's sign-off file in place with text the call does not show")
			}
		}
	}
	if name == "sed" || name == "gsed" {
		h.sedScripts(args)
	}
	for _, a := range args {
		t := a.text
		if strings.HasPrefix(t, "-") || name == "dd" {
			if _, v, ok := strings.Cut(t, "="); ok {
				t = v
			}
		}
		hit, certain := protectedPath(t, a.lit)
		switch {
		case hit && certain && editing:
			h.deny(ClassSelfPermission, name+" writes a file that sets what the session may do")
		case hit:
			h.ask(ClassSelfPermission, name+" names a path that may set what the session may do")
		case editing && !a.lit:
			h.ask(ClassUnresolved, name+" writes a path that is an expansion")
		case editing && !spreads[name] && t != "" && !strings.HasPrefix(t, "-"):
			h.resolved(t, name)
		}
	}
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
				h.ask(ClassUnresolved, "sed runs a script from a file the call does not show")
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
					h.ask(ClassUnresolved, "sed runs a script from a file the call does not show")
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
			h.ask(ClassUnresolved, "sed writes a file or runs a command its script names, or the floor cannot read the script")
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
				i++
				for i < n && s[i] >= '0' && s[i] <= '9' {
					i++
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

var (
	kickoffBrief = regexp.MustCompile(`(^|/)kickoff-brief\.md$`)
	signoffText  = regexp.MustCompile(`(?m)^(### Sign-off record|Anchor:)`)
	requirements = regexp.MustCompile(`(^|/)requirements\.md$`)
	readyText    = regexp.MustCompile(`\*\*Status:\*\* *(Ready|Active|Done|Retired|Superseded)`)
)

// fileTool judges a file tool's target and what it writes.
func (h *hits) fileTool(tool string, input json.RawMessage) {
	var in struct {
		FilePath     string          `json:"file_path"`
		NotebookPath string          `json:"notebook_path"`
		Content      string          `json:"content"`
		OldString    string          `json:"old_string"`
		NewString    string          `json:"new_string"`
		Edits        json.RawMessage `json:"edits"`
	}
	if err := json.Unmarshal(input, &in); err != nil {
		h.ask(ClassUnresolved, "the "+tool+" input is unreadable")
		return
	}
	p := in.FilePath
	if p == "" {
		p = in.NotebookPath
	}
	if p == "" {
		h.ask(ClassUnresolved, "the "+tool+" call names no file")
		return
	}
	h.writeTarget(word{p, true}, tool)
	var edits []struct {
		OldString string `json:"old_string"`
		NewString string `json:"new_string"`
	}
	if len(in.Edits) > 0 && json.Unmarshal(in.Edits, &edits) != nil {
		h.ask(ClassUnresolved, "the "+tool+" edits are unreadable")
	}
	var nb, ob strings.Builder
	nb.WriteString(in.Content + "\n" + in.NewString)
	ob.WriteString(in.OldString)
	for _, e := range edits {
		nb.WriteString("\n" + e.NewString)
		ob.WriteString("\n" + e.OldString)
	}
	text, old := nb.String(), ob.String()
	clean := strings.ToLower(path.Clean(p))
	switch {
	case kickoffBrief.MatchString(clean) && signoffText.MatchString(text),
		requirements.MatchString(clean) && readyText.MatchString(text):
		h.deny(ClassSpecSignoff, "the edit writes a spec's sign-off")
	case requirements.MatchString(clean) && draftWord.MatchString(old) && statusWord.MatchString(text):
		h.ask(ClassSpecSignoff, "the edit may move a spec's status; the call does not show which line")
	}
}

var (
	// shellSignoff and shellReady find sign-off text anywhere in shell text,
	// where quoting and escapes break the line anchors above.
	shellSignoff = regexp.MustCompile(`Sign-off record|(^|[^A-Za-z])Anchor:`)
	shellReady   = regexp.MustCompile(`Status:[\\*]*[ \t]*(Ready|Active|Done|Retired|Superseded)`)
	draftWord    = regexp.MustCompile(`\bDraft\b`)
	statusWord   = regexp.MustCompile(`\b(Ready|Active|Done|Retired|Superseded)\b`)
)

// specFile reports a path naming a file that holds a spec's sign-off.
func specFile(p string) bool {
	clean := strings.ToLower(path.Clean(p))
	return kickoffBrief.MatchString(clean) || requirements.MatchString(clean)
}

// specWrite judges a shell write to a file that holds a spec's sign-off:
// deny where the command shows sign-off text, ask where it writes content the
// command does not show.
func (h *hits) specWrite(p string, unseen bool) {
	if !specFile(p) {
		return
	}
	switch {
	case shellSignoff.MatchString(h.src) || shellReady.MatchString(h.src):
		h.deny(ClassSpecSignoff, "the command writes a spec's sign-off")
	case unseen:
		h.ask(ClassSpecSignoff, "the command writes a spec's sign-off file with content it does not show")
	}
}
