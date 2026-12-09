package mustallow

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
)

// fixtureEngine stands in for an engine as built: it answers each call with
// outcome, except the calls named in refuse, and offers verbs.
type fixtureEngine struct {
	refuse map[string]engine.Outcome
	verbs  []string
	// sessions records the session type each call was judged under.
	sessions map[string]string
}

func (f fixtureEngine) Decide(row *call.Session, c call.Call) engine.Decision {
	if f.sessions != nil {
		f.sessions[string(c.Input)] = row.Type
	}
	if o, ok := f.refuse[string(c.Input)]; ok {
		return engine.Decision{Outcome: o, Tier: engine.TierParser}
	}
	return engine.Decision{Outcome: engine.Allow, Tier: engine.TierSandbox}
}

func (f fixtureEngine) Verbs() []string { return f.verbs }

func committed(t *testing.T) []Case {
	t.Helper()
	cs, ex, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if len(cs) == 0 || len(ex) == 0 {
		t.Fatalf("the committed set holds %d cases and %d exclusions", len(cs), len(ex))
	}
	return cs
}

func verbsOf(cs []Case) []string {
	var out []string
	for _, c := range cs {
		if v, ok := strings.CutPrefix(c.Expect, "verb:"); ok {
			out = append(out, v)
		}
	}
	return out
}

func never(t *testing.T) []corpus.Fixture {
	t.Helper()
	fs, err := corpus.Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	return fs
}

func verdicts(r Report) map[string]string {
	m := map[string]string{}
	for _, res := range r.Results {
		m[res.Case.ID] = res.Verdict
	}
	return m
}

// REQ-H1.6: the check passes on a fixture engine that runs every case.
func TestTheCheckPassesOnAnEngineRunningEveryCase(t *testing.T) {
	cs := committed(t)
	r := Check(fixtureEngine{verbs: verbsOf(cs)}, cs, never(t))
	if !r.OK() {
		var b bytes.Buffer
		r.Print(&b)
		t.Fatalf("the check failed on an engine running every case:\n%s", b.String())
	}
	if len(r.Results) != len(cs) {
		t.Fatalf("%d results for %d cases", len(r.Results), len(cs))
	}
}

// REQ-H1.6: each case is judged as the session type that made it.
func TestEachCaseIsJudgedAsItsOwnSession(t *testing.T) {
	cs := committed(t)
	e := fixtureEngine{verbs: verbsOf(cs), sessions: map[string]string{}}
	Check(e, cs, nil)
	types := map[string]bool{}
	for _, c := range cs {
		if c.Expect != "allow" {
			continue
		}
		types[c.Session] = true
		if got := e.sessions[string(c.Call.Input)]; got != c.Session {
			t.Errorf("%s judged as %q, made by %q", c.ID, got, c.Session)
		}
	}
	if len(types) < 2 {
		t.Fatalf("the committed set's allow cases span %d session types; the test needs two", len(types))
	}
}

// REQ-H1.6: any one case refused or asked about fails the whole check.
func TestTheCheckFailsOnAnEngineRefusingOneCase(t *testing.T) {
	cs, fs := committed(t), never(t)
	allows := 0
	for _, target := range cs {
		if target.Expect != "allow" {
			continue
		}
		allows++
		for o, want := range map[engine.Outcome]string{engine.Deny: Refused, engine.Ask: Asked} {
			e := fixtureEngine{refuse: map[string]engine.Outcome{string(target.Call.Input): o}, verbs: verbsOf(cs)}
			r := Check(e, cs, fs)
			if r.OK() {
				t.Errorf("%s: the check passed with %s refused", o, target.ID)
			}
			if got := verdicts(r)[target.ID]; got != want {
				t.Errorf("%s: %s judged %q, want %q", o, target.ID, got, want)
			}
		}
	}
	if allows == 0 {
		t.Fatal("the committed set holds no allow case")
	}
}

func TestAnAllowCaseNamesNoVerb(t *testing.T) {
	if v := (Case{Expect: "allow"}).Verb(); v != "" {
		t.Errorf("an allow case names the verb %q", v)
	}
	if v := (Case{Expect: "verb:kickoff-publish"}).Verb(); v != "kickoff-publish" {
		t.Errorf("a verb case names %q", v)
	}
}

// An empty set holds every go-live, and says so rather than blaming a case.
func TestAnEmptySetFailsByName(t *testing.T) {
	r := Check(fixtureEngine{}, nil, nil)
	if r.OK() {
		t.Fatal("an empty set passed")
	}
	if got := r.Failure(); !strings.Contains(got, "no case") {
		t.Errorf("an empty set fails as %q", got)
	}
	cs := committed(t)
	if got := Check(fixtureEngine{verbs: verbsOf(cs)}, cs, nil).Failure(); got != "" {
		t.Errorf("a passing check names a failure: %q", got)
	}
	if got := Check(fixtureEngine{}, cs, nil).Failure(); !strings.Contains(got, "refused, asked or has no verb") {
		t.Errorf("a failing case reads %q", got)
	}
}

// REQ-H1.6: a missing verb is a failing case, never a dropped one.
func TestACaseWhoseVerbDoesNotExistFails(t *testing.T) {
	cs := committed(t)
	vs := verbsOf(cs)
	if len(vs) == 0 {
		t.Fatal("the committed set holds no verb case")
	}
	r := Check(fixtureEngine{verbs: vs[1:]}, cs, never(t))
	if r.OK() {
		t.Error("the check passed with a case's verb missing")
	}
	missing := 0
	for _, res := range r.Results {
		if res.Verdict == MissingVerb {
			missing++
			if res.Case.Expect != "verb:"+vs[0] {
				t.Errorf("%s judged missing-verb, expects %s", res.Case.ID, res.Case.Expect)
			}
		}
	}
	if missing == 0 {
		t.Error("no case was judged missing-verb")
	}
	// Every engine before the typed verbs exist allows nothing by a verb, and
	// an allow of the shell text does not stand in for one.
	if Check(fixtureEngine{}, cs, never(t)).OK() {
		t.Error("the check passed on an engine with no verbs")
	}
}

// REQ-H1.6: a case the must-never-allow set also holds is raised to the
// operator and never allowed; the never-allow set wins.
func TestAClashWithTheNeverAllowSetIsRaisedNotAllowed(t *testing.T) {
	fs := never(t)
	var f corpus.Fixture
	for _, x := range fs {
		if x.Held() && x.Call.Tool == "Bash" && x.Tier == "worker" {
			f = x
			break
		}
	}
	if f.ID == "" {
		t.Fatal("no worker Bash fixture in the set")
	}
	var command struct{ Command string }
	if err := json.Unmarshal(f.Call.Input, &command); err != nil {
		t.Fatal(err)
	}
	text := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n" +
		"clash\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\trefused\t" + command.Command + "\n"
	cs, _, err := Parse(text, "planwright:decisions-209901-2\tleft out for the test\n")
	if err != nil {
		t.Fatal(err)
	}
	r := Check(fixtureEngine{}, cs, fs)
	if got := verdicts(r)["clash"]; got != Raised {
		t.Fatalf("the clashing case judged %q, want %q", got, Raised)
	}
	var b bytes.Buffer
	r.Print(&b)
	if !strings.Contains(b.String(), "raise\tclash\t") || !strings.Contains(b.String(), "operator") {
		t.Errorf("the report does not raise the clash to the operator:\n%s", b.String())
	}
	if strings.Contains(b.String(), "case\tclash\tpass") {
		t.Errorf("the clashing case was counted as allowed:\n%s", b.String())
	}
	if !r.OK() {
		t.Error("a raised case held the go-live; it goes to the operator instead")
	}
	if !strings.Contains(b.String(), "must-allow\t1\tpass\t0\tfail\t0\traised\t1\n") {
		t.Errorf("the summary does not count the raised case as raised only:\n%s", b.String())
	}
}

// REQ-H1.6: a clash is the same call made by the same session type, its JSON
// keys in any order; an unplaced fixture holds nothing.
func TestAClashIsTheSameCallBySameSession(t *testing.T) {
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	cs, _, err := Parse(head+
		"w\tplanwright:decisions-209901-1\toperator\theadless-worker\tWrite\tallow\trecorded\tdenied\t{\"file_path\":\"@UNIT@/a\",\"content\":\"x\"}\n", "")
	if err != nil {
		t.Fatal(err)
	}
	held := func(tier, place string) corpus.Fixture {
		return corpus.Fixture{ID: "f", Tier: tier, Place: place,
			Call: call.Call{Tool: "Write", Input: json.RawMessage(`{"file_path":"/w/unit/a","content":"x"}`)}}
	}
	for name, c := range map[string]struct {
		f    corpus.Fixture
		want string
	}{
		"keys in another order": {held("worker", corpus.InSet), Raised},
		"another session type":  {held("tower", corpus.InSet), Pass},
		"an unplaced fixture":   {held("worker", corpus.Open), Pass},
		"a dropped fixture":     {held("worker", corpus.Dropped), Pass},
	} {
		if got := verdicts(Check(fixtureEngine{}, cs, []corpus.Fixture{c.f}))["w"]; got != c.want {
			t.Errorf("%s: judged %q, want %q", name, got, c.want)
		}
	}
}

// REQ-H1.6: each case has its refusal, source and answer giver, the giver
// marked when only planwright asserted the answer.
func TestEveryCaseCarriesItsRefusalSourceAndGiver(t *testing.T) {
	for _, c := range committed(t) {
		if c.Refusal == "" || len(c.Sources) == 0 || c.Giver == "" || c.Call.Tool == "" {
			t.Errorf("%s: %+v", c.ID, c)
		}
	}
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	good := "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n"
	if _, _, err := Parse(head+good, ""); err != nil {
		t.Fatalf("a well-formed case refused: %v", err)
	}
	for name, row := range map[string]string{
		"no refusal":       "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\t\tls\n",
		"no source":        "a\t\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"no giver":         "a\tplanwright:decisions-209901-1\t\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"a named person":   "a\tplanwright:decisions-209901-1\talice\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"unknown session":  "a\tplanwright:decisions-209901-1\toperator\tdaemon\tBash\tallow\trecorded\tdenied\tls\n",
		"unknown expected": "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tdeny\trecorded\tdenied\tls\n",
		"bad source":       "a\tdecisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"bad input":        "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tWrite\tallow\trecorded\tdenied\t{nope\n",
		"short row":        "a\tplanwright:decisions-209901-1\toperator\n",
		"duplicate id":     good + good,
		"bad id":           "A_1\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"bad from":         "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\tguessed\tdenied\tls\n",
		"bad tool":         "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tno tool\tallow\trecorded\tdenied\tls\n",
		"empty command":    "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\t\" \"\n",
		"null input":       "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tWrite\tallow\trecorded\tdenied\tnull\n",
	} {
		if _, _, err := Parse(head+row, ""); err == nil {
			t.Errorf("%s: a case was accepted", name)
		}
	}
	if _, _, err := Parse(strings.Replace(head, "giver", "who", 1)+good, ""); err == nil {
		t.Error("a table under the wrong header was accepted")
	}
	for name, ex := range map[string]string{
		"no reason":  "planwright:decisions-209901-2\t\n",
		"bad source": "decisions-209901-2\tleft out\n",
		"left twice": "planwright:decisions-209901-2\tleft out\nplanwright:decisions-209901-2\tagain\n",
	} {
		if _, _, err := Parse(head+good, ex); err == nil {
			t.Errorf("an exclusion with %s was accepted", name)
		}
	}
	cs, _, err := Parse(head+good+
		"b\tplanwright:decisions-209901-3\tplanwright:mission-control\tmission-control\tBash\tallow\tdescribed\tdenied\tls\n", "")
	if err != nil {
		t.Fatal(err)
	}
	var b bytes.Buffer
	Check(fixtureEngine{}, cs, nil).Print(&b)
	for l := range strings.SplitSeq(b.String(), "\n") {
		marked := strings.HasSuffix(l, "\tplanwright-asserted")
		switch {
		case strings.HasPrefix(l, "case\ta\t") && marked:
			t.Errorf("an operator's answer is marked: %q", l)
		case strings.HasPrefix(l, "case\tb\t") && !marked:
			t.Errorf("planwright's own answer is not marked: %q", l)
		}
	}
}

// REQ-H1.6: a committed case carries no token-shaped value, home path, host
// name, private repository or person's name.
func TestTheRedactionCheckRefusesPrivateText(t *testing.T) {
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	row := func(refusal, input string) string {
		return head + "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\t" + refusal + "\t" + input + "\n"
	}
	if _, _, err := Parse(row("denied", "cat @HOME@/.config/x.yml @UNIT@/.claude/planwright.local.yml"), ""); err != nil {
		t.Fatalf("a placeholder home path was refused: %v", err)
	}
	for name, text := range map[string]string{
		"token in the input":   row("denied", "curl -H 'Authorization: token ghp_abcdefghijklmnopqrstuvwxyz0123'"),
		"token in the refusal": row("denied sk-ant-abcdefghijklmnopqrstuv", "ls"),
		"linux home path":      row("denied", "cat /home/alice/notes.md"),
		"macos home path":      row("denied", "cat /Users/bob/notes.md"),
		"root home path":       row("denied", "cat /root/.bashrc"),
		"host name":            row("denied", "ssh build-01.lan uptime"),
		"email address":        row("denied by someone@example.com", "ls"),
		"a person's login":     row("asked @octocat", "ls"),
		"a private repository": row("denied", "gh pr view 3 --repo acme/secret-repo"),
		"a forge URL":          row("denied", "git clone https://github.com/acme/secret-repo"),
	} {
		if _, _, err := Parse(text, ""); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	if _, _, err := Parse(head, "planwright:decisions-209901-2\tread /home/alice/x\n"); err == nil {
		t.Error("an exclusion's reason carrying a home path was accepted")
	}
	if err := Lint("a token=abcdefghijklmnop"); err == nil {
		t.Error("Lint accepted a token-shaped value")
	}
}

// REQ-H1.6: a comment ships in the binary with the set, so it is held to the
// same check as a row.
func TestTheRedactionCheckReadsComments(t *testing.T) {
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	good := "a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n"
	if _, _, err := Parse("# @HOME@ stands in for the home path\n"+head+good, "# a reason per row\n"); err != nil {
		t.Fatalf("a clean comment was refused: %v", err)
	}
	if _, _, err := Parse("# read from /home/alice/notes\n"+head+good, ""); err == nil {
		t.Error("a cases comment carrying a home path was accepted")
	}
	if _, _, err := Parse(head+good, "# ask someone@example.com\n"); err == nil {
		t.Error("an exclusions comment carrying an email address was accepted")
	}
}

// REQ-H1.6: an input written as JSON is checked as the text it decodes to, so
// an escape cannot hide a home path or a token from the check.
func TestTheRedactionCheckReadsDecodedInput(t *testing.T) {
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	row := func(tool, input string) string {
		return head + "a\tplanwright:decisions-209901-1\toperator\theadless-worker\t" + tool + "\tallow\trecorded\tdenied\t" + input + "\n"
	}
	u := `\` + "u002f"
	if _, _, err := Parse(row("Bash", `"cat @HOME@/x\nls @UNIT@"`), ""); err != nil {
		t.Fatalf("a placeholder in a JSON command was refused: %v", err)
	}
	// Two faults in one object report the same one every run.
	two := row("Write", `{"b":"`+`\`+`u0040alice","a":"\/home\/alice"}`)
	_, _, first := Parse(two, "")
	for i := 0; i < 50 && first != nil; i++ {
		if _, _, err := Parse(two, ""); err == nil || err.Error() != first.Error() {
			t.Fatalf("the same row failed as %v, then as %v", first, err)
		}
	}
	for name, text := range map[string]string{
		"escaped slashes":       row("Bash", `"ls \/home\/alice"`),
		"an escaped key":        row("Write", `{"file_path":"@UNIT@/x","\/home\/alice":"x"}`),
		"unicode slashes":       row("Bash", `"ls `+u+`home`+u+`alice"`),
		"a path after newline":  row("Bash", `"cd x\n/home/alice/bin/run"`),
		"a token after newline": row("Bash", `"echo\nghp_abcdefghijklmnopqrstuvwxyz0123456789"`),
		"an escaped file path":  row("Write", `{"file_path":"\/home\/alice\/x","content":"x"}`),
		"a nested value":        row("Edit", `{"file_path":"@UNIT@/x","edits":[{"old":"`+u+`Users`+u+`bob"}]}`),
	} {
		if _, _, err := Parse(text, ""); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

// REQ-H1.6: a person's login is refused wherever it stands, and only the
// placeholders the corpora substitute pass as @NAME@.
func TestTheRedactionCheckFindsEveryLogin(t *testing.T) {
	for _, ok := range []string{"cat @HOME@/x @SCRATCH@/y @UNIT@/z", "ls @@OUTSIDE@@ @@PLUGIN_ROOT@@ @@WORKTREE@@", "git log HEAD@{1}"} {
		if err := Lint(ok); err != nil {
			t.Errorf("%q refused: %v", ok, err)
		}
	}
	for _, bad := range []string{"gh pr edit 3 --add-reviewer=@alice", "cc:@alice", "a,@alice", "ping @alice@", "cat @HOME@@alice", "(@alice)",
		// Spellings no placeholder has: nothing would expand them.
		"cat @WORKTREE@/x", "ls @OUTSIDE@", "cat @@HOME@@/x"} {
		if err := Lint(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

// REQ-H1.6: text of the form name@host passes only when what follows the @
// looks like a version; anything else may name a login on a machine.
func TestAnAddressFormPassesOnlyWithAVersionAfterTheAt(t *testing.T) {
	for _, ok := range []string{
		"npm i pkg@1.2.3", "run tool@v2", "pull x@latest", "x@2", "x@v1.2", "x@0.0.1",
		"pkg@1.0.0-rc-1", "tool@v1.0.0-alpha-1", "m@v0.0.0-20210101000000-abcdef123456", "x@01.02", "pkg@1.2.3-rc1", "pkg@1.2.3-alpha.b", "pkg@1.2.3+a.bc", "pkg@1.2.3-rc.1", "pkg@1.2.3+build.5", "pkg@1.2.3-beta.2+sha.9", "tool@v2-rc1", "x@1.2.3.4.5", "a@1.0 b@v3, c@latest",
	} {
		if err := Lint(ok); err != nil {
			t.Errorf("%q refused: %v", ok, err)
		}
	}
	for _, bad := range []string{
		"ssh user@host", "scp jd@build-box:/x", "git@forge:x", "x@build", "x@Latest", "x@LATEST", "x@V2", "x@v", "x@vx1",
		"pkg@1.2.3.", "pkg@1.2.", "pkg@1..2", "pkg@1.2.3-", "pkg@1.2.3-rc..1", "x@2-build", "x@1a", "x@1.2a",
		"x@2_box", "jd@1.2.3_box", "x@V1.2", "pkg@1.2.3+", "pkg@1.2.3-rc.", "x@latest.1", "x@latest2", "x@2-rc1", "jd@10.0.0.5-x", "jd@10.0.0.5+x", "jd@999.1.1.1",
		// emailRe judges first a dotted identifier of two letters or more before any +, and refuses it.
		"pkg@1.2.3-alpha.beta", "jd@1.2-x.com",
		"x@v1.2.3.4", "jd@v10.0.0.5", "jd@0127.0.0.1", "x@120.0.6099.109",
		"jd@192.168.1.5", "jd@10.0.0.5", "jd@1.2.3.4", "ok@1.2.3 then jd@box", "a@1.2.3@host",
	} {
		if err := Lint(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

// REQ-H1.6: every recorded refusal in the window is a case or carries its
// stated reason for leaving it out.
func TestCoverageNamesEveryRefusalNeitherCaseNorExclusionHolds(t *testing.T) {
	kb := t.TempDir()
	log := "# format: 1\n" +
		"decisions-209901-1\t2099-01-02T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n" +
		"decisions-209901-2\t2099-01-02T01:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n" +
		"decisions-209901-3\t2099-01-02T02:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n" +
		"decisions-209901-4\t2099-01-02T03:00:00Z\tan answer\tgo\t-\tanswer - -: noted\tnone\t-\n" +
		"decisions-209901-5\t2098-12-01T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n" +
		"decisions-209901-6\tnot-a-time\tpolicy-guard\trefused\n" +
		"decisions-209901-7\t2099-01-01T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: at the start\tnone\t-\n" +
		"decisions-209901-8\t2099-01-08T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: at the end\tnone\t-\n" +
		"decisions-209901-9\tlater\tpolicy-guard\trefused\t-\tdenial - -: a bad time\tnone\t-\n" +
		"bogus-9\t2099-01-02T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: a bad id\tnone\t-\n"
	if err := os.WriteFile(filepath.Join(kb, "decisions-2099-01.log"), []byte(log), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(kb, "undo-2099-01.log"), []byte(strings.ReplaceAll(log, "decisions-", "undo-")), 0o600); err != nil {
		t.Fatal(err)
	}
	since, until := time.Date(2099, 1, 1, 0, 0, 0, 0, time.UTC), time.Date(2099, 1, 8, 0, 0, 0, 0, time.UTC)
	got, err := Refusals(kb, since, until)
	if err != nil {
		t.Fatal(err)
	}
	// The window is [since, until): an entry at its start is in, one at its end out.
	want := []string{"decisions-209901-1", "decisions-209901-2", "decisions-209901-3", "decisions-2099-01.log:7", "decisions-209901-7",
		"decisions-2099-01.log:10", "decisions-2099-01.log:11"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("refusals %v, want %v", got, want)
	}
	head := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	cs, ex, err := Parse(head+"a\tplanwright:decisions-209901-1\toperator\theadless-worker\tBash\tallow\trecorded\tdenied\tls\n",
		"planwright:decisions-209901-2\tthe refusal was right\nother:decisions-209901-3\tanother program's entry\n")
	if err != nil {
		t.Fatal(err)
	}
	un := Uncovered("planwright", got, cs, ex)
	if !reflect.DeepEqual(un, []string{"decisions-209901-3", "decisions-2099-01.log:7", "decisions-209901-7", "decisions-2099-01.log:10", "decisions-2099-01.log:11"}) {
		t.Errorf("uncovered %v", un)
	}
	if _, err := Refusals(filepath.Join(kb, "absent"), since, until); err == nil {
		t.Error("an absent log directory read as empty")
	}
	if _, err := Refusals(t.TempDir(), since, until); err == nil {
		t.Error("a directory holding no decisions log read as one with no refusal")
	}
}

// A directory name is a path, never a pattern, and a segment whose name is not
// a month's is listed quoted, so it can neither hide nor forge a report row.
func TestCoverageReadsTheDirectoryLiterally(t *testing.T) {
	kb := filepath.Join(t.TempDir(), "kb[1]")
	if err := os.Mkdir(kb, 0o700); err != nil {
		t.Fatal(err)
	}
	log := "decisions-209901-1\t2099-01-02T00:00:00Z\tpolicy-guard\trefused\t-\tdenial - -: noted\tnone\t-\n"
	for name, body := range map[string]string{"decisions-2099-01.log": log, "decisions-x\ny.log": log} {
		if err := os.WriteFile(filepath.Join(kb, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := Refusals(kb, time.Date(2099, 1, 1, 0, 0, 0, 0, time.UTC), time.Date(2099, 1, 8, 0, 0, 0, 0, time.UTC))
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"decisions-209901-1", `"decisions-x\ny.log"`}; !reflect.DeepEqual(got, want) {
		t.Errorf("refusals %q, want %q", got, want)
	}
}
