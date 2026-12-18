package sandbox

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
)

//go:embed state.tsv
var committedState string

// StateRule is one file-tool deny rule over the core's state, or
// alternatives separated by " | " of which a profile carries one, and what of
// that state it holds.
type StateRule struct {
	What string
	Rule string
}

func (r StateRule) alternatives() []string { return strings.Split(r.Rule, " | ") }

// stateKinds are what of the core's state the rules hold, each by one rule at
// least.
var stateKinds = []string{"store", "decision-log", "records", "policy", "settings"}

func parseState(text string) ([]StateRule, error) {
	var out []StateRule
	seen := map[string]bool{}
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		what, rule, ok := strings.Cut(line, "\t")
		bad := !ok || !slices.Contains(stateKinds, what) || strings.Contains(rule, "\t")
		for alt := range strings.SplitSeq(rule, " | ") {
			bad = bad || !strings.HasPrefix(alt, "Edit(") || !strings.HasSuffix(alt, ")")
		}
		if bad {
			return nil, fmt.Errorf("state rule line %d is not what it holds and a file-tool rule", i+1)
		}
		seen[what] = true
		out = append(out, StateRule{What: what, Rule: rule})
	}
	for _, what := range stateKinds {
		if !seen[what] {
			return nil, fmt.Errorf("the state rules hold nothing of the %s", what)
		}
	}
	return out, nil
}

// StateRules returns the committed rules.
func StateRules() []StateRule {
	rules, err := parseState(committedState)
	if err != nil {
		panic("sandbox: the committed state rules do not parse: " + err.Error())
	}
	return rules
}

// CheckState holds one profile to the rules: each is a deny rule there, not
// an ask, which a session's own yes would pass, and none is also allowed.
func CheckState(name string, settings []byte, rules []StateRule) []string {
	// Keys are read exactly, as the harness reads them; Go's decoding into a
	// struct would also take a key in another letter case.
	var top, perms map[string]json.RawMessage
	if err := json.Unmarshal(settings, &top); err != nil || json.Unmarshal(top["permissions"], &perms) != nil || perms == nil {
		return []string{name + ": the profile is not settings with a permissions block"}
	}
	var deny, allow []string
	if json.Unmarshal(perms["deny"], &deny) != nil && perms["deny"] != nil ||
		json.Unmarshal(perms["allow"], &allow) != nil && perms["allow"] != nil {
		return []string{name + ": the profile's permission lists are not lists of rules"}
	}
	var out []string
	for _, r := range rules {
		held, allowed := false, false
		for _, a := range r.alternatives() {
			held = held || slices.Contains(deny, a)
			allowed = allowed || slices.Contains(allow, a)
		}
		switch {
		case !held:
			out = append(out, fmt.Sprintf("%s: no deny rule %s (the %s)", name, r.Rule, r.What))
		case allowed:
			out = append(out, fmt.Sprintf("%s: the rule %s (the %s) is also allowed", name, r.Rule, r.What))
		}
	}
	return out
}

// stateExempt are the rules a shipped profile does not carry. Workers write
// their own step records through the file tools until the core stamps them,
// so the worker profile leaves them open; restore the deny then.
var stateExempt = map[string]string{"worker-settings.json": "Edit(//**/.claude/steps/**)"}

// CheckStateDir checks every shipped profile: each `*-settings.json` under the
// repository's config directory. A repository shipping none is a finding.
func CheckStateDir(root string, rules []StateRule) ([]string, error) {
	paths, err := filepath.Glob(filepath.Join(root, "config", "*-settings.json"))
	if err != nil {
		return nil, err
	}
	if len(paths) == 0 {
		return []string{"no settings profile under config/, so none write-denies the core's state"}, nil
	}
	sort.Strings(paths)
	var out []string
	for _, p := range paths {
		text, err := os.ReadFile(p) //nolint:gosec // G304: a profile under the checkout's own config directory
		if err != nil {
			return nil, err
		}
		name := filepath.Base(p)
		held := slices.DeleteFunc(slices.Clone(rules), func(r StateRule) bool { return r.Rule == stateExempt[name] })
		out = append(out, CheckState(name, text, held)...)
	}
	return out, nil
}
