package wfstep

import (
	"fmt"
	"strings"
	"testing"
)

// workflow wraps step items, written at the steps list's indent, into a job.
func workflow(steps ...string) []byte {
	var b strings.Builder
	b.WriteString("name: ci\n\"on\": [pull_request]\njobs:\n  lint:\n    runs-on: ubuntu-latest\n    steps:\n")
	for _, s := range steps {
		for _, line := range strings.Split(strings.TrimSuffix(s, "\n"), "\n") {
			if line == "" {
				b.WriteString("\n")
				continue
			}
			b.WriteString("      " + line + "\n")
		}
	}
	return []byte(b.String())
}

func judged(t *testing.T, step string) []Finding {
	t.Helper()
	got, err := Check(workflow(step), nil)
	if err != nil {
		t.Fatalf("%q: %v", step, err)
	}
	return got
}

// REQ-A1.9: a step whose command block holds each of if, case, for and while
// fails, as do until and select, the same logic by other names.
func TestEachLogicKeywordFails(t *testing.T) {
	for kw, step := range map[string]string{
		"if":     "- run: |\n    if [ -n \"$X\" ]; then scripts/a.sh; fi\n",
		"case":   "- run: |\n    case $X in a) scripts/a.sh ;; esac\n",
		"for":    "- run: |\n    for f in a b; do scripts/a.sh \"$f\"; done\n",
		"while":  "- run: |\n    while scripts/a.sh; do scripts/b.sh; done\n",
		"until":  "- run: |\n    until scripts/a.sh; do scripts/b.sh; done\n",
		"select": "- run: |\n    select x in a; do scripts/a.sh; done\n",
	} {
		got := judged(t, step)
		if len(got) == 0 || !strings.Contains(got[0].What, "holds a "+kw) && !strings.Contains(got[0].What, "holds an "+kw) {
			t.Errorf("%s: %v", kw, got)
		}
	}
}

// REQ-A1.9: a step calling a script under scripts/ passes, by any of the
// spellings the workflows use.
func TestAStepCallingAScriptPasses(t *testing.T) {
	for _, step := range []string{
		"- run: scripts/check.sh --strict\n",
		"- name: smoke\n  run: /bin/sh scripts/install-smoke.sh\n",
		"- run: bash ./scripts/a.sh \"origin/${BASE_REF}..HEAD\"\n",
		"- env:\n    X: ${{ github.head_ref }}\n  run: |\n    scripts/a.sh \"${{ github.base_ref }}\"\n    FOO=1 scripts/b.sh >\"$RUNNER_TEMP/out\"\n",
		"- run: 'scripts/a.sh ''quoted'''\n",
		"- run: \"scripts/a.sh \\\"quoted\\\"\"\n",
		"- run: scripts/a.sh # a comment\n",
		"- run: |-\n    # why it runs\n    scripts/a.sh && scripts/b.sh\n",
		"- uses: actions/checkout@v6\n  with:\n    fetch-depth: 0\n",
		"- shell: bash\n  run: scripts/a.sh\n",
		"- run: >-\n    /bin/bash scripts/a.sh --pr \"$PR\"\n    --deadline-seconds 2100\n",
		"- if: github.event_name == 'push'\n  run: scripts/a.sh\n",
		"- run: scripts/a.sh --for while if case 'until'\n",
		"- shell: bash {0}\n  run: scripts/a.sh\n",
		"- shell: bash --noprofile --norc -eo pipefail {0}\n  run: scripts/a.sh\n",
		"- shell: sh -e {0}\n  run: sh scripts/a.sh\n",
		// Grouping, negating, backgrounding and redirecting are joins too.
		"- run: ( scripts/a.sh )\n",
		"- run: \"{ scripts/b.sh; } >out 2>&1\"\n",
		"- run: \"! scripts/c.sh\"\n",
		"- run: scripts/d.sh &\n",
		"- run: |\n    scripts/e.sh \"$(scripts/f.sh)\" <<EOF\n    text\n    EOF\n",
		// A quoted path holding no expansion names the same script.
		"- run: \"\\\"scripts/a.sh\\\" --x\"\n",
		"- run: \"'./scripts/a.sh'\"\n",
		"- run: bash \"scripts/a.sh\"\n",
	} {
		if got := judged(t, step); len(got) > 0 {
			t.Errorf("%q: %v", step, got)
		}
	}
}

// REQ-A1.9: a step calling anything but a script under scripts/ fails.
func TestAStepCallingAnythingElseFails(t *testing.T) {
	for _, step := range []string{
		"- run: mise run check:non-test\n",
		"- run: echo \"version=1\" >>\"$GITHUB_OUTPUT\"\n",
		"- run: scripts/a.sh || true\n",
		"- run: scripts/a.sh | tee out\n",
		"- run: scripts/a.sh \"$(date)\"\n",
		"- run: ${{ matrix.command }}\n",
		"- run: \"$SCRIPT\"\n",
		"- run: ../scripts/a.sh\n",
		"- run: scripts/../bin/a\n",
		"- run: /bin/sh -c 'scripts/a.sh'\n",
		"- run: export X=1\n",
		"- run: '[[ -n $X ]]'\n",
		"- run: \"\"\n",
		"- shell: pwsh\n  run: scripts/a.ps1\n",
		"- run: >\n    scripts/a.sh\n      echo indented\n",
		"- run: >\n    scripts/a.sh\n    \techo tabbed\n",
		"- run: scripts/a.sh &&\n",
		"- run: X=1\n",
		"- shell: bash -c \"if true; then :; fi; . {0}\" {0}\n  run: scripts/a.sh\n",
		"- shell: bash --rcfile /tmp/x -i {0}\n  run: scripts/a.sh\n",
		"- shell: bash -e\n  run: scripts/a.sh\n",
		"- shell: bash --posix {0}\n  run: scripts/a.sh\n",
		"- shell: bash - {0}\n  run: scripts/a.sh\n",
		// GitHub expands an expression into the text before the shell reads it.
		"- run: scripts/${{ github.head_ref }}\n",
		"- run: scripts/a${{ inputs.x }}.sh\n",
		"- run: bash scripts/${{ inputs.x }}\n",
		"- run: \"\\\"scripts/${{ inputs.x }}\\\"\"\n",
		"- run: \"\\\"scripts/$X.sh\\\"\"\n",
		"- run: $'scripts/a.sh'\n",
	} {
		if got := judged(t, step); len(got) == 0 {
			t.Errorf("%q passed", step)
		}
	}
}

// A finding names the construct a step holds in plain words.
func TestAFindingNamesTheConstruct(t *testing.T) {
	for step, want := range map[string]string{
		"- run: export X=1\n":              "holds the export builtin, not a script call",
		"- run: '[[ -n $X ]]'\n":           "holds a [[ ]] test, not a script call",
		"- run: '((X++))'\n":               "holds a (( )) expression, not a script call",
		"- run: time scripts/a.sh\n":       "holds a time, not a script call",
		"- run: coproc scripts/a.sh\n":     "holds a coproc, not a script call",
		"- run: 'f() { scripts/a.sh; }'\n": "holds a function definition, not a script call",
		"- run: let x=1\n":                 "holds a let, not a script call",
		"- run: scripts/${{ inputs.x }}\n": "calls a ${{ }} expression, not a script under scripts/",
		"- run: \"'echo' x\"\n":            "calls \"echo\", not a script under scripts/",
	} {
		if got := judged(t, step); len(got) != 1 || !strings.Contains(got[0].What, want) {
			t.Errorf("%q: %v, want %q", step, got, want)
		}
	}
}

// REQ-A1.9: only steps the change touches are judged: an untouched step
// holding logic is left alone, an edited one is judged, and a file the change
// leaves as it was is not read.
func TestOnlyTouchedStepsAreJudged(t *testing.T) {
	logic := "- name: old\n  run: |\n    if true; then echo; fi\n"
	added := "- run: scripts/new.sh\n"
	base := workflow(logic)
	if got, err := Check(workflow(logic, added), base); err != nil || len(got) > 0 {
		t.Errorf("an untouched step was judged: %v %v", got, err)
	}
	if got, err := Check(workflow(added, logic), base); err != nil || len(got) > 0 {
		t.Errorf("a moved step was judged: %v %v", got, err)
	}
	renamed := strings.Replace(logic, "name: old", "name: renamed", 1)
	got, err := Check(workflow(renamed, added), base)
	if err != nil || len(got) != 1 || got[0].Line != 7 {
		t.Errorf("an edited step: %v %v", got, err)
	}
	if got, err := Check(workflow(logic, logic), base); err != nil || len(got) != 1 {
		t.Errorf("a copy of an untouched step: %v %v", got, err)
	}
	if got, err := Check(base, base); err != nil || len(got) > 0 {
		t.Errorf("an unchanged file: %v %v", got, err)
	}
	if got, err := Check(append([]byte("\t"), base...), append([]byte("\t"), base...)); err != nil || len(got) > 0 {
		t.Errorf("an unchanged file was read: %v %v", got, err)
	}
	if got, err := Check(workflow(logic), nil); err != nil || len(got) != 1 {
		t.Errorf("a new file: %v %v", got, err)
	}
}

// A finding names the step's line, and a block scalar holding text that
// looks like YAML is read as the step's command, not as more steps.
func TestStepsAreFoundWhereTheyAre(t *testing.T) {
	src := workflow(
		"- uses: actions/checkout@v6\n",
		"",
		"# a comment between steps",
		"- name: inline yaml\n  run: |\n    cat <<EOF\n    steps:\n      - run: if\n    EOF\n",
	)
	steps, err := Steps(src)
	if err != nil {
		t.Fatal(err)
	}
	if len(steps) != 2 || steps[0].Line != 7 || steps[1].Line != 10 || steps[0].HasRun || !steps[1].HasRun {
		t.Fatalf("steps %+v", steps)
	}
	if want := "cat <<EOF\nsteps:\n  - run: if\nEOF\n"; steps[1].Run != want {
		t.Errorf("run %q, want %q", steps[1].Run, want)
	}
}

// A default shell a workflow or job sets runs every step that names none, so
// one the check does not read fails the file, and bash or sh passes.
func TestADefaultShellIsJudged(t *testing.T) {
	const steps = "    steps:\n      - run: scripts/a.sh\n"
	for _, src := range []string{
		"defaults:\n  run:\n    shell: pwsh\njobs:\n  a:\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell: cmd # a comment\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell: \"${{ matrix.shell }}\"\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell: bash -c 'x' {0}\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell: |\n          pwsh\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell:\n          pwsh\n" + steps,
	} {
		if _, err := Steps([]byte(src)); err == nil {
			t.Errorf("%q passed", src)
		}
	}
	for _, src := range []string{
		"defaults:\n  run:\n    shell: bash # a comment\njobs:\n  a:\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        shell: 'sh -e {0}'\n" + steps,
		// An action input named shell is a mapping, not a shell.
		"inputs:\n  shell:\n    description: x\nruns:\n  using: composite\n" + steps,
		// So is one named working-directory, and a reusable workflow's input
		// of that name sets no default for this file's steps.
		"inputs:\n  working-directory:\n    description: x\nruns:\n  using: composite\n" + steps,
		"jobs:\n  b:\n    uses: ./.github/workflows/x.yml\n    with:\n      working-directory: other\n  a:\n" + steps,
	} {
		if _, err := Steps([]byte(src)); err != nil {
			t.Errorf("%q: %v", src, err)
		}
	}
}

// What a step hands its script is judged too: an argument naming a shell or
// -c, an env setting a variable bash reads as code or options, and a
// working-directory, which moves where scripts/ resolves.
func TestWhatAStepHandsItsScriptIsJudged(t *testing.T) {
	for step, want := range map[string]string{
		"- run: scripts/bounded-run.sh 300 bash -c 'if true; then :; fi'\n": "passes \"bash\" to its script",
		"- run: scripts/a.sh -c x\n":                                        "passes \"-c\" to its script",
		"- run: sh scripts/a.sh /bin/sh x\n":                                "passes \"/bin/sh\" to its script",
		"- env:\n    BASH_ENV: ./x\n  run: scripts/a.sh\n":                  "sets BASH_ENV",
		"- env:\n    ENV: ./x\n  run: scripts/a.sh\n":                       "sets ENV",
		"- env:\n    BASH_FUNC_f%%: x\n  run: scripts/a.sh\n":               "sets BASH_FUNC_f%%",
		"- env:\n    SHELLOPTS: xtrace\n  run: scripts/a.sh\n":              "sets SHELLOPTS",
		"- env:\n    BASHOPTS: x\n  run: scripts/a.sh\n":                    "sets BASHOPTS",
		"- env:\n    PS4: x\n  run: scripts/a.sh\n":                         "sets PS4",
		"- env: ${{ fromJSON(inputs.env) }}\n  run: scripts/a.sh\n":         "an env not written as a mapping",
		"- working-directory: other\n  run: scripts/a.sh\n":                 "sets working-directory",
		"- uses: ./.github/actions/x\n  env:\n    BASH_ENV: ./x\n":          "sets BASH_ENV",
	} {
		if got := judged(t, step); len(got) != 1 || !strings.Contains(got[0].What, want) {
			t.Errorf("%q: %v, want %q", step, got, want)
		}
	}
	for _, step := range []string{
		"- env:\n    PIN: x\n    # BASH_ENV: no\n  run: scripts/a.sh \"$PIN\" --check\n",
		"- run: scripts/a.sh --shell-name bashful \"$SHELL\"\n",
	} {
		if got := judged(t, step); len(got) > 0 {
			t.Errorf("%q: %v", step, got)
		}
	}
	const steps = "    steps:\n      - run: scripts/a.sh\n"
	for _, src := range []string{
		"env:\n  BASH_ENV: ./x\njobs:\n  a:\n" + steps,
		"jobs:\n  a:\n    env:\n      SHELLOPTS: xtrace\n" + steps,
		"jobs:\n  a:\n    defaults:\n      run:\n        working-directory: other\n" + steps,
		"defaults:\n  run:\n    working-directory: other\njobs:\n  a:\n" + steps,
	} {
		if _, err := Steps([]byte(src)); err == nil {
			t.Errorf("%q passed", src)
		}
	}
}

// A workflow the parser does not model fails rather than passing unread.
func TestAnUnmodeledWorkflowFails(t *testing.T) {
	// A job indented under a root one column in, so a line at column zero
	// sits outside it.
	const hidden = " jobs:\n  a:\n   steps:\n    - run: if true; then :; fi\n"
	for name, src := range map[string]string{
		"flow steps":           "jobs:\n  a:\n    steps: [{run: scripts/a.sh}]\n",
		"empty steps":          "jobs:\n  a:\n    steps:\n    runs-on: x\n",
		"an alias":             "jobs:\n  a:\n    steps:\n      - run: *cmd\n",
		"bad dedent":           "jobs:\n  a:\n    steps:\n      - run: |\n          scripts/a.sh\n        scripts/b.sh\n",
		"indent digit":         "jobs:\n  a:\n    steps:\n      - run: |2\n          scripts/a.sh\n",
		"a flow job":           "jobs:\n  a: {runs-on: x, steps: [{run: \"if true; then echo; fi\"}]}\n",
		"a flow job, quoted":   "jobs:\n  a: {runs-on: x, \"steps\": [{run: \"if true; then echo; fi\"}]}\n",
		"an explicit key":      "jobs:\n  a:\n    ? steps\n    : - run: if true; then echo; fi\n",
		"a merge key":          "jobs:\n  a:\n    steps:\n      - <<: *base\n",
		"a run key by case":    "jobs:\n  a:\n    steps:\n      - Run: if true; then echo; fi\n",
		"a shell key by case":  "jobs:\n  a:\n    steps:\n      - SHELL: python\n        run: scripts/a.sh\n",
		"a steps key by case":  "jobs:\n  a:\n    Steps:\n      - run: if true; then :; fi\n",
		"a lone CR":            "jobs:\n  a:\n    runs-on: x\r    steps:\n      - run: if true; then :; fi\n",
		"CR line ends":         "jobs:\r  a:\r    steps:\r      - run: if true; then :; fi\r",
		"a next line":          "jobs:\n  a:\n    runs-on: x\u0085    steps:\n      - run: if true; then :; fi\n",
		"a line separator":     "jobs:\n  a:\n    runs-on: x\u2028    steps:\n      - run: if true; then :; fi\n",
		"an escaped key":       "jobs:\n  a:\n    \"st\\x65ps\":\n      - run: if true; then :; fi\n",
		"an escaped run key":   "jobs:\n  a:\n    steps:\n      - \"r\\u0075n\": if true; then :; fi\n",
		"an anchored key":      "jobs:\n  a:\n    &s steps:\n      - run: if true; then :; fi\n",
		"a tagged key":         "jobs:\n  a:\n    !!str steps:\n      - run: if true; then :; fi\n",
		"a flow job, explicit": "jobs:\n  a: { runs-on: x, ? steps : [ { run: \"if true; then :; fi\" } ] }\n",
		"a flow job, escaped":  "jobs:\n  a: { runs-on: x, \"st\\x65ps\": [ { run: \"if true; then :; fi\" } ] }\n",
		"an open quote":        "jobs:\n  a:\n    name: \"x\n y: |\n    \"\n    steps:\n      - run: if true; then :; fi\n",
		"an open quote, step":  "jobs:\n  a:\n    steps:\n      - name: \"x\n y: |\n        \"\n        run: if true; then :; fi\n",
		// A quoted string may run on at any indent, so a line of it that
		// reads as a block header would hide every step after it.
		"an open quote in a flow list": " on:\n  push:\n   branches: [\"x\n|\n \", main]\n" + hidden,
		"an open flow list":            " on:\n  push:\n   branches: [main,\n \"x\n|\n \"]\n" + hidden,
		"an open quote, tagged":        " name: !!str \"x\n|\n \"\n" + hidden,
		"an open quote, anchored":      " name: &n 'x\n|\n '\n" + hidden,
		"an open flow list, tagged":    " on:\n  push:\n   branches: !!seq ['x\n|\n ', main]\n" + hidden,
		"an open quote under its key":  " name:\n  \"x\n|\n \"\n" + hidden,
		"an open flow list as an item": " on:\n  push:\n   branches:\n    - [\"x\n|\n \"]\n" + hidden,
		// A line the reader takes for the end of a steps list while YAML
		// reads on leaves the steps after it unread.
		"a comment in a flow list": "jobs:\n  a:\n    steps:\n      - env: [a, # ]\n      b]\n      - run: if true; then :; fi\n",
		"a tab after a dash":       "jobs:\n  a:\n    steps:\n      - run: scripts/a.sh\n      -\trun: if true; then :; fi\n      - run: if true; then :; fi\n",
		// An explicit key or its value, in a list item or under a key, where
		// a quote left open behind the indicator went unseen.
		"an explicit key in an item":  "jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - ? k\n            : \"\nx: |\n \"\n    steps:\n      - run: if true; then :; fi\n",
		"an explicit value":           "jobs:\n  a:\n    name:\n      : \"\nx: |\n \"\n    steps:\n      - run: if true; then :; fi\n",
		"an explicit key left open":   "jobs:\n  a:\n    name:\n      ? \"\nx: |\n \"\n    steps:\n      - run: if true; then :; fi\n",
		"an explicit key, tabbed":     "jobs:\n  a:\n    ?\tsteps\n    :\n      - run: if true; then :; fi\n",
		"an explicit key alone":       "jobs:\n  a:\n    ?\n      - run: if true; then :; fi\n",
		"an explicit key and a tab":   "jobs:\n  a:\n    ?\tsteps\n      - run: if true; then :; fi\n",
		"an explicit value and a tab": "jobs:\n  a:\n    name:\n      :\t\"\nx: |\n \"\n    steps:\n      - run: if true; then :; fi\n",
	} {
		got, err := Check([]byte(src), nil)
		if err == nil && len(got) == 0 {
			t.Errorf("%s: passed", name)
		}
	}
}

// A quote or flow list left open at its line's end runs on over lines that
// may read as a block header, hiding every step after them. However it is
// left open, and wherever two YAML readers could disagree that it is, the
// file fails.
func TestAValueLeftOpenFails(t *testing.T) {
	const hidden = "\n|\n jobs:\n  a:\n   steps:\n    - run: if true; then :; fi\n"
	for _, v := range []string{
		`"a\"`, `'a''`, `"a"" "`, `&n    "x`, "&n\t\"x", `!!str &n 'x`,
		`[main,`, `[[main],`, `[[a]`, "!!seq\t[a,",
		`[a, "x]`, `[a, 'x]`, "[a,\t\"x]", `['a''b]`, `["a\"]`, `["a\\\"]`, `["a]", "x`, `[[a], "x`,
		// A comment ends the line with the list still open, whatever
		// brackets the comment holds.
		`[a, # ]`, `[a, #]`, `[a # , b]`, `["a" # ]`, `["a"#]`, `[#a]`, `[[a]#]`,
		// A quote after a space or colon inside an entry opens a quoted
		// text for some readers and is a plain character for others.
		`[a: "b, c]`, `[a "b #", c]`, `["a":"b, c]`, `[a: 'b, c]`, `[[a]'b']`, `["a" 'b']`, "[a\t\"b, c]",
	} {
		got, err := Check([]byte(" name: "+v+hidden), nil)
		if err == nil && len(got) == 0 {
			t.Errorf("%s: passed", v)
		}
	}
	// The rows above prove nothing unless a value closed on its line leaves
	// the step hidden.
	if got, err := Check([]byte(" name: [a]"+hidden), nil); err != nil || len(got) != 0 {
		t.Fatalf("the closed control no longer hides its step: %v %v", got, err)
	}
}

// A value closed on its line is read, whatever its quotes, brackets and
// trailing comment hold.
func TestAValueClosedOnItsLineIsRead(t *testing.T) {
	for _, v := range []string{
		`"a # b"`, `'[a,'`, `"{"`, `'it''s'`, `"a\\"`, `'a\'`, `['a\', b]`, `&n`, `!!null`, `&n    "x"`, "&n\t\"x\"",
		`{}`, `{ }`, `{} # none`,
		// Plain text holding a brace and a steps key, which is no flow mapping.
		`Build, steps: all`, `push # {steps: x}`, `a {steps: b}`,
		`[]`, `[a, b]`, `[ a , "b" ]`, "[a,\t\"b\"]", `!!seq [a, b]`, `[[a, "b"], ["c"]]`, `[a: ["b"]]`,
		`[a"b, c]`, `[it's, x]`, `['it''s', 'x']`, `["a\\", "x"]`, `["a]", "x"]`, `["[", 'x']`,
		`[a#b, c]`, `["#", '#']`, `[a, b] # {why}`, `[a, b]  # ]`,
		`['src/**/*.{ts,tsx}']`, `["{"]`, `["${{ matrix.os }}"]`, `[https://example.com/a]`,
	} {
		steps, err := Steps([]byte("name: " + v + "\njobs:\n  a:\n    steps:\n      - run: scripts/a.sh\n"))
		if err != nil || len(steps) != 1 {
			t.Errorf("%s: %d steps, %v", v, len(steps), err)
		}
	}
}

// A flow mapping holding anything fails wherever it is written, and so does
// any brace outside quotes in a flow list: an unquoted ${{ }} expression
// there opens a mapping to YAML.
func TestAFlowMappingFails(t *testing.T) {
	const mapping, brace = "a flow mapping is not modeled", "a brace outside quotes in a flow list is not modeled"
	for v, want := range map[string]string{
		`{a: b}`: mapping, `{} x`: mapping, `{}#x`: mapping, `{a: b} # {}`: mapping,
		`[a, {b: c}]`: brace, `[src/*.{ts,tsx}]`: brace, `[x, ${{ matrix.os }}]`: brace,
	} {
		_, err := Steps([]byte("name: " + v + "\njobs:\n  a:\n    steps:\n      - run: scripts/a.sh\n"))
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v, want %s", v, err, want)
		}
	}
}

// A value the reader cannot find on its line fails the file: behind a key
// it cannot split off, after a quote or flow list that closed, or on a
// document-start line. A quote left open there ran on unseen and hid every
// later step, and a flow mapping there held steps no one read.
func TestAValueTheReaderCannotFindFails(t *testing.T) {
	item := func(text string) string {
		return "jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - " + text +
			"\nx: |\n \"\n    steps:\n      - run: if true; then :; fi\n"
	}
	for name, src := range map[string]string{
		"a key holding a #":               item(`a#b: "`),
		"a key holding a colon":           item(`a:b: "`),
		"a key opening with a dash":       item(`-x: "`),
		"a key with an escaped quote":     item(`"a\"b": "`),
		"a key with a doubled quote":      item(`'a''b': "`),
		"a flow list as a key":            item(`[a]: "`),
		"a quote behind a dash and a tab": item("-\t\""),
		"a key followed by a tab":         item("a#b:\t\""),
		"a flow document":                 "--- {\"jobs\":{\"a\":{\"steps\":[{\"run\":\"if true; then :; fi\"}]}}}\n",
		"a tagged flow document":          "---\t{\"jobs\":{\"a\":{\"steps\":[{\"run\":\"if true; then :; fi\"}]}}}\n",
		"a flow job behind an odd key":    "jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - a#b: &j {runs-on: x, steps: [{run: \"if true; then :; fi\"}]}\n  b: *j\n",
		"text after a quoted value":       "jobs:\n  a:\n    steps:\n      - run: 'scripts/a.sh' x\n",
	} {
		got, err := Check([]byte(src), nil)
		if err == nil && len(got) == 0 {
			t.Errorf("%s: passed", name)
		}
	}
}

// Ordinary lines near those forms are read: a colon inside a comment, a
// quote or a word, an anchored value, a key with a backslash in single
// quotes, and a document-start line alone or with a comment.
func TestOrdinaryLinesAreRead(t *testing.T) {
	const job = "jobs:\n  a:\n    steps:\n      - run: scripts/a.sh\n"
	for name, src := range map[string]string{
		"a document start":           "---\n" + job,
		"a commented document start": "--- # ci\n" + job,
		"list items": "on:\n  push:\n    paths:\n      - docs # note: kept\n      - https://example.com/a\n      - ::notice::x\n" +
			"      - \"a: b\"\n      - 'a: b' # c: d\n      - &a ubuntu\n      - [a, b] # c: d\n      - 12:30\n" + job,
		"a quoted key with a backslash": "env:\n  'a\\b': x\n" + job,
		"an odd key over a block":       "env:\n  a#b:\n    c: d\n" + job,
		"an indented run of dashes":     "name: a\n  --- b\n" + job,
	} {
		steps, err := Steps([]byte(src))
		if err != nil || len(steps) != 1 {
			t.Errorf("%s: %d steps, %v", name, len(steps), err)
		}
	}
}

// An alias puts text where it is not written, so a step could change with
// none of its own lines touched; a file holding one fails whole.
func TestAnAliasFailsTheFile(t *testing.T) {
	file := func(run string) []byte {
		return []byte("jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - &s\n            run: " + run +
			"\n    steps:\n      - *s\n")
	}
	got, err := Check(file("if true; then :; fi"), file("scripts/a.sh"))
	if err == nil || !strings.Contains(err.Error(), "an alias is not modeled") {
		t.Errorf("an alias step whose anchor changed: %v %v", got, err)
	}
	for _, line := range []string{"env: *e", "<<: *base", "*k : v"} {
		_, err := Steps([]byte("jobs:\n  a:\n    " + line + "\n    steps:\n      - run: scripts/a.sh\n"))
		if err == nil || !strings.Contains(err.Error(), "an alias is not modeled") {
			t.Errorf("%s: %v", line, err)
		}
	}
}

// A folded block is joined exactly as YAML joins it (the specification's
// own example): a blank line beside a further-indented line keeps both
// breaks, and a comment after the block's end is no part of the command.
func TestABlockIsReadAsYAMLReadsIt(t *testing.T) {
	for name, c := range map[string][2]string{
		"the folded example": {
			"- run: >\n    folded\n    line\n\n    next\n    line\n      * bullet\n\n      * list\n      * lines\n\n    last\n    line\n",
			"folded line\nnext line\n  * bullet\n\n  * list\n  * lines\n\nlast line\n",
		},
		"leading blank lines":             {"- run: >\n\n\n    a\n    b\n", "\n\na b\n"},
		"a comment after the block's end": {"- run: |\n    scripts/a.sh\n  # c\n      # c2\n", "scripts/a.sh\n"},
	} {
		steps, err := Steps(workflow(c[0]))
		if err != nil || len(steps) != 1 {
			t.Fatalf("%s: %v %v", name, steps, err)
		}
		if steps[0].Run != c[1] {
			t.Errorf("%s: run %q, want %q", name, steps[0].Run, c[1])
		}
	}
}

// The layouts a steps list and its items are commonly written in are read:
// CRLF line ends, the list at its key's own indent, a comment after the
// steps key, and an item whose keys start on the line after its dash.
func TestCommonLayoutsAreRead(t *testing.T) {
	for name, src := range map[string]string{
		"CRLF line ends":        "jobs:\r\n  a:\r\n    steps:\r\n      - run: scripts/a.sh\r\n",
		"a list at its key":     "jobs:\n  a:\n    steps:\n    - run: scripts/a.sh\n",
		"a comment after steps": "jobs:\n  a:\n    steps: # the job's steps\n      - run: scripts/a.sh\n",
		"a dash on its own":     "jobs:\n  a:\n    steps:\n      -\n        run: scripts/a.sh\n",
	} {
		steps, err := Steps([]byte(src))
		if err != nil || len(steps) != 1 || steps[0].Err != nil || steps[0].Run != "scripts/a.sh" {
			t.Errorf("%s: %+v %v", name, steps, err)
		}
		if got, err := Check([]byte(src), nil); err != nil || len(got) != 0 {
			t.Errorf("%s: %v %v", name, got, err)
		}
	}
	for name, step := range map[string]string{
		"a dash on its own, with logic": "-\n  run: if true; then :; fi\n",
		"a dash and nothing else":       "-\n",
	} {
		if got := judged(t, step); len(got) != 1 {
			t.Errorf("%s: %v", name, got)
		}
	}
}

// A comment or blank line between two steps belongs to neither, so editing
// it touches no step.
func TestACommentBetweenStepsTouchesNone(t *testing.T) {
	file := func(note string) []byte {
		return workflow("- run: if true; then :; fi\n", "", "# "+note, "- run: scripts/a.sh\n")
	}
	if got, err := Check(file("new words"), file("old words")); err != nil || len(got) != 0 {
		t.Errorf("%v %v", got, err)
	}
}

// A double-quoted command is judged as the text its escapes stand for.
func TestAQuotedCommandIsDecoded(t *testing.T) {
	steps, err := Steps(workflow("- run: \"scripts/a.sh\\n\\tscripts/b.sh \\\"x\\\" \\/y \\\\z\"\n"))
	if err != nil || len(steps) != 1 {
		t.Fatalf("%v %v", steps, err)
	}
	if want := "scripts/a.sh\n\tscripts/b.sh \"x\" /y \\z"; steps[0].Run != want {
		t.Errorf("run %q, want %q", steps[0].Run, want)
	}
	if got := judged(t, "- run: \"scripts/a.sh\\nrm -rf x\"\n"); len(got) != 1 {
		t.Errorf("a second command behind an escaped line break: %v", got)
	}
}

// A refusal names the form its line holds, where two refusals could both
// fire.
func TestARefusalNamesTheForm(t *testing.T) {
	for line, want := range map[string]string{
		"--- {a: b}": "text on a document-start line is not modeled",
		"-\trun: x":  "a tab after a list dash is not modeled",
		": \"x\"":    "an explicit key is not modeled",
		"? x":        "an explicit key is not modeled",
		"a#b: x":     "a key the reader cannot split from its value is not modeled",
		"a: 'b' c":   "text after a quoted value or flow list is not modeled",
		"a: [b] c":   "text after a quoted value or flow list is not modeled",
		"a: [b, 'c":  "a flow list left open at the line's end is not modeled",
		"a: [b 'c']": "a quote inside a flow list's entry is not modeled",
		"a: 'b":      "a quoted value left open at the line's end is not modeled",
		"&x a: b":    "an anchor or tag on a key is not modeled",
	} {
		_, err := Steps([]byte(line + "\njobs:\n  a:\n    steps:\n      - run: scripts/a.sh\n"))
		if err == nil || err.Error() != "line 1: "+want {
			t.Errorf("%q: %v, want %s", line, err, want)
		}
	}
}

// A tab inside a block scalar is the block's text, as YAML reads it, and a
// line of only whitespace is blank; a tab indenting structure still fails.
func TestATabInsideABlockIsText(t *testing.T) {
	for name, step := range map[string]string{
		"a <<- heredoc":      "- run: |\n    scripts/a.sh <<-EOF\n    \thello\n    \tEOF\n",
		"a blank with a tab": "- run: scripts/a.sh\n  \t\n",
	} {
		if got := judged(t, step); len(got) > 0 {
			t.Errorf("%s: %v", name, got)
		}
	}
	steps, err := Steps(workflow("- run: |\n    scripts/a.sh <<-EOF\n    \thello\n    \tEOF\n"))
	if err != nil || len(steps) != 1 {
		t.Fatalf("%v %v", steps, err)
	}
	if want := "scripts/a.sh <<-EOF\n\thello\n\tEOF\n"; steps[0].Run != want {
		t.Errorf("run %q, want %q", steps[0].Run, want)
	}
}

// A block scalar under a bare header, a list item's whole value ("- |") or
// a header on the line after its key, is text too: a tab in it is no bad
// indent, and a steps list spelled inside it is no step.
func TestABlockUnderABareHeaderIsText(t *testing.T) {
	inStep := workflow("- uses: ./.github/actions/a\n  with:\n    lines:\n      - |\n        \tindented by a tab\n      -   >-\n       steps:\n         - run: if true; then echo; fi\n")
	if got, err := Check(inStep, nil); err != nil || len(got) > 0 {
		t.Errorf("inside a step: %v %v", got, err)
	}
	const phantom = "steps:\n%[1]s  - run: if true; then echo; fi\n"
	for name, note := range map[string]string{
		"an item":                  "          - |\n            " + fmt.Sprintf(phantom, "            "),
		"text one past the dash":   "          -   |\n           " + fmt.Sprintf(phantom, "           "),
		"a nested item":            "          - - |\n              " + fmt.Sprintf(phantom, "              "),
		"a header on its own line": "          |\n            " + fmt.Sprintf(phantom, "            "),
		"a blank line in the text": "          - |\n            text\n\n            " + fmt.Sprintf(phantom, "            "),
		"text one past the header": "          |\n           " + fmt.Sprintf(phantom, "           "),
	} {
		src := "jobs:\n  a:\n    strategy:\n      matrix:\n        note:\n" + note + "    steps:\n      - run: scripts/a.sh\n"
		steps, err := Steps([]byte(src))
		if err != nil || len(steps) != 1 || steps[0].Run != "scripts/a.sh" {
			t.Errorf("%s: %+v %v", name, steps, err)
		}
	}
	// The block ends where the indent returns to the item's dash: the
	// nested item's sibling is structure again, and so is a later key of
	// the job.
	for name, src := range map[string]string{
		"a sibling of a nested item": "jobs:\n  a:\n    strategy:\n      matrix:\n        note:\n          - - |\n              text\n            - x: 1\n              steps:\n                - run: if true; then echo; fi\n",
		"a step after the block":     "jobs:\n  a:\n    strategy:\n      matrix:\n        note:\n          - |\n            text\n    steps:\n      - run: if true; then echo; fi\n",
	} {
		if got, err := Check([]byte(src), nil); err != nil || len(got) != 1 {
			t.Errorf("%s: %v %v", name, got, err)
		}
	}
}

// An escape the reader does not model is named in quoted form, so a control
// byte after the backslash never reaches the CI log raw.
func TestAnUnmodeledEscapeIsQuoted(t *testing.T) {
	for step, want := range map[string]string{
		"- run: \"scripts/a.sh \\\x1b[31m\"\n": `the escape "\\\x1b" is not modeled`,
		"- run: \"scripts/a.sh \\\x07\"\n":     `the escape "\\\a" is not modeled`,
	} {
		got := judged(t, step)
		if len(got) != 1 || !strings.HasSuffix(got[0].What, want) {
			t.Errorf("%q: %v, want %s", step, got, want)
		}
	}
}

// A comment less indented than a block scalar's text ends the block, as
// YAML reads it, rather than failing the step; text after it still fails.
func TestACommentEndsABlock(t *testing.T) {
	for name, step := range map[string]string{
		"between the dash and the keys": "- run: |\n    scripts/a.sh\n # why\n  name: x\n",
		"between the keys and the text": "- run: |\n      scripts/a.sh\n   # why\n  name: x\n",
		"then a deeper comment":         "- run: |\n      scripts/a.sh\n   # why\n        # more\n  name: x\n",
	} {
		if got := judged(t, step); len(got) > 0 {
			t.Errorf("%s: %v", name, got)
		}
	}
	steps, err := Steps(workflow("- run: |\n      scripts/a.sh\n   # why\n  name: x\n"))
	if err != nil || len(steps) != 1 || steps[0].Run != "scripts/a.sh\n" {
		t.Fatalf("%+v %v", steps, err)
	}
	if got := judged(t, "- run: |\n      scripts/a.sh\n   # why\n      scripts/b.sh\n"); len(got) == 0 {
		t.Error("text after the comment that ended its block passed")
	}
}

// A folded block joins its lines as YAML does before the shell reads it.
func TestAFoldedBlockIsJoined(t *testing.T) {
	steps, err := Steps(workflow("- run: >-\n    scripts/a.sh\n    --flag\n\n    scripts/b.sh\n      more\n    last\n"))
	if err != nil || len(steps) != 1 {
		t.Fatalf("%v %v", steps, err)
	}
	if want := "scripts/a.sh --flag\nscripts/b.sh\n  more\nlast\n"; steps[0].Run != want {
		t.Errorf("run %q, want %q", steps[0].Run, want)
	}
	// A line led by a tab is further indented too, so it stays its own
	// command instead of becoming the argument of the line above.
	steps, err = Steps(workflow("- run: >\n    scripts/a.sh\n    \tscripts/b.sh\n    scripts/c.sh\n"))
	if err != nil || len(steps) != 1 {
		t.Fatalf("%v %v", steps, err)
	}
	if want := "scripts/a.sh\n\tscripts/b.sh\nscripts/c.sh\n"; steps[0].Run != want {
		t.Errorf("run %q, want %q", steps[0].Run, want)
	}
}

// A tab in a structural line's indent fails the file, where reading past it
// would hide the steps under it.
func TestATabIndentFails(t *testing.T) {
	src := "jobs:\n  a:\n\t\tsteps:\n\t\t\t- run: if true; then echo; fi\n"
	if _, err := Check([]byte(src), nil); err == nil || !strings.Contains(err.Error(), "a tab in its indent") {
		t.Errorf("a tab-indented steps list: %v", err)
	}
}
