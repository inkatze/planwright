package sandbox

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const stateWhole = `{"permissions":{"deny":["Edit(~/.claude/plugins/data/*/core/**)","Edit(//**/.claude/steps/**)"],"allow":["Bash(ls)"]}}`

var stateFixture = []StateRule{
	{What: "store", Rule: "Edit(~/.claude/plugins/data/*/core/**)"},
	{What: "records", Rule: "Edit(//**/.claude/steps/**)"},
}

// REQ-C1.5: a file-tool write to the store or a record file is denied in
// every shipped profile.
func TestAProfileMissingAStateRuleFailsTheCheck(t *testing.T) {
	if got := CheckState("p", []byte(stateWhole), stateFixture); len(got) != 0 {
		t.Errorf("a whole profile: %q", got)
	}
	for _, r := range stateFixture {
		less := strings.Replace(stateWhole, `"`+r.Rule+`"`, `"Edit(x)"`, 1)
		if got := CheckState("p", []byte(less), stateFixture); len(got) != 1 || !strings.Contains(got[0], r.Rule) || !strings.Contains(got[0], r.What) {
			t.Errorf("a profile without %s: %q", r.Rule, got)
		}
		// An ask rule is not enough: a session's own yes would write it.
		asked := `{"permissions":{"deny":[],"ask":["` + r.Rule + `"]}}`
		if got := CheckState("p", []byte(asked), []StateRule{r}); len(got) != 1 {
			t.Errorf("a profile asking about %s: %q", r.Rule, got)
		}
		also := strings.Replace(stateWhole, `"Bash(ls)"`, `"`+r.Rule+`"`, 1)
		if got := CheckState("p", []byte(also), stateFixture); len(got) != 1 || !strings.Contains(got[0], "also allowed") {
			t.Errorf("a profile also allowing %s: %q", r.Rule, got)
		}
	}
	// A rule with alternatives is held by any one of them, and an allow of
	// either one loosens it.
	either := []StateRule{{What: "settings", Rule: "Edit(//**/streamjson/*/worker-settings.json) | Edit(//**/streamjson/**)"}}
	for _, deny := range []string{"Edit(//**/streamjson/*/worker-settings.json)", "Edit(//**/streamjson/**)"} {
		if got := CheckState("p", []byte(`{"permissions":{"deny":["`+deny+`"]}}`), either); len(got) != 0 {
			t.Errorf("a profile denying %s: %q", deny, got)
		}
	}
	if got := CheckState("p", []byte(`{"permissions":{"deny":["Edit(//**/streamjson/**)"],"allow":["Edit(//**/streamjson/*/worker-settings.json)"]}}`), either); len(got) != 1 {
		t.Errorf("a profile allowing one alternative: %q", got)
	}
	// Keys are read as the harness reads them, exactly: a list under another
	// letter case holds nothing.
	for name, text := range map[string]string{
		"a deny list in another case":         `{"permissions":{"Deny":["Edit(~/.claude/plugins/data/*/core/**)","Edit(//**/.claude/steps/**)"]}}`,
		"a permissions block in another case": `{"Permissions":{"deny":["Edit(~/.claude/plugins/data/*/core/**)","Edit(//**/.claude/steps/**)"]}}`,
	} {
		if got := CheckState("p", []byte(text), stateFixture); len(got) == 0 {
			t.Errorf("%s: no finding", name)
		}
	}
	if got := CheckState("p", []byte(`{"permissions":{"deny":["Edit(~/.claude/plugins/data/*/core/**)","Edit(//**/.claude/steps/**)"],"Allow":["Edit(//**/.claude/steps/**)"]}}`), stateFixture); len(got) != 0 {
		t.Errorf("an allow list in another case is no list the harness reads: %q", got)
	}
	for name, text := range map[string]string{"not JSON": "{", "no permissions": `{"hooks":{}}`} {
		if got := CheckState("p", []byte(text), stateFixture); len(got) != 1 {
			t.Errorf("%s: %q", name, got)
		}
	}
}

func TestTheStateRulesNameEachThingWriteDenied(t *testing.T) {
	seen := map[string]bool{}
	for _, r := range StateRules() {
		seen[r.What] = true
		if !strings.HasPrefix(r.Rule, "Edit(") {
			t.Errorf("%s is not a file-tool rule", r.Rule)
		}
	}
	for _, what := range []string{"store", "records", "decision-log", "policy", "settings"} {
		if !seen[what] {
			t.Errorf("no rule write-denies the %s", what)
		}
	}
	// Each bad line sits in an otherwise whole catalog, so only the line fails.
	var whole strings.Builder
	for _, what := range stateKinds {
		whole.WriteString(what + "\tEdit(x)\n")
	}
	if _, err := parseState(whole.String()); err != nil {
		t.Fatalf("a whole catalog: %v", err)
	}
	for name, line := range map[string]string{
		"an unknown thing": "audit\tEdit(x)\n", "no rule": "store\t\n", "no tab": "store Edit(x)\n",
		"a third column": "store\tEdit(x)\ty\n", "a read rule": "store\tRead(x)\n",
		"an empty alternative": "store\tEdit(x) | \n", "a read alternative": "store\tEdit(x) | Read(x)\n",
	} {
		if _, err := parseState(whole.String() + line); err == nil {
			t.Errorf("%s was read", name)
		}
	}
	if _, err := parseState("store\tEdit(x)\n"); err == nil {
		t.Error("a catalog holding only the store was read")
	}
}

// Each shipped settings profile under config/ write-denies the store, the
// records, the decision log, the policy data and the settings profiles.
func TestTheShippedProfilesWriteDenyTheCoreState(t *testing.T) {
	got, err := CheckStateDir(filepath.Join("..", "..", ".."), StateRules())
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 0 {
		t.Errorf("the shipped profiles:\n%s", strings.Join(got, "\n"))
	}
}

func TestEveryProfileUnderConfigIsHeldToTheState(t *testing.T) {
	root := t.TempDir()
	if got, err := CheckStateDir(root, stateFixture); err != nil || len(got) != 1 {
		t.Errorf("a repository shipping no profile: %q, %v", got, err)
	}
	if err := os.Mkdir(filepath.Join(root, "config"), 0o700); err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{"a-settings.json": stateWhole, "b-settings.json": `{"permissions":{"deny":[]}}`} {
		if err := os.WriteFile(filepath.Join(root, "config", name), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := CheckStateDir(root, stateFixture)
	if err != nil || len(got) != len(stateFixture) {
		t.Fatalf("%q, %v", got, err)
	}
	for _, line := range got {
		if !strings.HasPrefix(line, "b-settings.json: ") {
			t.Errorf("a finding for another profile: %s", line)
		}
	}
}

// The worker profile alone leaves the step records open to the file tools;
// every other rule still holds it, and every other profile keeps that one.
func TestOnlyTheWorkerProfileLeavesStepRecordsOpen(t *testing.T) {
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "config"), 0o700); err != nil {
		t.Fatal(err)
	}
	storeOnly := `{"permissions":{"deny":["Edit(~/.claude/plugins/data/*/core/**)"]}}`
	for _, name := range []string{"worker-settings.json", "tower-settings.json"} {
		if err := os.WriteFile(filepath.Join(root, "config", name), []byte(storeOnly), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := CheckStateDir(root, stateFixture)
	if err != nil || len(got) != 1 || !strings.HasPrefix(got[0], "tower-settings.json: no deny rule Edit(//**/.claude/steps/**)") {
		t.Errorf("%q, %v", got, err)
	}
	if err := os.WriteFile(filepath.Join(root, "config", "worker-settings.json"), []byte(`{"permissions":{"deny":[]}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, _ := CheckStateDir(root, stateFixture); !slices.Contains(got, "worker-settings.json: no deny rule Edit(~/.claude/plugins/data/*/core/**) (the store)") {
		t.Errorf("the worker profile left the store open: %q", got)
	}
}

// The sandbox profile carries the same file-tool rules as the shipped ones.
func TestTheSandboxProfileWriteDeniesTheCoreState(t *testing.T) {
	for _, s := range []Session{worker, mc} {
		if got := CheckState(string(s.Kind), render(t, s, capable), StateRules()); len(got) != 0 {
			t.Errorf("%s: %q", s.Kind, got)
		}
	}
}
