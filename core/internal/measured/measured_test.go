package measured

import (
	"os"
	"slices"
	"strings"
	"testing"
)

const shipped = `---
# A comment.
commit_on_draft: true
# The tiers.
allocation_model_step_polish: sonnet
allocation_adaptation: "off"
allocation_command_drain: drain
hosted_review_checks:
  - "bot *"
mission_control_handover_context: 40
fleet_credit_continuation_spend: false
`

func keys(t *testing.T, before, after string) []string {
	t.Helper()
	got, err := Changes([]byte(before), []byte(after))
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, c := range got {
		out = append(out, c.Key+" "+c.Before+">"+c.After)
	}
	return out
}

// REQ-G1.6: a changed or removed cost default is found; any other setting's,
// and an edit that leaves the value as it was, is not.
func TestChangesFindsAChangedCostDefault(t *testing.T) {
	for name, c := range map[string]struct {
		old, new string
		want     []string
	}{
		"a tier":                  {"step_polish: sonnet", "step_polish: haiku", []string{"allocation_model_step_polish sonnet>haiku"}},
		"the handover threshold":  {"context: 40", "context: 50", []string{"mission_control_handover_context 40>50"}},
		"spending past the limit": {"spend: false", "spend: true", []string{"fleet_credit_continuation_spend false>true"}},
		"a list's item":           {`"bot *"`, `"bot-x *"`, []string{"hosted_review_checks \n- \"bot *\">\n- \"bot-x *\""}},
		"a removed key":           {"allocation_adaptation: \"off\"\n", "", []string{"allocation_adaptation off>(absent)"}},
		"a removed step key":      {"allocation_model_step_polish: sonnet\n", "", []string{"allocation_model_step_polish sonnet>inherit"}},
		"a new step tier":         {"# The tiers.", "allocation_effort_step_polish: low", []string{"allocation_effort_step_polish inherit>low"}},
		"a new step inheriting":   {"# The tiers.", "allocation_effort_step_polish: inherit", nil},
		"a new key":               {"# The tiers.", "fleet_usage_monthly_defer: 9", nil},
		"another setting":         {"on_draft: true", "on_draft: false", nil},
		"a dispatch command":      {"drain: drain", "drain: orchestrate", nil},
		"quotes alone":            {"sonnet", `"sonnet"`, nil},
		"a trailing comment":      {"sonnet", "sonnet  # cheap", nil},
		"a comment and a blank":   {"# The tiers.", "# Tiers.\n\n# More.", nil},
		"a hash inside a value":   {"sonnet", "sonnet#x", []string{"allocation_model_step_polish sonnet>sonnet#x"}},
		"a hash inside a quote":   {`"off"`, `"off # x"`, []string{"allocation_adaptation off>off # x"}},
		"a value moved to a line": {"step_polish: sonnet", "step_polish:\n  sonnet", []string{"allocation_model_step_polish sonnet>\nsonnet"}},
	} {
		t.Run(name, func(t *testing.T) {
			after := strings.Replace(shipped, c.old, c.new, 1)
			if after == shipped {
				t.Fatal("the case changes nothing")
			}
			if got := keys(t, shipped, after); !slices.Equal(got, c.want) {
				t.Errorf("got %q, want %q", got, c.want)
			}
		})
	}
}

// REQ-H1.16: a list that leaves out a cost measure, or gives one neither a
// setting nor the words that it has none, fails every comparison.
func TestChangesRefusesAnIncompleteList(t *testing.T) {
	with := func(settings ...string) []measure {
		l := slices.Clone(list)
		l[0].settings = settings
		return l
	}
	for name, c := range map[string]struct {
		list []measure
		ok   bool
	}{
		"the committed list":      {list, true},
		"a measure with none yet": {with(noneYet), true},
		"a measure left out":      {list[1:], false},
		"a measure given twice":   {append(slices.Clone(list), list[0]), false},
		"nothing for a measure":   {with(), false},
		"an empty setting":        {with(""), false},
		"every key":               {with("*"), false},
		"none yet and a setting":  {with(noneYet, "hosted_review_checks"), false},
	} {
		if _, err := changes(c.list, []byte(shipped), []byte(shipped)); (err == nil) != c.ok {
			t.Errorf("%s: %v", name, err)
		} else if err != nil && !strings.Contains(err.Error(), list[0].name) {
			t.Errorf("%s: %v does not name the measure", name, err)
		}
	}
	for _, name := range []string{
		"the hosted-review rule", "the usage ladder", "the model and effort tiers", "the handover threshold", "the idle-wait end",
	} {
		l := slices.DeleteFunc(slices.Clone(list), func(m measure) bool { return m.name == name })
		if len(l) != len(list)-1 {
			t.Errorf("the list gives %s %d times", name, len(list)-len(l))
		}
		if _, err := changes(l, []byte(shipped), []byte(shipped)); err == nil || !strings.Contains(err.Error(), name) {
			t.Errorf("without %s: %v", name, err)
		}
	}
}

func shippedDefaults(t *testing.T) map[string]string {
	t.Helper()
	b, err := os.ReadFile("../../../config/defaults.yml")
	if err != nil {
		t.Fatal(err)
	}
	ships, err := read(b)
	if err != nil {
		t.Fatal(err)
	}
	return ships
}

// REQ-H1.16: a change to a shipped setting of any measure is found, one key
// standing for each family.
func TestChangesHoldsEveryMeasure(t *testing.T) {
	ships := shippedDefaults(t)
	for _, key := range []string{
		"hosted_review_checks",
		"fleet_usage_weekly_defer_all", "fleet_downshift_model", "fleet_concurrency_reduced", "fleet_cap_opus",
		"fleet_credit_continuation_spend", "mission_control_usage_hold",
		"allocation_model_offload", "allocation_effort_step_polish", "allocation_adaptation", "allocation_adjustment_cap",
		"fleet_model_execution", "fleet_effort_execution",
		"mission_control_handover_context", "mission_control_handover_wakes", "mission_control_handover_compactions",
		"context_budget_threshold",
		"mission_control_worker_idle", "mission_control_worker_completed_grace", "mission_control_worker_lifetime",
	} {
		if _, ok := ships[key]; !ok {
			t.Errorf("%s is not shipped", key)
		}
		if got := keys(t, key+": 1\n", key+": 2\n"); !slices.Equal(got, []string{key + " 1>2"}) {
			t.Errorf("a changed %s: got %q", key, got)
		}
	}
	if got := keys(t, "allocation_petition: 1\n", "allocation_petition: 2\n"); got != nil {
		t.Errorf("a setting outside the list: got %q", got)
	}
}

// Each listed setting is one the defaults file ships, so a misspelt or
// renamed one does not leave its measure unheld.
func TestListNamesShippedSettings(t *testing.T) {
	ships := shippedDefaults(t)
	for _, m := range list {
		for _, s := range m.settings {
			found := s == noneYet
			for key := range ships {
				found = found || holds(s, key)
			}
			if !found {
				t.Errorf("%s: %s names no shipped setting", m.name, s)
			}
		}
	}
}

// A file the reader does not take whole is refused, never read as unchanged.
func TestChangesRefusesWhatItCannotRead(t *testing.T) {
	for name, add := range map[string]string{
		"a key given twice":   "allocation_adaptation: \"on\"\n",
		"a quoted key":        "\"fleet_usage_x\": 1\n",
		"a key with a space":  "fleet_usage_x : 1\n",
		"a flow mapping":      "{fleet_usage_x: 1}\n",
		"a second document":   "---\nallocation_adaptation: \"on\"\n",
		"a merge":             "<<: *x\n",
		"no space at a colon": "fleet_usage_x:1\n",
		"a block of text":     "fleet_usage_x: |\n  # 1\n",
	} {
		if _, err := Changes([]byte(shipped), []byte(shipped+add)); err == nil {
			t.Errorf("%s: read", name)
		}
	}
	if _, err := Changes([]byte(shipped), []byte("  indented: 1\n")); err == nil {
		t.Error("an indented first line: read")
	}
}

// REQ-G1.6: a citation names its keys and one file, and is a comment.
func TestCitations(t *testing.T) {
	got := Citations([]byte(`# Measured a_key, b_key: docs/a.md
#   Measured a_key: docs/b.md
# Measured c_key: docs/a.md and more
# Measured d_key:
# It was Measured e_key: docs/a.md
Measured f_key: docs/a.md
`))
	want := map[string][]string{"a_key": {"docs/a.md", "docs/b.md"}, "b_key": {"docs/a.md"}}
	if len(got) != len(want) {
		t.Fatalf("got %v", got)
	}
	for k, v := range want {
		if !slices.Equal(got[k], v) {
			t.Errorf("%s: %v, want %v", k, got[k], v)
		}
	}
}
