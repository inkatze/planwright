// Package profilefloor holds every shipped settings profile to the floor: the
// permission rules that refuse or ask about the floor's four kinds of act
// whatever a hook decides.
package profilefloor

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"

	"github.com/inkatze/planwright/core/internal/floor"
)

//go:embed rules.tsv
var committed string

// Rule is one permission rule a profile carries for a kind of floor act, or
// alternatives separated by " | ", of which a profile carries one.
type Rule struct {
	Kind floor.Class
	Rule string
}

// alternatives lists the rules any one of which satisfies r.
func (r Rule) alternatives() []string { return strings.Split(r.Rule, " | ") }

// Parse reads a rule list: one `<floor kind><TAB><rule>` a line, `#` lines
// and blank ones aside. Each of the floor's kinds has at least one rule.
func Parse(text string) ([]Rule, error) {
	var rules []Rule
	seen := map[floor.Class]bool{}
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		kind, rule, ok := strings.Cut(line, "\t")
		if !ok || rule == "" || strings.Contains(rule, "\t") || slices.Contains(strings.Split(rule, " | "), "") ||
			!slices.Contains(floor.Kinds, floor.Class(kind)) {
			return nil, fmt.Errorf("floor rule line %d is not one of the floor's kinds and a rule", i+1)
		}
		seen[floor.Class(kind)] = true
		rules = append(rules, Rule{Kind: floor.Class(kind), Rule: rule})
	}
	for _, k := range floor.Kinds {
		if !seen[k] {
			return nil, fmt.Errorf("the floor rules hold none for the kind %q", k)
		}
	}
	return rules, nil
}

// Required returns the committed rules.
func Required() []Rule {
	rules, err := Parse(committed)
	if err != nil {
		panic("profilefloor: the committed rules do not parse: " + err.Error())
	}
	return rules
}

// Check holds one profile's settings to the rules: each is a deny or an ask
// rule there, and none is also allowed. It returns one line a finding.
func Check(name string, settings []byte, rules []Rule) []string {
	var s struct {
		Permissions *struct {
			Deny  []string `json:"deny"`
			Ask   []string `json:"ask"`
			Allow []string `json:"allow"`
		} `json:"permissions"`
	}
	if err := json.Unmarshal(settings, &s); err != nil || s.Permissions == nil {
		return []string{name + ": the profile is not settings with a permissions block"}
	}
	var out []string
	for _, r := range rules {
		held, allowed := false, false
		for _, a := range r.alternatives() {
			held = held || slices.Contains(s.Permissions.Deny, a) || slices.Contains(s.Permissions.Ask, a)
			allowed = allowed || slices.Contains(s.Permissions.Allow, a)
		}
		switch {
		case !held:
			out = append(out, fmt.Sprintf("%s: no deny or ask rule %s (the floor's %s)", name, r.Rule, r.Kind))
		case allowed:
			out = append(out, fmt.Sprintf("%s: the rule %s (the floor's %s) is also allowed", name, r.Rule, r.Kind))
		}
	}
	return out
}

// CheckDir checks every shipped profile: each `*-settings.json` under the
// repository's config directory. A repository shipping none is a finding.
func CheckDir(root string, rules []Rule) ([]string, error) {
	paths, err := filepath.Glob(filepath.Join(root, "config", "*-settings.json"))
	if err != nil {
		return nil, err
	}
	if len(paths) == 0 {
		return []string{"no settings profile under config/, so none is held to the floor"}, nil
	}
	sort.Strings(paths)
	var out []string
	for _, p := range paths {
		text, err := os.ReadFile(p) //nolint:gosec // G304: a profile under the checkout's own config directory
		if err != nil {
			return nil, err
		}
		out = append(out, Check(filepath.Base(p), text, rules)...)
	}
	return out, nil
}
