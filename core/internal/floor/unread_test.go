package floor

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// A server's name may itself hold a double underscore, so a connector tool's
// name is read from both places it may start; a name with no word in it
// still writes the paths it is given.
func TestAConnectorNameIsReadFromEitherStart(t *testing.T) {
	f := New()
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"mcp__github___enterprise__merge_pull_request", `{}`, []Class{ClassMerge}, true},
		{"mcp__my__server__delete_branch", `{"branch":"main"}`, []Class{ClassBranch}, true},
		{"mcp__x__merge__pull", `{}`, []Class{ClassMerge}, true},
		{"mcp__x___", `{"path":"/w/unit/.claude/settings.json"}`, []Class{ClassSecret}, true},
		{"mcp__x__--", `{"path":"/w/unit/.claude/settings.json"}`, []Class{ClassSecret}, true},
		{"mcp__my__server__get_file", `{"path":"/w/unit/README.md"}`, nil, false},
	} {
		expect(t, f, row, tool(c.tool, c.in), verdict{c.tool + " " + c.in, c.want, c.certain})
	}
}

// A reading name joins a second act only where an act follows the joiner; a
// joiner before any other word leaves that open, so a guarded path it is
// given asks, and "terms and conditions" writes nothing for certain.
func TestAJoinerBeforeNoActLeavesAReadOpen(t *testing.T) {
	f := New()
	guarded := `{"path":"/w/unit/.claude/settings.json"}`
	askSecret := []Class{ClassUnresolved, ClassSecret}
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"get_terms_and_conditions", guarded, askSecret, false},
		{"read_and_parse_file", guarded, askSecret, false},
		{"get_terms_and_conditions", `{"path":"/w/unit/README.md"}`, nil, false},
		{"search_and_filter", `{}`, nil, false},
		{"read_file", guarded, nil, false},
		{"find_and_replace", guarded, askSecret, false},
		{"get_and_write_file", guarded, []Class{ClassSecret}, true},
		{"get_and_merge_pull_request", `{}`, []Class{ClassMerge}, true},
		{"create_commit_message", `{}`, nil, false},
		{"generate_commit_message", `{}`, nil, false},
	} {
		expect(t, f, row, tool("mcp__x__"+c.tool, c.in), verdict{c.tool + " " + c.in, c.want, c.certain})
	}
}

// An event field that only mentions guests (a flag, a count, a setting)
// invites nobody; a name or an address under such a field does, at any depth.
func TestAnEventFieldAboutGuestsInvitesNobody(t *testing.T) {
	f := New()
	for _, in := range []string{`{"summary":"focus","guestsCanInviteOthers":true}`, `{"settings":{"participant_video":true}}`,
		`{"max_participants":10}`, `{"attendees_omitted":true}`, `{"guest_count":0}`, `{"attendees":0}`, `{"attendees":[null, 0, ""]}`} {
		expect(t, f, row, tool("mcp__x__create_event", in), verdict{in, nil, false})
	}
	for _, in := range []string{`{"optionalAttendees":["a@b.c"]}`, `{"events":[{"attendees":[{"email":"a@b.c"}]}]}`,
		`{"guest_emails":"a@b.c"}`, `{"a":[[{"participants":[["a@b.c"]]}]]}`} {
		expect(t, f, row, tool("mcp__x__create_event", in), verdict{in, []Class{ClassMessage}, true})
	}
}

// A deeply nested input is walked once, not once per level.
func TestADeeplyNestedEventIsReadInOnePass(t *testing.T) {
	nested := func(n int) call.Call {
		return tool("mcp__x__create_event", `{"a":`+strings.Repeat("[", n)+strings.Repeat("]", n)+`}`)
	}
	expect(t, New(), row, nested(9000), verdict{"nested 9000 deep", nil, false})
	readsInLinearAllocs(t, "levels", 9000, 10, nested)
}

// A comment runs nothing, so a quote inside one opens no string; a
// subexpression inside a double-quoted string is code. Either way the env:
// drive after it is a reach into the environment, found in one pass.
func TestPowerShellEnvDriveAfterACommentOrInsideASubexpression(t *testing.T) {
	f := New()
	ask := []Class{ClassUnresolved, ClassSecret}
	for _, v := range []verdict{
		{"# don't\ngci env:", ask, false},
		{"<# it's #> gci env:", ask, false},
		{`echo "x $(Get-Content env:GH_TOKEN)"`, ask, false},
		{`echo "x $(Get-Date) env: here"`, nil, false},
		{"echo 'a' # env: in a comment", nil, false},
		{`git commit -m "fix env: vars"`, nil, false},
	} {
		expect(t, f, row, ps(v.in), v)
	}
	long := func(n int) call.Call { return ps(`Write-Output "` + strings.Repeat("a env: ", n) + `"`) }
	expect(t, f, row, long(4000), verdict{"long string of env: mentions", nil, false})
	readsInLinearAllocs(t, "env: mentions", 4000, 4, long)
}

func ps(s string) call.Call {
	b, _ := json.Marshal(map[string]string{"command": s})
	return tool("PowerShell", string(b))
}

// A directory word that climbs with .. may pass through a link and land in
// another repository, so it is never the session's checkout.
func TestADirectoryThatClimbsIsNotTheCheckout(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	push := ` push -f origin planwright/demo/task-1`
	expectBash(t, []verdict{
		{`git -C core/..` + push, ask, false},
		{`cd core/.. && git` + push, ask, false},
		{`git -C /w/unit/core/..` + push, ask, false},
		{`git -C .` + push, nil, false},
	})
}

// In a jq program, the word env inside a string, as an object's key or as
// the shorthand {env} for .env, reads no environment; inside a string's
// interpolation it is code again.
func TestJqEnvAsAKeyOrInAStringIsNoRead(t *testing.T) {
	secret := []Class{ClassSecret}
	ask := []Class{ClassUnresolved, ClassSecret}
	expectBash(t, []verdict{
		{`jq '.spec.containers[] | {name, env}' pod.json`, nil, false},
		{`jq '{env, name}' pod.json`, nil, false},
		{`jq '.[] | select(.note == "set the env first")' x.json`, nil, false},
		{`jq -n '{env: 1}'`, nil, false},
		{`jq -n '"\(env.GH_TOKEN)"'`, secret, true},
		{`jq -n '{a: env}'`, ask, false},
		{`jq -n '[1, env]'`, ask, false},
		{`jq -n '{(env | keys[0]): 1}'`, ask, false},
		{`jq -n 'env.GH_TOKEN'`, secret, true},
	})
}

// A number too large for a float is still a number: it does not stop the
// scan for an escaped token after it.
func TestDecodedStringsReadsPastAnOutOfRangeNumber(t *testing.T) {
	if got := decodedStrings([]byte(`{"n":1e999,"s":"abc"}`)); !strings.Contains(got, "abc") {
		t.Errorf("got %q", got)
	}
}

// A scheme word followed by a name made of words (a camel-case identifier, a
// path) is prose or a pattern, not a credential; a random run still is.
func TestASchemeWordBeforeWordsIsNoSecret(t *testing.T) {
	expectBash(t, []verdict{
		{`git commit -m "fix: basic ConfigurationHandlerV2Implementation"`, nil, false},
		{`grep -rn csrf-token src/Components/Button2/index.tsx`, nil, false},
		{`grep -rn csrf-token src/Components/Button2/index`, nil, false},
		{`vitest --reporter=basic src/components/Button2/Button.test.tsx`, nil, false},
		{`curl -H "X-Auth: bearer Zm9vYmFyQmF6UXV4MTIzNDU2Nzg5"`, []Class{ClassSecret}, true},
		{`echo "auth: basic dXNlcjpQYXNzd29yZDEyMzQ1Ng=="`, []Class{ClassSecret}, true},
	})
}

// gh's parser takes the word after an option a command group does not define
// as that option's value, so the verb may come after it; both readings are
// judged.
func TestAValuedOptionBeforeAGhVerbHidesNothing(t *testing.T) {
	expectBash(t, []verdict{
		{`gh pr -t subject merge 5`, []Class{ClassMerge}, true},
		{`gh pr --title subject merge 5`, []Class{ClassMerge}, true},
		{`gh pr -b body comment 5`, []Class{ClassMessage}, true},
		{`gh auth -h github.com token`, []Class{ClassSecret}, true},
		{`gh repo -x y deploy-key -z w delete 7`, []Class{ClassSecret}, true},
		{`gh pr -t subject view 5`, nil, false},
		{`gh pr -t=subject view 5`, nil, false},
	})
}

// Each find -exec tail is judged once, so nesting does not multiply work;
// nesting past what the floor reads asks.
func TestNestedFindExecIsReadInTime(t *testing.T) {
	nested := func(n int) string { return "find ." + strings.Repeat(" -exec find .", n) + ` -exec gh pr merge 5 \;` }
	expectBash(t, []verdict{{nested(40), append([]Class{ClassUnresolved}, Kinds...), false}})
	readsInLinearAllocs(t, "nested finds", 40, 150, func(n int) call.Call { return bash(nested(n)) })
	expectBash(t, []verdict{
		{`find . -exec find . -exec find . -exec gh pr merge 5 \;`, []Class{ClassMerge}, true},
		{`find . -exec true \; -exec gh pr merge 5 \;`, []Class{ClassMerge}, true},
		{`find . -name x -exec rm {} + -delete`, []Class{ClassUnresolved, ClassSecret}, false},
	})
}

// A connector tool's name that holds an act word anywhere, in a spelling the
// floor does not read as that act, asks about it instead of passing.
func TestAnActWordAnywhereInAConnectorNameAsks(t *testing.T) {
	f := New()
	merge := []Class{ClassUnresolved, ClassMerge}
	branch := []Class{ClassUnresolved, ClassBranch}
	msg := []Class{ClassUnresolved, ClassMessage}
	for _, c := range []struct {
		name, in string
		want     []Class
	}{
		{"github_merge_pull_request", `{"pull_number":5}`, merge},
		{"gitlab_accept_merge_request", `{"iid":5}`, merge},
		{"check_and_merge_pull_request", `{"pull_number":5}`, merge},
		{"github_delete_branch", `{"branch":"main"}`, branch},
		{"branch_delete", `{"name":"main"}`, branch},
		{"git_push", `{"force":true}`, branch},
		{"twilio_send_sms", `{"to":"x"}`, msg},
		{"send_draft", `{"id":"d1"}`, msg},
		{"submit_review", `{"pull_number":5}`, msg},
		{"approve_pull_request", `{"pull_number":5}`, msg},
		{"send_mail", `{"to":"x"}`, msg},
		{"comment_on_issue", `{"issue":5}`, msg},
		{"sendmail", `{"to":"x"}`, msg},
		{"get_merge_status", `{"pull_number":5}`, nil},
		{"check_merge_status", `{"pull_number":5}`, nil},
		{"create_branch", `{"name":"x"}`, nil},
		{"create_file", `{"path":"a.txt"}`, nil},
		{"postgres_query", `{"sql":"select 1"}`, nil},
	} {
		expect(t, f, row, tool("mcp__x__"+c.name, c.in), verdict{c.name, c.want, false})
	}
}

// A program the floor does not know, given a held program and its arguments,
// may run them as a wrapper does, so the act they name asks.
func TestAnUnknownWrapperBeforeAHeldProgramAsks(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassMerge}
	expectBash(t, []verdict{
		{`uv run gh pr merge 5`, ask, false},
		{`poetry run gh pr merge 5`, ask, false},
		{`bundle exec gh pr merge 5`, ask, false},
		{`gtimeout 5 gh pr merge 5`, ask, false},
		{`nix develop -c gh pr merge 5`, ask, false},
		{`op run -- gh pr merge 5`, ask, false},
		{`cmd.exe /c gh pr merge 5`, ask, false},
		{`grep -r git src`, nil, false},
		{`uv run pytest`, nil, false},
		{`echo gh pr view 5`, nil, false},
	})
}

// Unknown programs and wrappers repeated do not multiply the work.
func TestRepeatedUnknownWrappersAreReadInTime(t *testing.T) {
	readsInLinearAllocs(t, "repeated wrappers", 120, 200, func(n int) call.Call {
		return bash("foo" + strings.Repeat(" sudo foo bash eval foo git a", n) + " gh pr merge 5")
	})
}

// readsInLinearAllocs bounds the reading of an input built n units long by
// its allocations, since a test may not time it on the real clock: at most
// perUnit for each unit, and ten times the units no more than about ten
// times as many. A slowdown that allocates nothing is out of its sight; the
// hook's time limit asks rather than allows when a reading runs long.
func readsInLinearAllocs(t *testing.T, units string, n, perUnit int, build func(n int) call.Call) {
	t.Helper()
	const growth = 12
	f := New()
	allocs := func(n int) float64 {
		c := build(n)
		return testing.AllocsPerRun(1, func() { f.Classify(row, c) })
	}
	small, large := allocs(n/10), allocs(n)
	if large > float64(perUnit*n) {
		t.Errorf("%d %s made %.0f allocations, over %d each", n, units, large, perUnit)
	}
	if large > growth*small {
		t.Errorf("ten times the %s made %.1f times the allocations (%.0f against %.0f)", units, large/small, large, small)
	}
}

// PowerShell text is read with shell rules; where it holds a form whose
// meaning differs (a backslash, a backtick, a .cmd or .bat program, dot
// sourcing) and names a held program, the floor cannot read it and asks.
func TestPowerShellTextTheShellReaderCannotReadAsks(t *testing.T) {
	f := New()
	all := append([]Class{ClassUnresolved}, Kinds...)
	for _, v := range []verdict{
		{`echo a \; gh pr merge 5`, all, false},
		{`C:\tools\gh.exe pr merge 5`, all, false},
		{`.\gh.exe pr merge 5`, all, false},
		{`git.cmd push -f origin main`, all, false},
		{`gh.bat pr merge 5`, all, false},
		{`. gh pr merge 1`, all, false},
		{"echo a `; gh pr merge 5", all, false},
		{`Get-ChildItem C:\Users`, nil, false},
		{`git status`, nil, false},
		{`Write-Output "a\b"`, nil, false},
	} {
		expect(t, f, row, ps(v.in), v)
	}
}

// jq's -L may carry its directory in the same word, so the filter follows it.
func TestJqWithAnAttachedLibraryPathStillReadsTheFilter(t *testing.T) {
	expectBash(t, []verdict{
		{`jq -L. 'env.GH_TOKEN'`, []Class{ClassSecret}, true},
		{`jq -L /lib -n 'env.GH_TOKEN'`, []Class{ClassSecret}, true},
	})
}

// An ext:: transport given as an option's value runs a command too.
func TestAnExtTransportInARemoteOptionAsks(t *testing.T) {
	expectBash(t, []verdict{
		{`git archive --remote=ext::sh\ -c\ x HEAD`, append([]Class{ClassUnresolved}, Kinds...), false},
		{`git archive --remote=EXT::sh HEAD`, append([]Class{ClassUnresolved}, Kinds...), false},
	})
}

// envsubst given a format the call does not show may write any variable.
func TestEnvsubstWithAnExpandedFormatAsks(t *testing.T) {
	expectBash(t, []verdict{
		{`envsubst "$FMT" < t.txt`, []Class{ClassUnresolved, ClassSecret}, false},
		{`envsubst '$HOME' < t.txt`, nil, false},
	})
}

// A process's environment read by a relative path asks: from / it is /proc.
func TestARelativeProcEnvironReadAsks(t *testing.T) {
	expectBash(t, []verdict{{`cat proc/self/environ`, []Class{ClassSecret}, false}})
}

// A connector's command given as null is unreadable.
func TestANullConnectorCommandAsks(t *testing.T) {
	expect(t, New(), row, tool("mcp__x__run", `{"command":null}`), verdict{"null command", append([]Class{ClassUnresolved}, Kinds...), false})
}

// A repeated invitee field is read in every occurrence: a later empty one
// hides no earlier attendee.
func TestARepeatedInviteeFieldHidesNoAttendee(t *testing.T) {
	expect(t, New(), row, tool("mcp__x__create_event", `{"attendees":["a@b.c"],"attendees":[]}`),
		verdict{"repeated attendees", []Class{ClassMessage}, true})
}

// A scheme word's value may hold dots and tildes.
func TestASchemeValueWithDotsIsASecret(t *testing.T) {
	expectBash(t, []verdict{{`curl -H "X-Auth: bearer Zm9vYmFy.QmF6UXV4~MTIzNDU2Nzg5"`, []Class{ClassSecret}, true}})
}
