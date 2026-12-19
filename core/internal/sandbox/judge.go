package sandbox

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

// Outcome is what the profile would do with one call.
type Outcome string

// A shell call it covers runs sandboxed with no prompt; a file-tool write its
// rules hold is denied; anything else it leaves to the session's settings.
const (
	Allow Outcome = "allow"
	Deny  Outcome = "deny"
	None  Outcome = "none"
)

// Verdict is the profile's would-be decision on one call. Refused names the
// writes of an allowed shell call the OS would refuse: the rest of the
// command still runs, so the call is never taken as refused whole.
type Verdict struct {
	Outcome Outcome
	Reason  string
	Refused []string
}

// Covers names the profile a session of type typ launches under. A subagent
// runs in its parent's process, under its parent's profile, and is judged as
// a worker's, the kind that writes most. A tower launches under none.
func Covers(typ string) (Kind, bool) {
	switch typ {
	case call.HeadlessWorker, call.TmuxSession, call.Subagent:
		return Worker, true
	case call.MissionControl:
		return MissionControl, true
	}
	return "", false
}

var fileTools = []string{"Write", "Edit", "MultiEdit", "NotebookEdit"}

// Judges reports whether the profile decides anything for a call of tool:
// the shell, and the file tools its rules hold.
func Judges(tool string) bool { return tool == "Bash" || slices.Contains(fileTools, tool) }

// Judge is what s's profile would decide for c, c's write targets resolved
// as the hook resolves them. A path of s left empty is not known: nothing is
// named refused for it, so a write it cannot place is never called refused.
func Judge(s Session, c call.Call) Verdict {
	if s.Kind == "" {
		return Verdict{Outcome: None, Reason: "the session launches under no sandbox profile"}
	}
	switch {
	case c.Tool == "Bash":
		return judgeShell(s, c)
	case slices.Contains(fileTools, c.Tool):
		return judgeFileTool(s, c)
	}
	return Verdict{Outcome: None, Reason: "the profile decides nothing for " + c.Tool}
}

func judgeShell(s Session, c call.Call) Verdict {
	allow, deny := known(writes(s))
	v := Verdict{Outcome: Allow}
	unplaced := false
	for _, t := range floor.WriteTargets(c) {
		p, ok := c.Paths[t]
		if !ok {
			continue
		}
		switch {
		case slices.ContainsFunc(deny, func(d string) bool { return within(p, d) }):
			v.Refused = append(v.Refused, p)
		case slices.ContainsFunc(allow, func(a string) bool { return within(p, a) }):
		case s.Scratch == "":
			unplaced = true
		default:
			v.Refused = append(v.Refused, p)
		}
	}
	v.Reason = fmt.Sprintf("the %s profile runs it in the sandbox with no prompt", s.Kind)
	if len(v.Refused) > 0 {
		v.Reason += "; the OS would refuse its writes to " + strings.Join(v.Refused, ", ")
	}
	if unplaced {
		v.Reason += "; the session's scratch is not known, so a write outside its worktree is not placed"
	}
	return v
}

// known drops the paths a layout read in part leaves empty, which name no
// place: an empty directory would hold every path.
func known(allow, deny []string) (knownAllow, knownDeny []string) {
	keep := func(l []string) []string {
		return slices.DeleteFunc(slices.Clone(l), func(p string) bool { return !filepath.IsAbs(p) })
	}
	return keep(allow), keep(deny)
}

func judgeFileTool(s Session, c call.Call) Verdict {
	rules := StateRules()
	if filepath.IsAbs(s.CoreHome) {
		rules = append(rules, coreHomeRule(s))
	}
	for _, p := range fileToolPaths(c) {
		for _, r := range rules {
			if rule := r.alternatives()[0]; ruleHolds(rule, p, s.Home) {
				return Verdict{Outcome: Deny, Reason: fmt.Sprintf("the profile's rule %s (the %s) holds %s", rule, r.What, p), Refused: []string{p}}
			}
		}
	}
	return Verdict{Outcome: None, Reason: "the profile's file-tool rules hold only the core's state; the session's settings decide this write"}
}

// fileToolPaths are the paths a file-tool call names, each where it lands
// when the hook resolved it. The floor leaves a path it holds out of its
// write targets, so they are read from the input here.
func fileToolPaths(c call.Call) []string {
	var in map[string]json.RawMessage
	if json.Unmarshal(c.Input, &in) != nil {
		return nil
	}
	var out []string
	for _, key := range []string{"file_path", "notebook_path"} {
		var p string
		if json.Unmarshal(in[key], &p) != nil || p == "" {
			continue
		}
		if !filepath.IsAbs(p) && c.Cwd != "" {
			p = filepath.Join(c.Cwd, p)
		}
		p = filepath.Clean(p)
		if landed, ok := c.Paths[p]; ok {
			p = landed
		}
		out = append(out, p)
	}
	return out
}

// ruleHolds reports whether a file-tool rule as the profile writes it,
// Edit(<pattern>), holds path. A pattern opens with ~/ for the home or // for
// the root; * matches within one name and ** across names.
// ruleCache holds each rule's pattern compiled once, keyed by its source.
var ruleCache sync.Map

func ruleHolds(rule, path, home string) bool {
	pattern, open := strings.CutPrefix(rule, "Edit(")
	pattern, closed := strings.CutSuffix(pattern, ")")
	if !open || !closed {
		return false
	}
	var re strings.Builder
	re.WriteString("^")
	switch {
	case strings.HasPrefix(pattern, "~/") && filepath.IsAbs(home):
		re.WriteString(regexp.QuoteMeta(strings.TrimSuffix(home, "/")))
		pattern = pattern[1:]
	case strings.HasPrefix(pattern, "//"):
		pattern = pattern[1:]
	default:
		return false
	}
	for i := 0; i < len(pattern); {
		switch {
		case strings.HasPrefix(pattern[i:], "**/"):
			re.WriteString("(?:.*/)?")
			i += 3
		case strings.HasPrefix(pattern[i:], "**"):
			re.WriteString(".*")
			i += 2
		case pattern[i] == '*':
			re.WriteString("[^/]*")
			i++
		default:
			re.WriteString(regexp.QuoteMeta(pattern[i : i+1]))
			i++
		}
	}
	re.WriteString("$")
	compiled, ok := ruleCache.Load(re.String())
	if !ok {
		c, err := regexp.Compile(re.String())
		if err != nil {
			return false
		}
		compiled, _ = ruleCache.LoadOrStore(re.String(), c)
	}
	re2, ok := compiled.(*regexp.Regexp)
	return ok && re2.MatchString(path)
}
