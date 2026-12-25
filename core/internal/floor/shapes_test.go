package floor

import (
	"fmt"
	"slices"
	"strings"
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

// REQ-D1.10: a loop over items the call spells is judged once for each item,
// and a guarded one among them decides the whole call.
func TestALoopIsJudgedForEachItem(t *testing.T) {
	passes(t,
		`for f in a b; do rm "/w/unit/$f"; done`, `for f in a b; do echo x > $f; done`, `for f in a.sh b.sh; do ./bin/$f x; done`,
		`for d in /w/a /w/b; do mkdir -p "$d/out"; echo x > "$d/out/n"; done`, `D=/w/a; for f in $D/a "$D/b"; do rm $f; done`,
		`for a in x y; do for b in z w; do rm "/w/unit/$a/$b"; done; done`, `for f in 'a b'; do rm "$f"; done`,
		`for f in a b; do rm "$f"; done | cat`, `for f in ~/src/a; do rm "$f"; done`, `for f in a b; do bash -c "rm /w/unit/$f"; done`,
	)
	holds(t, ClassSecret,
		`for f in notes .claude/settings.json; do rm "$f"; done`, `for f in settings.json notes; do echo x > /w/unit/.claude/$f; done`,
		`for f in id_ed25519; do cat ~/.ssh/$f; done`, `for d in /w/a /w/unit/.git; do echo x > "$d/config"; done`,
		`for a in x .claude; do for b in y settings.json; do rm "/w/unit/$a/$b"; done; done`,
	)
	holds(t, ClassBranch, `for b in topic main; do git push -f origin "$b"; done`, `for cmd in ls "git push -f origin main"; do bash -c "$cmd"; done`)
	asks(t, askSecret,
		`for f in *.go; do rm "$f"; done`, `for f in {a,b}; do rm "$f"; done`, `for f in a $(ls); do rm "$f"; done`, `for f; do rm "$f"; done`,
		`for f in a "$X"; do rm "$f"; done`, `for f in a b; do :; done; rm "$f"`, `rm "$f"; for f in a b; do :; done`,
		`for f in a b; do f=c; rm "$f"; done`, `for f in a b; do read f; rm "$f"; done`, `for f in a b; do read 'f'; rm "$f"; done`,
		`for f in a; do for f in b; do rm "$f"; done; done`, `for f in 'a b'; do rm $f; done`, `for f in '~/a'; do rm "$f"; done`,
		`for f in a b; do rm "${f%b}"; done`, `for f in a b; do echo "${f:=c}"; rm "$f"; done`, `for _ in a b; do rm "$_"; done`,
		`IFS=/; for f in a/b; do rm $f; done`, `S=/w/a; N='S=/w/b'; for f in "$S/a"; do export "$N"; rm "$f"; done`,
		`for f in a b; do trap 'f=c' DEBUG; rm "$f"; done`, `for HOME in /w/a; do rm "$HOME/b"; done`,
		`for f in cp ls; do ./bin/$f a b; echo x > notes; done`,
		`for f in a?; do rm "$f"; done`, `for f in [ab]; do rm "$f"; done`, `for f in @(a|b); do rm "$f"; done`,
		`S=/w/a; read 'S'; for f in "$S/a"; do rm "$f"; done`, `IFS=/; S=/w/a; for f in $S; do rm "$f"; done`,
	)
	asks(t, askAll,
		`for c in ls cat; do $c notes; done`, `for c in cd; do $c .claude; echo x > settings.json; done`, `for c in cd; do builtin $c .claude; echo x > settings.json; done`,
		`for c in eval; do $c "$X"; done`, `for f in a.sh; do . ./env.sh; ./bin/$f; done`,
	)
}

// REQ-D1.10: a loop past a limit is not read.
func TestALoopPastALimitStaysUnread(t *testing.T) {
	items := func(n int) string {
		var out []string
		for i := range n {
			out = append(out, fmt.Sprintf("i%d", i))
		}
		return strings.Join(out, " ")
	}
	passes(t, `for f in `+items(16)+`; do rm "$f"; done`)
	asks(t, askSecret, `for f in `+items(17)+`; do rm "$f"; done`)
	nested := func(n int) string {
		return `for a in ` + items(8) + `; do for b in ` + items(n) + `; do rm "$a/$b"; done; done`
	}
	passes(t, nested(8))
	asks(t, askSecret, nested(9))
	body := strings.Repeat(`rm "$a/$b"; `, 9)
	asks(t, askSecret, `for a in `+items(8)+`; do for b in `+items(8)+`; do `+body+`done; done`)
}

// REQ-D1.10: a call that gives a command name another meaning is asked,
// whichever name it is and however the meaning is given.
func TestAnAliasLeavesTheCallAsked(t *testing.T) {
	const run = "\ncd /w/a\necho x > notes"
	for _, define := range []string{
		`alias cd='cd /w/b; :'`, `alias ls=x`, `alias -g G=x`, `builtin alias cd=x`, `A=alias; $A cd=x`, `for a in alias; do $a cd=x; done`,
		`BASH_ALIASES[cd]=x`, `aliases[cd]=x`, `galiases[G]=x`, `aliases=(cd x)`, `aliases+=(cd x)`, `functions[cd]=x`,
		`declare -A BASH_ALIASES=([cd]=x)`, `typeset 'aliases[cd]=x'`, `declare "BASH_ALIASES[cd]=x"`, `printf -v 'BASH_ALIASES[cd]' x`, `read 'aliases[cd]'`,
		`: "${BASH_ALIASES[cd]:=x}"`,
	} {
		asks(t, askAll, define+run)
	}
	expectBash(t, []verdict{{`trap 'aliases[a]=x; git push -f origin main' EXIT`, askAll, true}, {`trap 'aliases[a]=x' EXIT`, askAll, false}})
	passes(t, "aliases=3"+run, `echo "${BASH_ALIASES[cd]}"; ls`, "alias"+run, `names[0]=x`+run)
}

// REQ-D1.10: a plain copy of named files is judged by the files it writes: the
// last name, and the same names below it, since it may be a directory.
func TestACopyIsJudgedByTheFilesItWrites(t *testing.T) {
	passes(t,
		`cp /w/a/n /w/b/n`, `cp -p a b`, `echo x > specs/demo/requirements.md`, `cp a specs/demo/requirements.md`, `cp -fv a b c /w/out`, `cp ../a/n b`, `cp a b && echo x > c`, `cp a /w/out/`,
		`cd /w/a && cp n m`, `S=/w/a; cp "$S/n" "$S/m"`, `for f in a b; do cp "$f" "/w/out/$f"; done`, `cp a b; cp b c`,
	)
	holds(t, ClassSecret,
		`cp a .claude/settings.json`, `cp settings.json .claude/`, `cp /w/a/config /w/unit/.git`, `cp a settings.json /w/unit/.claude`, `cd ./.claude && cp /w/a/n settings.json`,
		`for f in n .claude/settings.json; do cp /w/a "$f"; done`, `cp .claude/settings.json b`, `cp a b; echo x > .claude/settings.json`,
	)
	asks(t, askSecret,
		`cp settings.json .claude`, `cp -r a b`, `cp -a a b`, `cp -P a b`, `cp -t /w/out a`, `cp --backup a b`,
		`cp a "$X"`, `cp "$X" b`, `cp *.go /w/out`, `cp a? /w/out`, `cp a/.. /w/out`, `cp . /w/out`, `cp / /w/out`, `cp ~ /w/out`, `cp a`, `cp a ../b`,
		`cp -r a b; echo x > c`, `cp a b; cp -r c d; echo x > e`, `sudo cp a b; echo x > c`, `S=/w/a; read 'S'; cp n "$S"; echo x > c`,
		`T=/tmp/x; cp /w/a/settings.json "$T/.claude/"`, `T=/tmp/x/.claude; cp "$T/settings.json" /tmp/y`,
	)
	// Its last name spelled as a guarded one is judged by that spelling, as any
	// other write is, and otherwise by where it lands.
	asks(t, askSecret,
		`T=/tmp/x; cp a "$T/.claude/settings.json"`, `T=/tmp/x; cp "$T/a/policy-guard.sh" "$T/b/policy-guard.sh"`, `for d in x y; do cp a "/tmp/$d/.claude/settings.json"; done`,
	)
	holds(t, ClassSecret,
		`T=/w/unit; cp a "$T/.claude/settings.json"`, `T=/w/unit/.claude; cp a "$T/settings.json"`, `T=/w/b; cp a "$T/policy-guard.sh"`, `cp a /tmp/x/.claude/settings.json`,
	)
	linked := bash(`cp a /w/b/n`)
	linked.Paths["/w/b/n"] = "/w/unit/.claude/settings.json"
	if got, certain := classesOf(New().Classify(row, linked)); !got[ClassSecret] || !certain {
		t.Errorf("a copy onto a link to a guarded file: got %v certain %v", got, certain)
	}
	for in, want := range map[string][]string{
		`cp /w/a/n /w/b`:      {"/w/b", "/w/b/n"},
		`cp /w/a/n /w/m /w/b`: {"/w/b", "/w/b/n", "/w/b/m"},
	} {
		if got := WriteTargets(bash(in)); !slices.Equal(got, want) {
			t.Errorf("%s writes %v, want %v", in, got, want)
		}
	}
}

// REQ-D1.10: a command that writes no file it is given is not asked for the
// paths it names.
func TestACommandThatWritesNothingMayNameAGuardedPath(t *testing.T) {
	const f = ".claude/settings.json"
	passes(t,
		`set -- `+f, `set -euo pipefail -- `+f, `: `+f, `type `+f, `which `+f, `du -sh `+f, `comm `+f+` b`, `ls b || exit `+f,
		`find .claude -name '*.json' -type f`, `find .claude hooks -newer `+f+` -print0`, `find .claude/ -maxdepth 1 -fstype ext4`,
		`awk '{print $1}' `+f, `awk -F : -v n=3 'NR==n {print $2}' `+f, `gawk -F: '/a/ {n++} END {print n}' `+f,
	)
	holds(t, ClassSecret, `du -sh a; rm `+f, `find .claude -name x; echo x > `+f, `awk '{print}' a > `+f, `find ~/.ssh/id_ed25519`, `awk '{print}' ~/.ssh/id_ed25519`)
	asks(t, askSecret,
		`hash -p `+f+` ls`, `hash `+f, `getopts a `+f, `jobs -x `+f, `set -k `+f, `set -a `+f, `set -o posix `+f, `set "$X" `+f, `wait -p V `+f, `unset PATH `+f,
		`du() { rm "$1"; }; du `+f, `find() { rm "$1"; }; find `+f, `read() { rm "$1"; }; read `+f,
		`/w/a/which `+f, `./du `+f, `other `+f,
		`find .claude -fprint a`, `find .claude -fls a`, `find .claude -fprintf a %p`, `find .claude "$X"`, `find .claude *`, `find .claude -name *`, `find .claude -name *.json`, `find .claude -name [ab]`, `find .claude -delete`, `find .claude -exec cat {} +`, `find .claude -ok cat {} \;`,
		`awk '{print > "a"}' `+f, `awk '{print | "cat"}' `+f, `awk '{system("ls")}' `+f, `awk '{"ls" | getline}' `+f, `awk '{getline x < "a"}' `+f, `awk -v "n=$X" '{print}' `+f, `set -oe posix `+f, `awk -f a.awk `+f,
		`awk "$P" `+f, `awk "$X" '{print}' `+f, `awk -i inplace '{print}' `+f, `gawk '@load "x"; {print}' `+f, `gawk -E `+f,
	)
}

// REQ-D1.10: a read into variables of the script's own moves no later path.
func TestAReadOfPlainNamesMovesNothing(t *testing.T) {
	passes(t,
		`while read -r f; do echo x > notes; done`, `while IFS= read -r -d '' f g; do rm notes; done`, `read -rp 'Go on?' a; rm notes`,
		`read -ra list; rm notes`, `read; rm notes`, `read -t5 a; rm notes`, `grep '' a; rm notes`,
	)
	asks(t, askSecret,
		`read HOME; rm notes`, `read a PATH; rm notes`, `read -r CDPATH; rm notes`, `read "$N"; rm notes`, `read 'a[1]'; rm notes`, `read -aHOME; rm notes`,
		`read 'HOME?dir'; rm notes`, `read -k a; rm notes`, `X=a; read 'X'; read "$X"; rm notes`, `read GIT_EXEC_PATH; rm notes`,
		`xargs read; rm notes`, `mapfile a; rm notes`, `read -r f; rm "$f"`, `read GH_TOKEN; rm notes`,
	)
	holds(t, ClassSecret, `read -r a; rm .claude/settings.json`)
}

// REQ-D1.10: a lone [ closed by a lone ] is the test command, and any other
// word that opens with one is a pattern.
func TestABracketIsTheTestCommand(t *testing.T) {
	passes(t,
		`[ -f b ] && ls`, `if [ "$a" = b ]; then ls; fi`, `until [ -s "$D/r" ] || [ $n -ge 9 ]; do sleep 5; done`, `! [ -f .claude/settings.json ]`,
		`for f in a b; do [ -f "/w/a/$f" ] || exit 1; done`, `D=/w/a; [ -d "$D" ] && rm "$D/n"`, `[ ]`,
	)
	asks(t, askAll,
		`[ab] -f b ]`, `[$x -f b ]`, `[ -f b`, `[`, `[ -f b ]x`, `[ -f b "$x"`, `[ -f b [ab]`, `[[]`, `$x -f b ]`,
		`command [ -f b ]`, `nice [ -f b ]`, `A=1; [$A -f b ]`,
		`function [ { ls; }; [ -f b ]`, `function [ { ls; }; ls`, `eval 'function [ { ls; }'; [ -f b ]`, "alias [=ls\n[ -f b ]", "alias '[=ls'\n[ -f b ]", "BASH_ALIASES['[']=x\n[ -f b ]",
	)
	asks(t, askSecret, `rm [`, `echo x > [`)
	holds(t, ClassBranch, `[ -n "$(git push -f origin main)" ]`)
	holds(t, ClassSecret, `[ -f b ] > .claude/settings.json`, `[ -f b ] && rm .claude/settings.json`)
}
