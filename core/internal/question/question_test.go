package question

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// repoRoot is the repository this package sits in.
func repoRoot(t *testing.T) string {
	t.Helper()
	_, here, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate this test file")
	}
	return filepath.Clean(filepath.Join(filepath.Dir(here), "..", "..", ".."))
}

// entry is one rule-block.sh entries line naming this check as its test arm.
func entry(id, checks string) string {
	return strings.Join([]string{"rule", id, "Selectors with recommendations", "test", CodeHome, "core/internal/question/question_test.go", checks}, "\t")
}

// every is the rules the shipped doc names this check for.
func every(t *testing.T) Rules {
	t.Helper()
	r, err := FromEntries(strings.Join([]string{
		entry(NoIdentifiers, "no identifiers"),
		entry(NoSectionTags, "no bracketed section tags"),
		entry(OneAsk, "one ask"),
		entry(OptionConsequence, "every option a consequence and a limit"),
	}, "\n"))
	if err != nil {
		t.Fatal(err)
	}
	return r
}

type opt struct{ label, description string }

func ask(q string, opts ...opt) json.RawMessage {
	type option struct {
		Label       string `json:"label"`
		Description string `json:"description"`
	}
	list := make([]option, 0, len(opts))
	for _, o := range opts {
		list = append(list, option{o.label, o.description})
	}
	b, err := json.Marshal(map[string]any{
		"questions": []any{map[string]any{"question": q, "header": "Pick", "options": list, "multiSelect": false}},
	})
	if err != nil {
		panic(err)
	}
	return b
}

var (
	keep = opt{"Keep the current order", "Nothing moves; it does not shorten the wait for the slow job."}
	move = opt{"Run the slow job first", "The release starts an hour sooner, but only when the runner is free."}
)

// REQ-E1.11: a conforming question passes every rule.
func TestAConformingQuestionPasses(t *testing.T) {
	v := every(t).Check(ask("Which job should run first tonight?", keep, move))
	if v.Refused() {
		t.Fatalf("a conforming question was refused: %v", v.Reasons)
	}
}

// REQ-E1.11: each fault is refused, its reason naming the rule and where.
func TestEachFaultIsRefusedWithItsReason(t *testing.T) {
	cases := []struct {
		name  string
		in    json.RawMessage
		rule  string
		where string
	}{
		{"requirement identifier", ask("Does REQ-E1.11 hold for this run?", keep, move), NoIdentifiers, "REQ-E1.11"},
		{"decision identifier", ask("Which job should run first tonight?", keep, opt{"Follow D-33", "The check reads the doc, but only the installed copy."}), NoIdentifiers, "D-33"},
		{"task identifier", ask("Which job should run first tonight?", keep, opt{"Run it", "Task 5.1 lands first, but not before CI."}), NoIdentifiers, "Task 5.1"},
		{"short task identifier", ask("Which job should run first tonight?", keep, opt{"Run T-12", "It lands first, but not before CI."}), NoIdentifiers, "T-12"},
		{"bracketed tag in the question", ask("[Risks] Which job should run first tonight?", keep, move), NoSectionTags, "[Risks]"},
		{"bracketed tag in a label", ask("Which job should run first tonight?", opt{"[2/5] Keep", "Nothing moves; it does not shorten the wait."}, move), NoSectionTags, "[2/5]"},
		{"two asks", ask("Should the slow job run first? Or should it wait for the release?", keep, move), OneAsk, "2 asks"},
		{"no consequence", ask("Which job should run first tonight?", keep, opt{"Run the slow job first", ""}), OptionConsequence, "no consequence"},
		{"no limit", ask("Which job should run first tonight?", keep, opt{"Run the slow job first", "The release starts an hour sooner."}), OptionConsequence, "no stated limit"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v := every(t).Check(c.in)
			if !v.Refused() {
				t.Fatal("the question passed")
			}
			joined := strings.Join(v.Reasons, "\n")
			if !strings.Contains(joined, c.rule) || !strings.Contains(joined, c.where) {
				t.Errorf("reasons %q do not name rule %s and %q", joined, c.rule, c.where)
			}
		})
	}
}

// A markdown link and a checkbox are no section tags.
func TestLinksAndCheckboxesAreNoTags(t *testing.T) {
	v := every(t).Check(ask("Which job should run first tonight?", keep,
		opt{"Run the slow job first", "The release starts sooner, as [the runbook](https://example.com) says, but not before [ ] or [x] is ticked."}))
	if v.Refused() {
		t.Fatalf("a link or checkbox was read as a tag: %v", v.Reasons)
	}
}

// A contracted negation states a limit, in either apostrophe.
func TestAContractedNegationIsALimit(t *testing.T) {
	r := every(t)
	for _, d := range []string{"The release starts sooner; it doesn't wait for CI.", "The release starts sooner; it doesn’t wait for CI."} {
		if v := r.Check(ask("Which job should run first tonight?", keep, opt{"Run the slow job first", d})); v.Refused() {
			t.Errorf("%q was read as stating no limit: %v", d, v.Reasons)
		}
	}
}

// A question mark inside a link's query is no ask; a full-width one is.
func TestAsksAreSentenceEnds(t *testing.T) {
	r := every(t)
	if v := r.Check(ask("Should the job at https://example.com/run?id=7 run first?", keep, move)); v.Refused() {
		t.Errorf("a link's query was counted as an ask: %v", v.Reasons)
	}
	if v := r.Check(ask("Should the slow job run first？ Or should it wait？", keep, move)); !v.Refused() {
		t.Error("two full-width asks passed")
	}
	if v := r.Check(ask("どちらにしますか？今すぐ進めますか？", keep, move)); !v.Refused() {
		t.Error("two full-width asks with no space between them passed")
	}
}

// REQ-E1.11: a question the check cannot parse is refused, never shown.
func TestAnUnparseableQuestionIsRefused(t *testing.T) {
	for name, in := range map[string]string{
		"not json":        `{"questions":`,
		"no questions":    `{}`,
		"empty questions": `{"questions":[]}`,
		"no text":         `{"questions":[{"question":"","options":[{"label":"a","description":"b, but not c"}]}]}`,
		"no options":      `{"questions":[{"question":"Which one?"}]}`,
		"wrong type":      `{"questions":[{"question":7,"options":[]}]}`,
	} {
		t.Run(name, func(t *testing.T) {
			v := every(t).Check(json.RawMessage(in))
			if !v.Refused() || !strings.Contains(strings.Join(v.Reasons, " "), "cannot parse") {
				t.Errorf("an unparseable question got %v", v.Reasons)
			}
		})
	}
}

// Every question of a call is checked, each reason naming which.
func TestEveryQuestionOfACallIsChecked(t *testing.T) {
	in := `{"questions":[` +
		`{"question":"Which job should run first tonight?","options":[{"label":"Keep","description":"Nothing moves; it does not shorten the wait."}]},` +
		`{"question":"Is D-33 right?","options":[{"label":"Keep","description":"Nothing moves; it does not shorten the wait."}]}]}`
	v := every(t).Check(json.RawMessage(in))
	if len(v.Reasons) != 1 || !strings.Contains(v.Reasons[0], "question 2") {
		t.Errorf("reasons %q, want one naming question 2", v.Reasons)
	}
}

// REQ-E1.11: the check applies exactly the rules the block names it for, so
// a rule the block drops, or moves to an open gap, no longer refuses.
func TestTheBlockChoosesTheRules(t *testing.T) {
	two := ask("Should the slow job run first? Or should it wait?", keep, move)
	if !every(t).Check(two).Refused() {
		t.Fatal("two asks passed with the one-ask rule in the block")
	}
	gap := strings.Join([]string{"rule", OneAsk, "Selectors with recommendations", "gap", "the question check", "the section", "one ask"}, "\t")
	other := strings.Join([]string{"rule", "selector-no-identifiers", "Selectors with recommendations", "test", "scripts/other.sh", "tests/test-other.sh", "no identifiers"}, "\t")
	r, err := FromEntries(strings.Join([]string{entry(NoIdentifiers, "no identifiers"), gap, other, "exempt\tThe three disciplines\ta heading"}, "\n"))
	if err != nil {
		t.Fatal(err)
	}
	if v := r.Check(two); v.Refused() {
		t.Errorf("two asks were refused with the one-ask rule moved to a gap: %v", v.Reasons)
	}
	if r.Digest == every(t).Digest {
		t.Error("a different rule set kept the same digest")
	}
}

// The digest moves when a rule's checks text changes, and only then.
func TestTheDigestFollowsTheRules(t *testing.T) {
	a, err := FromEntries(entry(OneAsk, "one ask"))
	if err != nil {
		t.Fatal(err)
	}
	b, err := FromEntries(entry(OneAsk, "one ask"))
	if err != nil {
		t.Fatal(err)
	}
	c, err := FromEntries(entry(OneAsk, "a question holds one ask"))
	if err != nil {
		t.Fatal(err)
	}
	if a.Digest != b.Digest || a.Digest == c.Digest || !strings.HasPrefix(a.Digest, "sha256:") {
		t.Errorf("digests %s %s %s", a.Digest, b.Digest, c.Digest)
	}
}

// A rule the block names this check for and that no judge here knows is
// listed as unknown, the known rules still judged, and the digest moves.
func TestARuleWithNoJudgeIsListedUnknown(t *testing.T) {
	r, err := FromEntries(entry(OneAsk, "one ask") + "\n" + entry("selector-something-new", "something"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(r.Unknown, " ") != "selector-something-new" || strings.Join(r.IDs(), " ") != OneAsk {
		t.Errorf("unknown %v, judged %v", r.Unknown, r.IDs())
	}
	if !r.Check(ask("Should the slow job run first? Or should it wait?", keep, move)).Refused() {
		t.Error("a known rule was not judged beside an unknown one")
	}
	known, err := FromEntries(entry(OneAsk, "one ask"))
	if err != nil {
		t.Fatal(err)
	}
	if known.Digest == r.Digest {
		t.Error("an unknown rule left the digest unchanged")
	}
	if _, err := FromEntries("rule\tbroken"); err == nil {
		t.Error("a short entry line loaded")
	}
}

// fixtureRoot is a planwright root holding the shared parser and the given
// rule file.
func fixtureRoot(t *testing.T, rules string) string {
	t.Helper()
	root := t.TempDir()
	for _, dir := range []string{"scripts", "doctrine"} {
		if err := os.MkdirAll(filepath.Join(root, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"rule-block.sh", "spec-parse.sh"} {
		b, err := os.ReadFile(filepath.Join(repoRoot(t), "scripts", name))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, "scripts", name), b, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(root, RulesFile), []byte(rules), 0o644); err != nil {
		t.Fatal(err)
	}
	return root
}

// REQ-E1.11: the check reads the rule file under the root it is given, so a
// change to that block changes the verdict.
func TestLoadReadsTheRootsRuleFile(t *testing.T) {
	block := func(arm string) string {
		return "rule: " + OneAsk + "\nat: Selectors with recommendations\nchecks: a question holds one ask\n" + arm + "\n"
	}
	two := ask("Should the slow job run first? Or should it wait?", keep, move)
	r, err := Load(context.Background(), fixtureRoot(t, block("test: "+CodeHome+"\nfixture: core/internal/question/question_test.go")))
	if err != nil {
		t.Fatal(err)
	}
	if !r.Check(two).Refused() {
		t.Error("two asks passed under a block naming the one-ask rule")
	}
	r2, err := Load(context.Background(), fixtureRoot(t, block("gap: *(Open gap: code home the question check; held today by the section.)*")))
	if err != nil {
		t.Fatal(err)
	}
	if r2.Check(two).Refused() || r2.Digest == r.Digest {
		t.Error("moving the rule to a gap neither changed the verdict nor the digest")
	}
	if _, err := Load(context.Background(), fixtureRoot(t, "rule: broken\n")); err == nil {
		t.Error("a malformed rule file loaded")
	}
}

// The shipped doc names this check for the four rules it judges, and
// CodeHome names question.go, the file holding the judges.
func TestTheShippedBlockNamesThisCheck(t *testing.T) {
	if filepath.Base(CodeHome) != "question.go" {
		t.Fatalf("CodeHome %s does not name question.go", CodeHome)
	}
	if _, err := os.Stat(filepath.Join(repoRoot(t), CodeHome)); err != nil {
		t.Fatal(err)
	}
	r, err := Load(context.Background(), repoRoot(t))
	if err != nil {
		t.Fatal(err)
	}
	want := []string{NoIdentifiers, NoSectionTags, OneAsk, OptionConsequence}
	if strings.Join(r.IDs(), " ") != strings.Join(want, " ") {
		t.Errorf("the shipped block names this check for %v, want %v", r.IDs(), want)
	}
}
