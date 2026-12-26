// Package measured finds the shipped cost defaults a change alters and the
// measurements it cites for them.
package measured

import (
	"fmt"
	"maps"
	"regexp"
	"slices"
	"strings"
)

// Absent is the value a Change gives a key one side does not ship.
const Absent = "(absent)"

// inherit is what a step's tier resolves to where no layer sets it, so a
// step key the file does not ship still has this default.
const inherit = "inherit"

// Change is a cost default whose shipped value differs.
type Change struct {
	Key, Before, After string
}

// measure is a cost measure and the settings that decide it, each a whole key
// or, with a trailing *, every key that starts so.
type measure struct {
	name     string
	settings []string
}

// noneYet is all a measure with no setting lists.
const noneYet = "none yet"

// measures are the ones the list must hold.
var measures = []string{
	"the hosted-review rule", "the usage ladder", "the model and effort tiers", "the handover threshold", "the idle-wait end",
}

// list is the committed list of cost settings. A change that adds a setting of
// one of these measures adds it here.
var list = []measure{
	{"the hosted-review rule", []string{"hosted_review_checks"}},
	{"the usage ladder", []string{
		"fleet_usage_*", "fleet_downshift_*", "fleet_concurrency_*", "fleet_cap_*", "fleet_credit_continuation_spend",
		"mission_control_usage_*",
	}},
	{"the model and effort tiers", []string{
		"allocation_model_*", "allocation_effort_*", "allocation_adaptation", "allocation_adjustment_cap",
		"fleet_model_*", "fleet_effort_*",
	}},
	{"the handover threshold", []string{
		"mission_control_handover_context", "mission_control_handover_wakes", "mission_control_handover_compactions",
		"context_budget_threshold",
	}},
	{"the idle-wait end", []string{
		"mission_control_worker_idle", "mission_control_worker_completed_grace", "mission_control_worker_lifetime",
	}},
}

var setting = regexp.MustCompile(`^[a-z_][a-z0-9_]*\*?$`)

// whole says what a list lacks: each measure once, with settings or the words
// that it has none.
func whole(l []measure) error {
	for _, name := range measures {
		var given []measure
		for _, m := range l {
			if m.name == name {
				given = append(given, m)
			}
		}
		if len(given) != 1 {
			return fmt.Errorf("the list of cost settings gives %s %d times, not once", name, len(given))
		}
		s := given[0].settings
		if slices.Equal(s, []string{noneYet}) {
			continue
		}
		if len(s) == 0 || slices.ContainsFunc(s, func(k string) bool { return !setting.MatchString(k) }) {
			return fmt.Errorf("the list of cost settings gives %s neither its settings nor %q", name, noneYet)
		}
	}
	return nil
}

func holds(setting, key string) bool {
	start, family := strings.CutSuffix(setting, "*")
	return key == setting || family && strings.HasPrefix(key, start)
}

func isCost(l []measure, key string) bool {
	return slices.ContainsFunc(l, func(m measure) bool {
		return slices.ContainsFunc(m.settings, func(s string) bool { return holds(s, key) })
	})
}

func isStep(key string) bool {
	return strings.HasPrefix(key, "allocation_model_step_") || strings.HasPrefix(key, "allocation_effort_step_")
}

// Changes lists, by key, each cost default whose value differs between two
// copies of the defaults file, a removed key's included. A key the change
// adds had no default to change, but for a step's tier.
func Changes(before, after []byte) ([]Change, error) {
	return changes(list, before, after)
}

func changes(l []measure, before, after []byte) ([]Change, error) {
	if err := whole(l); err != nil {
		return nil, err
	}
	was, err := read(before)
	if err != nil {
		return nil, fmt.Errorf("the base copy: %w", err)
	}
	is, err := read(after)
	if err != nil {
		return nil, err
	}
	all := maps.Clone(was)
	maps.Copy(all, is)
	var out []Change
	for _, key := range slices.Sorted(maps.Keys(all)) {
		if !isCost(l, key) {
			continue
		}
		b, had := was[key]
		a, has := is[key]
		if isStep(key) {
			if !had {
				b, had = inherit, true
			}
			if !has {
				a, has = inherit, true
			}
		}
		if !has {
			a = Absent
		}
		if had && (!has || a != b) {
			out = append(out, Change{key, b, a})
		}
	}
	return out, nil
}

var entry = regexp.MustCompile(`^([a-z_][a-z0-9_]*):(?:[ \t]+(.*))?$`)

// read takes a flat settings file: each key at the start of a line, its value
// after it and on the indented or list lines below. Anything else is refused,
// so that no default is missed for how it is written.
func read(b []byte) (map[string]string, error) {
	out := map[string]string{}
	key, begun := "", false
	for i, line := range strings.Split(string(b), "\n") {
		line = strings.TrimRight(line, " \t\r")
		text := strings.TrimLeft(line, " \t")
		if text == "" || text[0] == '#' {
			continue
		}
		if line == "---" && !begun {
			begun = true
			continue
		}
		begun = true
		if key != "" && (text != line || strings.HasPrefix(line, "- ")) {
			out[key] += "\n" + text
			continue
		}
		m := entry.FindStringSubmatch(line)
		if m == nil {
			return nil, fmt.Errorf("line %d is not a setting written as key: value", i+1)
		}
		key = m[1]
		if _, twice := out[key]; twice {
			return nil, fmt.Errorf("line %d sets %s a second time", i+1, key)
		}
		if strings.HasPrefix(m[2], "|") || strings.HasPrefix(m[2], ">") {
			return nil, fmt.Errorf("line %d gives %s a block of text", i+1, key)
		}
		out[key] = scalar(m[2])
	}
	return out, nil
}

// scalar is a value without its trailing comment and plain quotes.
func scalar(v string) string {
	if v == "" || v[0] == '#' {
		return ""
	}
	if q := v[:1]; q == `"` || q == "'" {
		in, rest, closed := strings.Cut(v[1:], q)
		if closed && !strings.Contains(in, `\`) && (rest == "" || strings.HasPrefix(strings.TrimLeft(rest, " \t"), "#") && rest[0] != '#') {
			return in
		}
		return v
	}
	v, _, _ = strings.Cut(v, " #")
	return strings.TrimRight(v, " \t")
}

var citation = regexp.MustCompile(`^#[ \t]*Measured ([a-z0-9_]+(?:, [a-z0-9_]+)*): (\S+)[ \t\r]*$`)

// Citations maps each key a comment line of the form
//
//	# Measured <key>[, <key>]...: <file>
//
// names to the files such lines give for it.
func Citations(b []byte) map[string][]string {
	out := map[string][]string{}
	for line := range strings.SplitSeq(string(b), "\n") {
		if m := citation.FindStringSubmatch(line); m != nil {
			for key := range strings.SplitSeq(m[1], ", ") {
				out[key] = append(out[key], m[2])
			}
		}
	}
	return out
}
