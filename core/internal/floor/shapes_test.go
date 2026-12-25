package floor

import (
	"slices"
	"testing"
)

func passes(t *testing.T, calls ...string) {
	t.Helper()
	for _, in := range calls {
		expectBash(t, []verdict{{in, nil, false}})
	}
}

func asks(t *testing.T, want []Class, calls ...string) {
	t.Helper()
	for _, in := range calls {
		expectBash(t, []verdict{{in, want, false}})
	}
}

func holds(t *testing.T, want Class, calls ...string) {
	t.Helper()
	for _, in := range calls {
		expectBash(t, []verdict{{in, []Class{want}, true}})
	}
}

// REQ-D1.10: a variable the call gives one literal value is that value in a
// command's name, an argument, a longer word and a redirect.
func TestAVariableTheCallDefinesIsItsValue(t *testing.T) {
	passes(t,
		`S=/w/unit/bin; "$S/check.sh" a`, `S=/w/unit/bin; $S/check.sh a`, `S=/w/unit; echo x > "$S/notes"`,
		`S=/w/unit; bash "$S/check.sh"`, `S=/w/unit && echo x > "$S/notes"`, `true && S=/w/unit && echo x > "$S/notes"`,
		`S=/w/unit; D=$S/out; mkdir -p "$D/a" && echo x > "$D/a/b"`, `export S=/w/unit; echo x > "$S/notes"`,
		`readonly S=/w/unit; rm "${S}/notes"`, `S=/w/unit || exit 1; echo x > "$S/notes"`, `S=~/src; echo x > "$S/notes"`,
		`S=/w/unit; cd "$S/src" && cat id_ed25519`, `true && S=/w/unit && (rm "$S/notes")`,
		`S=/w/unit; echo 'S'; echo x > "$S/notes"`,
	)
	holds(t, ClassSecret,
		`S=/w/unit/.claude; echo x > "$S/settings.json"`, `S=/w/unit; D=$S/.claude; echo x > "$D/settings.json"`,
		`export S=/w/unit/.claude; rm "$S/settings.json"`, `S=~/.ssh && cat "$S/id_ed25519"`,
		`F=/tmp/x/.claude/settings.json; rm "$F"`,
	)
	holds(t, ClassBranch, `P=/usr/bin; $P/git push -f origin main`, `P=g; ${P}it push -f origin main`, `B=ma; git push -f origin "${B}in"`)
	asks(t, askSecret,
		`S=/w/unit/.claude/hooks; ./run.sh "$S/check.sh"`, `T=/tmp/x; echo x > "$T/.claude/settings.json"`,
		`P=c; ${P}d .claude; echo x > settings.json`, `P=c; ${P}d ~/.ssh; cat id_ed25519`, `S=/w/a; ln -s .claude "$S"; echo x > "$S/settings"`,
	)
}

// REQ-D1.10: the words as written come back wherever the call may give the
// variable another value, or give the command other words than the value.
func TestAValueTheCallMayChangeStaysAnExpansion(t *testing.T) {
	const run = `; "$S/check.sh"`
	for name, before := range map[string]string{
		"assigned twice":                   `S=/w/unit; S=/w/a`,
		"assigned where it may not run":    `false && S=/w/unit`,
		"assigned in a list that may stop": `false && S=/w/unit && true || echo a`,
		"assigned after or":                `true || S=/w/unit`,
		"assigned in a branch":             `if true; then S=/w/unit; fi`,
		"assigned in a subshell":           `(S=/w/unit)`,
		"assigned in the background":       `S=/w/unit &`,
		"assigned in a pipe":               `S=/w/unit | cat`,
		"assigned for one command":         `S=/w/unit ls`,
		"appended to":                      `S=/w/unit; S+=/a`,
		"computed":                         `S=$(pwd)`,
		"defaulted":                        `S=/w/unit; echo "${S:=a}"`,
		"read":                             `S=/w/unit; read S`,
		"read by a quoted name":            `S=/w/unit; read 'S'`,
		"read by a name not shown":         `S=/w/unit; read "$N"`,
		"printed to":                       `S=/w/unit; printf -v 'S' %s /w/a`,
		"printed to a name not shown":      `S=/w/unit; printf -v "$N" %s /w/a`,
		"declared by text":                 `S=/w/unit; declare "$N"`,
		"declared by quoted text":          `S=/w/unit; N='S=/w/a'; export "$N"`,
		"unset by a name not shown":        `S=/w/unit; unset "$N"`,
		"set by let":                       `S=/w/unit; let 'S=1'`,
		"set by a trap":                    `S=/w/unit; trap 'S=/w/a' DEBUG`,
		"set by getopts":                   `S=/w/unit; getopts a "$N"`,
		"set by mapfile":                   `S=/w/unit; mapfile "$N"`,
		"a loop's own":                     `S=/w/unit; for S in a b; do :; done`,
		"sourced":                          `S=/w/unit; . ./env.sh`,
		"sourced behind builtin":           `S=/w/unit; builtin source ./env.sh`,
		"evaluated":                        `S=/w/unit; eval "$X"`,
		"a tilde kept by quotes":           `S='~/src'`,
	} {
		t.Run(name, func(t *testing.T) { asks(t, askAll, before+run) })
	}
	asks(t, askSecret,
		`IFS=/; S=/w/unit; rm $S/notes`, `S=/w/unit; printf -v 'IFS' /; rm $S/notes`, `S='/w/unit a'; rm $S/notes`,
		`S='/w/unit/*'; rm $S/notes`, `S='/w/unit/@(a)'; rm $S/notes`, `echo x > "$S/notes"; S=/w/unit`,
		`PWD=/w/unit; echo x > "$PWD/notes"`, `_=/w/unit; echo x > "$_/notes"`,
		`BASH_X=/w/unit; echo x > "$BASH_X/notes"`, `S=~/a; echo x > "b$S/notes"`,
	)
	asks(t, askAll, `E=; $E git push -f origin main`, `E=''; $E rm notes`, `REPLY=/w/unit; read; "$REPLY/check.sh"`, `IFS=/; S=/w/unit; $S/check.sh`,
		`S=/w/unit; printf -v 'IFS' /; $S/check.sh`, `S=/w/a; N=$S/b; trap 'S=/w/c' DEBUG; "$N/check.sh"`, `S='~/bin'; "$S/check.sh"`)
}

// REQ-D1.10: a relative path a call writes is under each directory the write
// may run in, and the write is judged under every one.
func TestAWriteLandsUnderTheDirectoryMovedTo(t *testing.T) {
	passes(t,
		`cd /w/unit/src && echo x > notes`, `cd /w/unit/src; echo x > notes`, `cd ./src && rm notes`, `cd /w/a || exit 1; touch notes`,
		`(cd /w/a && mkdir -p b); echo x > notes`, `cd /w/a && { echo x > b; } && sed -i s/a/b/ c`, `S=/w/a; cd "$S" && echo x > notes`,
		`cd ~/src && echo x > notes`, `cd /w/a && echo x > /w/unit/notes`, `builtin cd -- /w/a && echo x > notes`,
		`if cd /w/a; then echo x > notes; fi`, `cd /w/a | cat; echo x > notes`, `trap 'rm /w/a/notes' EXIT; cd /w/a && echo x > notes`, `trap 'rm notes' EXIT; ls`,
	)
	asks(t, askSecret,
		`cd "$D" && echo x > notes`, `cd src && echo x > notes`, `cd ../a && echo x > notes`, `cd - && echo x > notes`,
		`pushd /w/a; popd; echo x > notes`, `CDPATH=/w; cd ./a && echo x > notes`, `cd /w/a /w/b && echo x > notes`,
		`f() { cd /w/a; }; f; echo x > notes`, `while read -r d; do cd "$d"; done; echo x > notes`, `for d in a; do echo x > n; cd /w/a; done`,
		`cd /w/a && ln -s b c && echo x > c/notes`, `cd /w/a && eval "$X" && echo x > notes`, `cd /w/a && echo x > ../notes`,
		`trap 'cd .claude' DEBUG; echo x > settings.json`, `trap 'rm settings.json' EXIT; cd .claude`,
		`cd() { :; }; cd /w/a && rm notes`, `command() { :; }; command cd /w/a && rm notes`, `env -C /w/a touch notes`, `S=/w/a; read 'S'; cd "$S" && echo x > notes`,
		`cd /w/unit/.claude; echo x > settings.json`, `false || cd .claude; echo x > settings.json`, `true | cd ./.claude; echo x > settings.json`,
		`cd /w/a || cd ./.claude; echo x > settings.json`, `cd ~/.claude; rm settings.json`, `cd .claude && echo x > settings.json`,
		`cd ./.claude && cd - && echo x > settings.json`,
	)
	holds(t, ClassSecret,
		`cd /w/unit/.claude && echo x > settings.json`, `cd ./.claude && echo x > settings.json`, `cd ~/.claude && echo x > hooks/a.sh`,
		`cd /w/unit && cd ./.git && echo x > config`, `(cd /w/unit/.claude && echo x > settings.json)`,
	)
	if got := WriteTargets(bash(`cd /w/a; echo x > notes`)); !slices.Equal(got, []string{"/w/a/notes", "/w/unit/notes"}) {
		t.Errorf("the write targets are %v", got)
	}
}
