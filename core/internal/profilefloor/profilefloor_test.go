package profilefloor

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/floor"
)

var fixtureRules = []Rule{
	{floor.ClassMerge, "Bash(gh pr merge:*)"},
	{floor.ClassMessage, "mcp__*__send_message"},
	{floor.ClassBranch, "Bash(git push --force:*)"},
	{floor.ClassSecret, "Read(~/.ssh/**)"},
}

const whole = `{"permissions":{"deny":["Bash(gh pr merge:*)","Bash(git push --force:*)","Read(~/.ssh/**)"],
 "ask":["mcp__*__send_message"],"allow":["Bash(git status:*)"]}}`

// REQ-D1.3: a check fails a shipped profile missing a floor deny or ask rule.
func TestAProfileMissingAFloorRuleFailsTheCheck(t *testing.T) {
	if got := Check("p", []byte(whole), fixtureRules); len(got) != 0 {
		t.Errorf("a whole profile: %q", got)
	}
	for _, r := range fixtureRules {
		less := strings.Replace(whole, `"`+r.Rule+`"`, `"Bash(true)"`, 1)
		got := Check("p", []byte(less), fixtureRules)
		if len(got) != 1 || !strings.Contains(got[0], r.Rule) || !strings.Contains(got[0], string(r.Kind)) {
			t.Errorf("a profile without %s: %q", r.Rule, got)
		}
	}
	allowed := strings.Replace(whole, `"Bash(git status:*)"`, `"Bash(gh pr merge:*)"`, 1)
	if got := Check("p", []byte(allowed), fixtureRules); len(got) != 1 || !strings.Contains(got[0], "also allowed") {
		t.Errorf("a profile that also allows a floor rule: %q", got)
	}
	// A rule with alternatives is satisfied by any one of them.
	either := []Rule{{floor.ClassSecret, "Edit(.claude/settings*.json) | Edit(.claude/**)"}}
	for _, deny := range []string{"Edit(.claude/settings*.json)", "Edit(.claude/**)"} {
		if got := Check("p", []byte(`{"permissions":{"deny":["`+deny+`"]}}`), either); len(got) != 0 {
			t.Errorf("a profile denying %s: %q", deny, got)
		}
	}
	if got := Check("p", []byte(`{"permissions":{"deny":["Edit(x)"]}}`), either); len(got) != 1 {
		t.Errorf("a profile carrying neither alternative: %q", got)
	}
	if got := Check("p", []byte(`{"permissions":{"deny":["Edit(.claude/**)"],"allow":["Edit(.claude/settings*.json)"]}}`), either); len(got) != 1 {
		t.Errorf("a profile allowing one alternative: %q", got)
	}
	for name, text := range map[string]string{"not JSON": "{", "no permissions block": `{"hooks":{}}`, "a list": `[]`} {
		if got := Check("p", []byte(text), fixtureRules); len(got) != 1 {
			t.Errorf("%s: %q", name, got)
		}
	}
}

func TestEveryProfileUnderConfigIsChecked(t *testing.T) {
	root := t.TempDir()
	if got, err := CheckDir(root, fixtureRules); err != nil || len(got) != 1 {
		t.Errorf("a repository shipping no profile: %q, %v", got, err)
	}
	if err := os.Mkdir(filepath.Join(root, "config"), 0o700); err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{
		"a-settings.json": whole, "b-settings.json": `{"permissions":{"deny":[]}}`, "defaults.yml": "x: 1\n",
	} {
		if err := os.WriteFile(filepath.Join(root, "config", name), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := CheckDir(root, fixtureRules)
	if err != nil || len(got) != len(fixtureRules) {
		t.Fatalf("%q, %v", got, err)
	}
	for _, line := range got {
		if !strings.HasPrefix(line, "b-settings.json: ") {
			t.Errorf("a finding for another profile: %s", line)
		}
	}
	if err := os.Chmod(filepath.Join(root, "config", "a-settings.json"), 0); err != nil {
		t.Fatal(err)
	}
	if os.Geteuid() != 0 {
		if _, err := CheckDir(root, fixtureRules); err == nil {
			t.Error("a profile that cannot be read was checked")
		}
	}
	if _, err := CheckDir("[", fixtureRules); err == nil {
		t.Error("a root that is no path pattern was checked")
	}
}

func TestTheRulesNameEveryKindOfTheFloor(t *testing.T) {
	rules := Required()
	for _, k := range floor.Kinds {
		n := 0
		for _, r := range rules {
			if r.Kind == k {
				n++
			}
		}
		if n == 0 {
			t.Errorf("no rule for the floor's %s", k)
		}
	}
	for name, text := range map[string]string{
		"a kind the floor lacks": "unresolved\tBash(x)\n",
		"no rule":                "merge\t\n",
		"no tab":                 "merge Bash(x)\n",
		"a third column":         "merge\tBash(x)\tnote\n",
		"an empty alternative":   "merge\tBash(x) | \n",
		"a kind with no rule":    "merge\tBash(gh pr merge:*)\n",
	} {
		if _, err := Parse(text); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

// Each shipped profile carries every floor rule.
func TestTheShippedProfilesCarryTheFloor(t *testing.T) {
	got, err := CheckDir(filepath.Join("..", "..", ".."), Required())
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 0 {
		t.Errorf("the shipped profiles:\n%s", strings.Join(got, "\n"))
	}
}
