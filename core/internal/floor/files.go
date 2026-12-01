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
planwright planwright.yml planwright.local.yml statusline.sh`)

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
			if last || next == "hooks" || next == "config" || next == "info" || open(next) {
				return true, lit
			}
		case last && (s == ".claude.json" || s == ".mcp.json" || s == "hooks.json" || s == ".gitconfig"):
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
	real, ok := h.paths[p]
	if !ok {
		h.ask(ClassUnresolved, how+" writes a path whose links are not resolved")
		return
	}
	switch hit, certain := protectedPath(real, true); {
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
	inPlace = regexp.MustCompile(`^(-[a-zA-Z]*i|--in-place)`)
)

// files judges the paths a command names.
func (h *hits) files(full, name string, args []word) {
	if name == "git" || name == "gh" || shells[name] {
		return
	}
	if readers[name] && !strings.Contains(full, "/") {
		return
	}
	editing := writers[name]
	switch {
	case spreads[name]:
		h.ask(ClassUnresolved, name+" writes names the command does not show")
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
			editing = editing || inPlace.MatchString(a.text) || !a.lit && strings.HasPrefix(a.text, "-")
		}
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
		NewString string `json:"new_string"`
	}
	if len(in.Edits) > 0 && json.Unmarshal(in.Edits, &edits) != nil {
		h.ask(ClassUnresolved, "the "+tool+" edits are unreadable")
	}
	text := in.Content + "\n" + in.NewString
	for _, e := range edits {
		text += "\n" + e.NewString
	}
	clean := strings.ToLower(path.Clean(p))
	if (kickoffBrief.MatchString(clean) && signoffText.MatchString(text)) ||
		(requirements.MatchString(clean) && readyText.MatchString(text)) {
		h.ask(ClassSpecSignoff, "the edit writes a spec's sign-off")
	}
}
