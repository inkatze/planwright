// Package policy reads the routine classes: the calls a session makes with no
// model turn, held in a data file so a class changes without a code change.
// The floor judges every call before a class is read, and a class that names
// a floor act is refused at load.
package policy

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"unicode"

	"mvdan.cc/sh/v3/syntax"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Policy is one loaded routine-classes file.
type Policy struct {
	Version int     `json:"version"`
	Classes []Class `json:"classes"`
	// Digest identifies the text the policy was read from, whatever install
	// root reads it, so installs sharing a store judge the engine as one.
	Digest string `json:"-"`
	root   string
	// unkept is the text of a policy that loaded and is not in the keeper.
	unkept string
}

// Class is one routine class: what it allows, by command, tool, verb or the
// places a file tool writes.
type Class struct {
	Name     string    `json:"name"`
	Commands []Command `json:"commands,omitempty"`
	Tools    []string  `json:"tools,omitempty"`
	Verbs    []string  `json:"verbs,omitempty"`
	Writes   []string  `json:"writes,omitempty"`
}

// Command is one shell command a class allows: the words it starts with, the
// options it may take (one ending in "=" takes a value) and what may follow.
type Command struct {
	Argv    []string `json:"argv"`
	Options []string `json:"options,omitempty"`
	// Args is "none" for no bare word, "any" for any bare word, and
	// "unchecked" for any word at all, options included, save in a git
	// command the options that write a file or run a configured command.
	Args string `json:"args"`
	// Within is "worktree" when the command runs only from the session's
	// worktree.
	Within string `json:"within,omitempty"`
}

// The places a class's writes may name.
const (
	WritesWorktree = "worktree"
	WritesScratch  = "scratch"
)

// The verbs a class may name: the ones that reach no person and no merge.
var routineVerbs = []string{verb.Record, verb.ThreadReply}

// Tools a class may not name by tool, since their input is judged by
// command, by write or by addressee.
var structured = []string{"Bash", "Monitor", "PowerShell", "Write", "Edit", "MultiEdit", "NotebookEdit", floor.MessageTool, floor.NotifyTool}

var writeTools = []string{"Write", "Edit", "MultiEdit", "NotebookEdit"}

// Parse reads a policy, {root} in a command word standing for the install
// root. Its form is checked here; Validate holds it to the floor.
func Parse(b []byte, root string) (*Policy, error) {
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.DisallowUnknownFields()
	p := &Policy{root: root}
	if err := dec.Decode(p); err != nil {
		return nil, fmt.Errorf("routine classes: %w", err)
	}
	if dec.More() {
		return nil, errors.New("routine classes: text follows the policy")
	}
	if p.Version != 1 {
		return nil, fmt.Errorf("routine classes: version %d is not one this core reads", p.Version)
	}
	seen := map[string]bool{}
	for i := range p.Classes {
		c := &p.Classes[i]
		if err := c.check(root); err != nil {
			return nil, fmt.Errorf("routine classes: class %q: %w", c.Name, err)
		}
		if seen[c.Name] {
			return nil, fmt.Errorf("routine classes: class %q is given twice", c.Name)
		}
		seen[c.Name] = true
	}
	return p, nil
}

func (cl *Class) check(root string) error {
	switch {
	case cl.Name == "":
		return errors.New("a class has no name")
	case len(cl.Commands)+len(cl.Tools)+len(cl.Verbs)+len(cl.Writes) == 0:
		return errors.New("the class allows nothing")
	}
	for _, v := range cl.Verbs {
		if !slices.Contains(routineVerbs, v) {
			return fmt.Errorf("the verb %q is not one a routine class may allow", v)
		}
	}
	for _, w := range cl.Writes {
		if w != WritesWorktree && w != WritesScratch {
			return fmt.Errorf("writes %q: a class writes only to the worktree or the scratch directory", w)
		}
	}
	for _, t := range cl.Tools {
		if t == "" || slices.Contains(structured, t) {
			return fmt.Errorf("the tool %q is allowed by command, write or verb, never by name", t)
		}
	}
	for i := range cl.Commands {
		cmd := &cl.Commands[i]
		if len(cmd.Argv) == 0 {
			return errors.New("a command has no words")
		}
		for j, w := range cmd.Argv {
			cmd.Argv[j] = strings.ReplaceAll(w, "{root}", root)
		}
		switch {
		case cmd.Args != "none" && cmd.Args != "any" && cmd.Args != "unchecked":
			return fmt.Errorf("args %q is not none, any or unchecked", cmd.Args)
		case cmd.Within != "" && cmd.Within != WritesWorktree:
			return fmt.Errorf("within %q is not worktree", cmd.Within)
		}
		for _, w := range slices.Concat(cmd.Argv, cmd.Options) {
			if w == "" || strings.ContainsFunc(w, unicode.IsControl) {
				return errors.New("a command word is empty or holds a control character")
			}
		}
		for _, o := range cmd.Options {
			if !strings.HasPrefix(o, "-") || o == "-" || o == "--" {
				return fmt.Errorf("the option %q does not read as one", o)
			}
			if cmd.Argv[0] == "git" && gitRefused(strings.TrimSuffix(o, "=")) {
				return fmt.Errorf("the option %q writes a file or runs a command", o)
			}
		}
	}
	return nil
}

// probe is the row a policy's entries are judged for at load: a worker with
// every identifier set, so only the act itself can be held.
var probe = &call.Session{
	ID: "policy-probe", Type: call.HeadlessWorker, Program: "probe", Repo: "probe/probe", PR: "1",
	Branch: "planwright/probe/task-1", Worktree: "/probe/worktree", Scratch: "/probe/scratch",
}

// Validate refuses a policy any entry of which the floor holds or may hold:
// each command alone and with each of its options, and each tool.
func (p *Policy) Validate(f *floor.Floor) error {
	if f == nil {
		return errors.New("routine classes: the floor is not loaded")
	}
	held := func(c call.Call) []floor.Hit { return f.Classify(probe, c) }
	for _, cl := range p.Classes {
		for _, cmd := range cl.Commands {
			for _, extra := range append([]string{""}, cmd.Options...) {
				words := slices.Clone(cmd.Argv)
				if extra != "" {
					words = append(words, strings.TrimSuffix(extra, "="))
					if strings.HasSuffix(extra, "=") {
						words = append(words, "value")
					}
				}
				quoted := make([]string, len(words))
				for i, w := range words {
					q, err := syntax.Quote(w, syntax.LangBash)
					if err != nil {
						return fmt.Errorf("routine classes: class %q: %w", cl.Name, err)
					}
					quoted[i] = q
				}
				in, err := json.Marshal(map[string]string{"command": strings.Join(quoted, " ")})
				if err != nil {
					return fmt.Errorf("routine classes: class %q: %w", cl.Name, err)
				}
				if hits := held(call.Call{Tool: "Bash", Input: in, Cwd: probe.Worktree}); len(hits) > 0 {
					return fmt.Errorf("routine classes: class %q: %q is a floor act (%s)", cl.Name, strings.Join(words, " "), hits[0].Reason)
				}
			}
		}
		for _, t := range cl.Tools {
			if hits := held(call.Call{Tool: t, Input: json.RawMessage(`{}`), Cwd: probe.Worktree}); len(hits) > 0 {
				return fmt.Errorf("routine classes: class %q: the tool %s is a floor act (%s)", cl.Name, t, hits[0].Reason)
			}
		}
	}
	return nil
}

// Match names the routine classes that together allow the call, joined by a
// comma, or reports none. A shell call matches only when every command in it
// does.
func (p *Policy) Match(row *call.Session, c call.Call) (string, bool) {
	if p == nil || row == nil || row.ID == "" || !call.KnownType(row.Type) {
		return "", false
	}
	switch {
	case c.Tool == "Bash":
		return p.shell(row, c)
	case slices.Contains(writeTools, c.Tool):
		for _, cl := range p.Classes {
			if cl.writes(row, c) {
				return cl.Name, true
			}
		}
	default:
		for _, cl := range p.Classes {
			if slices.Contains(cl.Tools, c.Tool) {
				return cl.Name, true
			}
		}
	}
	return "", false
}

// writes reports whether every place the call writes lands in a place the
// class names, and never in a repository's own files.
func (cl *Class) writes(row *call.Session, c call.Call) bool {
	var roots []string
	for _, w := range cl.Writes {
		switch {
		case w == WritesWorktree && row.Worktree != "":
			roots = append(roots, row.Worktree)
		case w == WritesScratch && row.Scratch != "":
			roots = append(roots, row.Scratch)
		}
	}
	targets := floor.WriteTargets(c)
	if len(roots) == 0 || len(targets) == 0 {
		return false
	}
	for _, t := range targets {
		landed, ok := c.Paths[t]
		if !ok || !slices.ContainsFunc(roots, func(r string) bool { return under(r, landed) }) {
			return false
		}
	}
	return true
}

// under reports whether path is root or below it, with no .git part between,
// in any letter case: a case-insensitive file system reads .GIT as .git.
func under(root, path string) bool {
	if !filepath.IsAbs(root) || !filepath.IsAbs(path) {
		return false
	}
	rel, err := filepath.Rel(filepath.Clean(root), filepath.Clean(path))
	if err != nil || rel == ".." || strings.HasPrefix(rel, "../") {
		return false
	}
	return !slices.ContainsFunc(strings.Split(rel, "/"), func(s string) bool { return strings.EqualFold(s, ".git") })
}
