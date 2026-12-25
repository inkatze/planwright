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

// A call of many moves is read in time that grows with its length.
func TestManyMovesAreReadInTime(t *testing.T) {
	readsInLinearAllocs(t, "moves", 400, 60, func(n int) call.Call {
		return bash(strings.Repeat("cd a; ", n) + "cat x")
	})
	readsInLinearAllocs(t, "nested blocks", 100, 60, func(n int) call.Call {
		return bash(strings.Repeat("{ ", n) + "cd a" + strings.Repeat("; }", n))
	})
}
