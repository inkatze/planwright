package floor

import (
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

var askSecret = []Class{ClassUnresolved, ClassSecret}

// REQ-D1.10: a relative path is read from the directory the call moved to.
func TestARelativePathIsReadFromTheDirectoryMovedTo(t *testing.T) {
	secret := []Class{ClassSecret}
	expectBash(t, []verdict{
		{`cd ~/.ssh && cat id_ed25519`, secret, true},
		{`cd ~/.ssh && cat < id_ed25519`, secret, true},
		{`cd -P ~/.ssh && cat id_ed25519`, secret, true},
		{`cd -- ~/.ssh && cat ./id_ed25519`, secret, true},
		{`builtin cd ~/.ssh && cat id_ed25519`, secret, true},
		{`command -p cd ~/.ssh && cat id_ed25519`, secret, true},
		{`(cd ~/.ssh && cat id_ed25519)`, secret, true},
		{`{ cd ~/.ssh && cat id_ed25519; }`, secret, true},
		{`cd /other; cd ~/.config/gh && cat hosts.yml`, secret, true},
		{`cd ~/.config && cd ./git && cat credentials`, secret, true},
		{`cd /proc/self && cat environ`, secret, true},
		{`D=~/.ssh; cd "$D" && cat id_ed25519`, secret, true},
		{`X=cd; $X ~/.ssh && cat id_ed25519`, secret, true},
		{`env -C /home/u/.ssh cat id_ed25519`, secret, true},
		{`env --chdir=/home/u/.ssh cat id_ed25519`, secret, true},
		{`sudo -D /home/u/.ssh cat id_ed25519`, secret, true},
		{`sudo -nD /home/u/.ssh cat id_ed25519`, secret, true},
		{`sudo -D/home/u/.ssh cat id_ed25519`, secret, true},
		{`sudo --chdir /home/u/.ssh cat id_ed25519`, secret, true},
		{`cd ~/.ssh && bash -c 'cat id_ed25519'`, secret, true},
		{`cd ~/.ssh && echo "$(cat id_ed25519)"`, secret, true},
		{`if cd ~/.ssh; then cat id_ed25519; fi`, secret, true},

		{`cd /w/unit/src && cat id_ed25519`, nil, false},
		{`cd ./src && cat hosts.yml`, nil, false},
		{`cd ~/.ssh && cd /w/unit && cat id_ed25519`, nil, false},
		{`cd ~/.ssh && ls -l`, nil, false},
		{`(cd ~/.ssh && ls); cat id_ed25519`, nil, false},
		{`echo "$(cd ~/.ssh && ls)"; cat id_ed25519`, nil, false},
		{`cd ~/.ssh | cat id_ed25519`, nil, false},
		{`env -C /w/unit/src cat id_ed25519`, nil, false},
		{`sudo -D /w/unit/src cat id_ed25519`, nil, false},
		{`X=echo; $X ~/src && cat id_ed25519`, nil, false},
		{`command -v cd ~/src; cat id_ed25519`, nil, false},
	})
}

// REQ-D1.10: where the directory is not certain, a name a credential file
// goes by asks, and any other name is read as it stands.
func TestACredentialNameAfterAnUncertainMoveAsks(t *testing.T) {
	for _, in := range []string{
		`cd ~/.ssh; cat id_ed25519`, `false || cd ~/.ssh; cat id_ed25519`, `if true; then cd ~/.ssh; fi; cat id_ed25519`,
		`case x in x) cd ~/.ssh;; esac; cat id_ed25519`, `for d in a; do cat id_ed25519; cd ~/.ssh; done`,
		`while true; do cd ~/.ssh; done; cat id_ed25519`, `cd "$D" && cat id_ed25519`, `cd - && cat hosts.yml`,
		`cd "$(pwd)" && cat hosts.yml`, `cd .. && cat hosts.yml`, `CDPATH=/home/u; cd .ssh; cat id_ed25519`,
		`HOME=/x; cd && cat hosts.yml`, `pushd /x; popd; cat id_ed25519`, `popd; cat id_ed25519`, `f() { cd ~/.ssh; }; f; cat id_ed25519`,
		`f() { cat id_ed25519; }; cd ~/.ssh; f`, `cd src && cat id_ed25519`,
		`. ./env.sh; cat id_ed25519`, `eval 'cd ~/.ssh'; cat id_ed25519`, `env -C "$D" cat id_ed25519`,
		`sudo -R /x cat id_ed25519`, `sudo --chroot=/x cat id_ed25519`, `env -iC /home/u/.ssh cat id_ed25519`,
		`cd /home/u/.ssh/../.ssh && cat id_ed25519`, `cat "$D/id_ed25519"`, `cat ~/.ssh/*`, `cat ~/.ssh/$F`,
		`cd ~/.ssh && cat *`, `cd ~/.config/gh && grep -r oauth`,
	} {
		expectBash(t, []verdict{{in, askSecret, false}})
	}
	expectBash(t, []verdict{
		{`cd "$D" && cat README.md`, nil, false},
		{`cd .. && cat README.md`, nil, false},
		{`cat "$D/README.md"`, nil, false},
		{`cat ~/.ssh/*.pub`, nil, false},
		{`for f in a b; do cat id_ed25519; done`, nil, false},
		{`f() { cat id_ed25519; }; f`, nil, false},
	})
}

// REQ-D1.10: a command whose name is a variable the call sets moves the
// directory, and the repository git acts in, as that command does.
func TestAMoveNamedByAVariableMovesAWrite(t *testing.T) {
	push := `git push -f origin planwright/demo/task-1`
	expectBash(t, []verdict{
		{`X=cd; $X /w/unit/.claude; echo x > settings.json`, askSecret, false},
		{`X=cd; $X .claude && rm settings.json`, askSecret, false},
		{`X=cd; command $X .claude; echo x > settings.json`, askSecret, false},
		{`X=cd; $X /other && ` + push, []Class{ClassUnresolved, ClassBranch}, false},
		{`W=/w/unit; cd "$W" && ` + push, []Class{ClassUnresolved, ClassBranch}, false},
		{`X=echo; $X .claude; echo x > settings.json`, nil, false},
		{`X=echo; $X /other && ` + push, nil, false},
	})
}

var askAll = append([]Class{ClassUnresolved}, Kinds...)

// REQ-D1.10: a variable the call sets is read where the shell expands it: in a
// redirect, inside a longer word, and split where the call changes how words
// split.
func TestAVariableIsReadWhereTheShellExpandsIt(t *testing.T) {
	secret := []Class{ClassSecret}
	expectBash(t, []verdict{
		{`F=~/.netrc; cat < $F`, secret, true},
		{`F=~/.netrc; cat < "$F"`, secret, true},
		{`P=netrc; cat < ~/.$P`, secret, true},
		{`P=netrc; cat ~/.$P`, secret, true},
		{`P=netrc; cat "$HOME/.$P"`, askSecret, false},
		{`D=~/.ssh; cat "$D/id_ed25519"`, []Class{ClassSecret, ClassUnresolved}, true},
		{`P=git; IFS=,; $P push -f origin main`, []Class{ClassBranch}, true},

		{`F=README.md; cat < $F`, nil, false},
		{`P=md; cat ~/README.$P`, nil, false},
		{`P=netrc; cat ~/$P`, nil, false},
		{`IFS=x; P=/bin/ls; $P`, nil, false},
		{`IFS=x; P=axb; cat "$P"`, nil, false},
		{`while IFS=, read -r a b; do echo hi; done; P=l,s; $P`, nil, false},
	})
	for _, in := range []string{
		`IFS=x; P=gitxpushx-fxoriginxmain; $P`, `P=axb; IFS=x; $P`, `IFS=$Q; P=axb; $P`, `read IFS; P=axb; $P`,
		`export IFS=x; P=axb; $P`,
	} {
		expectBash(t, []verdict{{in, askAll, false}})
	}
}

// REQ-D1.10: a guarded name reached through a variable inside a longer word is
// held where the command writes it, and asks where the command only copies from
// it or writes below the system's temporary directory.
func TestAGuardedNameInsideALongerWord(t *testing.T) {
	expectBash(t, []verdict{
		{`K=/w/unit/.claude; cp a "$K/settings.json"`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; mv "$K/settings.json" a`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; rm "$K/settings.json"`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; cp -t "$K/hooks" a`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; cp a "$K/settings.json" -f`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; cp a "$K/settings.json" -S x`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; cp a "$K/settings.json" --suffix x`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; scp a "$K/settings.json" -P 22`, []Class{ClassSecret}, true},
		{`K=/w/unit/.claude; ln -s a "$K/settings.json" -v`, []Class{ClassSecret}, true},
		{`cp /tmp/x/.claude/settings.json b`, []Class{ClassSecret}, true},
	})
	for _, in := range []string{
		`K=/w/unit/.claude; cp "$K/settings.json" b`, `K=/w/unit/.claude; cp -p "$K/settings.json" "$K/skills.md" b`,
		`K=/w/unit/.claude; cp "$K/settings.json" b -f`, `K=/w/unit/.claude; scp -rp "$K/settings.json" host:b`,
		`T=/tmp/x; rm "$T/.claude/settings.json"`, `T=/tmp/x; mkdir -p $T/repo/.git/hooks`,
		`T=/var/tmp/x; sed -i s/a/b/ "$T/.claude/settings.json"`,
	} {
		expectBash(t, []verdict{{in, askSecret, false}})
	}
}

// REQ-D1.10: a script that runs text the call does not show may set any
// variable, however it names the builtin that runs it.
func TestTextTheCallDoesNotShowMaySetAVariable(t *testing.T) {
	for _, in := range []string{
		`P=ls; command source ./x.sh; $P`, `P=ls; builtin . ./x.sh; $P`, `P=ls; command -p eval "$(cat x)"; $P`,
		`P=ls; X=source; $X ./x.sh; $P`, `P=ls; X=.; command $X ./x.sh; $P`,
	} {
		expectBash(t, []verdict{{in, askAll, false}})
	}
	expectBash(t, []verdict{
		{`P=git; command source ./x.sh; $P push -f origin main`, append([]Class{ClassBranch}, askAll...), true},
		{`P=ls; command -v source; $P`, nil, false},
		{`P=ls; echo source; $P`, nil, false},
		{`P=ls; X=echo; $X ./x.sh; $P`, nil, false},
	})
}

// REQ-D1.10: a program given the name of a file that sets what a session may
// do is asked about from each directory the call may be in.
func TestAGuardedNameIsReadFromTheDirectoryMovedTo(t *testing.T) {
	for _, in := range []string{
		`cd .claude && node edit.js settings.json`, `cd ~/.claude && python3 edit.py settings.json`,
		`cd .claude; node edit.js --out=settings.json`, `cd .git && node edit.js config`,
		`cd "$D" && node edit.js settings.json`, `cd - && node edit.js ./settings.local.json`,
		`env -C .claude node edit.js settings.json`, `sudo -D .claude touch settings.json`,
		`sudo -D /other touch notes`,
	} {
		expectBash(t, []verdict{{in, askSecret, false}})
	}
	expectBash(t, []verdict{
		{`cd ./src && node edit.js settings.json`, nil, false},
		{`cd .claude && node edit.js notes.json`, nil, false},
		{`cd .claude && cat settings.json`, nil, false},
		{`cd "$D" && node edit.js README.md`, nil, false},
		{`(cd .claude && ls); node edit.js settings.json`, nil, false},
	})
}

// A call of many moves is read in time that grows with its length.
func TestManyMovesAreReadInTime(t *testing.T) {
	readsInLinearAllocs(t, "moves", 400, 60, func(n int) call.Call {
		return bash(strings.Repeat("cd a; ", n) + "cat x")
	})
	readsInLinearAllocs(t, "nested blocks", 100, 60, func(n int) call.Call {
		return bash(strings.Repeat("{ ", n) + "cd a" + strings.Repeat("; }", n))
	})
}
