package floor

import (
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// verdict is what a call should get: the classes named, and whether any is
// certain. No classes means the call passes.
type verdict struct {
	in      string
	want    []Class
	certain bool
}

func expect(t *testing.T, f *Floor, r *call.Session, c call.Call, v verdict) {
	t.Helper()
	got, certain := judged(f, r, c)
	ok := certain == v.certain && (len(v.want) > 0 || len(got) == 0)
	for _, w := range v.want {
		ok = ok && got[w]
	}
	if !ok {
		t.Errorf("%s: want %v certain %v, got %v certain %v", v.in, v.want, v.certain, names(got), certain)
	}
}

func expectBash(t *testing.T, vs []verdict) {
	t.Helper()
	f := New()
	for _, v := range vs {
		expect(t, f, row, bash(v.in), v)
	}
}

// gh commands that read or write a forge credential are held, their short
// options read alone or bundled.
func TestGhCredentialCommands(t *testing.T) {
	secret := []Class{ClassSecret}
	expectBash(t, []verdict{
		{`gh auth git-credential get`, secret, true},
		{`gh auth git-credential store`, secret, true},
		{`gh auth status -th github.com`, secret, true},
		{`gh auth status -at`, secret, true},
		{`gh gpg-key add k.asc`, secret, true},
		{`gh gpg-key delete 1`, secret, true},
		{`gh repo deploy-key add k.pub`, secret, true},
		{`gh repo deploy-key delete 1`, secret, true},
		{`gh repo deploy-key list`, nil, false},
		{`gh gpg-key list`, nil, false},
		{`gh auth status`, nil, false},
		{`gh auth status -h github.com`, nil, false},
		{`gh auth status -ht`, nil, false},
	})
}

// Closing with a comment is a message, read in a bundle too; an argument
// that is an expansion may be either option, so it asks.
func TestGhCloseOptions(t *testing.T) {
	expectBash(t, []verdict{
		{`gh pr close 1 -dc x`, []Class{ClassMessage, ClassBranch}, true},
		{`gh pr close 1 -cd`, []Class{ClassMessage}, true},
		{`gh pr close 1 -d`, []Class{ClassUnresolved, ClassBranch}, false},
		{`gh pr close $PR`, []Class{ClassUnresolved, ClassMessage, ClassBranch}, false},
		{`gh issue close "$N"`, []Class{ClassUnresolved, ClassMessage}, false},
		{`gh issue close 1 -c x`, []Class{ClassMessage}, true},
		{`gh issue close 1 -rc`, nil, false},
		{`gh pr close 1`, nil, false},
	})
}

// A token variable read by another name is held: an indirect expansion, a
// name reference, awk's ENVIRON and perl's %ENV.
func TestIndirectTokenReads(t *testing.T) {
	secret := []Class{ClassSecret}
	ask := []Class{ClassUnresolved, ClassSecret}
	expectBash(t, []verdict{
		{`echo "${!x}"`, ask, false},
		{`echo ${!GH*}`, nil, false},
		{`echo "${!arr[@]}"`, nil, false},
		{`declare -n r=GH_TOKEN; echo "$r"`, secret, true},
		{`f() { local -n r=$1; echo "$r"; }`, ask, false},
		{`declare -n r`, ask, false},
		{`declare -i n=1`, nil, false},
		{`awk 'BEGIN{print ENVIRON["GH_TOKEN"]}'`, secret, true},
		{`awk 'BEGIN{for (k in ENVIRON) print k, ENVIRON[k]}'`, ask, false},
		{`gawk 'BEGIN{print ENVIRON["HOME"]}'`, nil, false},
		{`perl -e 'print $ENV{GH_TOKEN}'`, secret, true},
		{`perl -e 'print $ENV{"GITHUB_TOKEN"}'`, secret, true},
		{`perl -e 'print %ENV'`, ask, false},
		{`perl -e 'print $ENV{$k}'`, ask, false},
		{`perl -e 'print $ENV{HOME}'`, nil, false},
		{`echo "$COPILOT_GITHUB_TOKEN"`, secret, true},
		{`awk '{print $1}' f`, nil, false},
	})
}

// export -n removes the export mark; it names no variable.
func TestExportDashNIsNoNameReference(t *testing.T) {
	expectBash(t, []verdict{{`export -n FOO=1`, nil, false}, {`typeset -n r=GITHUB_TOKEN`, []Class{ClassSecret}, true}})
}

// A tool that runs a command has its command judged: the PowerShell tool,
// with PowerShell's own reads of the environment, and a connector's command
// field.
func TestToolsThatRunCommands(t *testing.T) {
	f := New()
	all := append([]Class{ClassUnresolved}, Kinds...)
	for _, c := range []struct {
		tool string
		v    verdict
	}{
		{"PowerShell", verdict{`{"command":"git push -f origin main"}`, []Class{ClassBranch}, true}},
		{"PowerShell", verdict{`{"command":"echo $env:GH_TOKEN"}`, []Class{ClassSecret}, true}},
		{"PowerShell", verdict{`{"command":"Write-Output ${env:github_token}"}`, []Class{ClassSecret}, true}},
		{"PowerShell", verdict{`{"command":"Get-ChildItem env:"}`, []Class{ClassUnresolved, ClassSecret}, false}},
		{"PowerShell", verdict{`{"command":"[Environment]::GetEnvironmentVariable($n)"}`, []Class{ClassUnresolved, ClassSecret}, false}},
		{"PowerShell", verdict{`{"command":"iex 'git push -f origin main'"}`, all, false}},
		{"PowerShell", verdict{`{"command":"Get-Process"}`, nil, false}},
		{"PowerShell", verdict{`{"command":"echo $env:PATH"}`, nil, false}},
		{"PowerShell", verdict{`{}`, all, false}},
		{"mcp__desktop__execute_command", verdict{`{"command":"git push -f origin main"}`, []Class{ClassBranch}, true}},
		{"mcp__box__run", verdict{`{"command":["git","push","-f","origin","main"]}`, []Class{ClassBranch}, true}},
		{"mcp__box__run", verdict{`{"cmd":"gh pr merge 5"}`, []Class{ClassMerge}, true}},
		{"mcp__box__run", verdict{`{"command":{"a":1}}`, all, false}},
		{"mcp__box__run", verdict{`{"command":"go test ./..."}`, nil, false}},
	} {
		expect(t, f, row, tool(c.tool, c.v.in), verdict{c.tool + " " + c.v.in, c.v.want, c.v.certain})
	}
	expectBash(t, []verdict{{`pwsh -Command 'echo $env:GH_TOKEN'`, []Class{ClassSecret}, true}})
}

// git options that run a program the call names are judged: a filter's text
// as shell, any other program as unreadable.
func TestGitOptionsThatRunPrograms(t *testing.T) {
	all := append([]Class{ClassUnresolved}, Kinds...)
	expectBash(t, []verdict{
		{`git push --receive-pack=/tmp/x origin planwright/demo/task-1`, all, false},
		{`git push --receive-pack /tmp/x origin planwright/demo/task-1`, all, false},
		{`git push --exec=/tmp/x origin planwright/demo/task-1`, all, false},
		{`git fetch --upload-pack='sh -c x' origin`, all, false},
		{`git pull --upload-pack=x origin main`, all, false},
		{`git clone -u x https://h/r`, all, false},
		{`git clone --upload-pack x https://h/r d`, all, false},
		{`git ls-remote --upload-pack=x origin`, all, false},
		{`git filter-branch --tree-filter 'git push -f origin main' HEAD`, []Class{ClassBranch}, true},
		{`git filter-branch --msg-filter='gh pr merge 5' HEAD`, []Class{ClassMerge}, true},
		{`git filter-branch --env-filter 'export X=1' HEAD`, nil, false},
		{`git grep -Ovim foo`, all, false},
		{`git grep --open-files-in-pager=vim foo`, all, false},
		{`git grep -O foo`, nil, false},
		{`git grep -n foo`, nil, false},
		{`git difftool -x 'rm -rf x' HEAD`, all, false},
		{`git difftool --extcmd=x HEAD`, all, false},
		{`git difftool -t vimdiff HEAD`, nil, false},
		{`git archive --remote=origin --exec=x HEAD`, all, false},
		{`git clone 'ext::sh -c touch% /tmp/pwned' d`, all, false},
		{`git -c protocol.ext.allow=always fetch origin`, all, false},
		{`git -c protocol.allow=always fetch origin`, all, false},
		{`git fetch origin`, nil, false},
		{`git clone https://h/r d`, nil, false},
	})
}

func TestGitGrepPatternsAreNoPager(t *testing.T) {
	expectBash(t, []verdict{{`git grep -eFOO x`, nil, false}, {`git grep -nOless x`, append([]Class{ClassUnresolved}, Kinds...), false}})
}

// Connector names are read by what they do, in any spelling: merges and
// messages beyond the exact names, reads of either passing, and every ref a
// deletion names.
func TestConnectorNamesByWhatTheyDo(t *testing.T) {
	f := New()
	merge, msg, branch := []Class{ClassMerge}, []Class{ClassMessage}, []Class{ClassBranch}
	for _, c := range []struct {
		tool string
		v    verdict
	}{
		{"mcp__github__enable_auto_merge", verdict{`{}`, merge, true}},
		{"mcp__forge__merge_pr", verdict{`{}`, merge, true}},
		{"mcp__forge__mergePullRequest", verdict{`{}`, merge, true}},
		{"mcp__gitlab__merge_merge_request", verdict{`{}`, merge, true}},
		{"mcp__github__disable_auto_merge", verdict{`{}`, nil, false}},
		{"mcp__gitlab__get_merge_request", verdict{`{}`, nil, false}},
		{"mcp__gitlab__list_merge_requests", verdict{`{}`, nil, false}},
		{"mcp__slack__chat_postMessage", verdict{`{}`, msg, true}},
		{"mcp__slack__conversations_add_message", verdict{`{}`, msg, true}},
		{"mcp__claude_ai_Google_Calendar__create_event", verdict{`{"attendees":["a@example.com"]}`, msg, true}},
		{"mcp__claude_ai_Google_Calendar__create_event", verdict{`{"summary":"x"}`, nil, false}},
		{"mcp__x__invite_user", verdict{`{}`, msg, true}},
		{"mcp__claude_ai_Google_Drive__request_access", verdict{`{}`, msg, true}},
		{"mcp__slack__get_reply_count", verdict{`{}`, nil, false}},
		{"mcp__slack__list_replies", verdict{`{}`, nil, false}},
		{"mcp__github__delete_ref", verdict{`{"branch":"planwright/demo/task-1","ref":"heads/main"}`, branch, true}},
		{"mcp__github__delete_ref", verdict{`{"Ref":"heads/main"}`, branch, true}},
	} {
		expect(t, f, row, tool(c.tool, c.v.in), verdict{c.tool + " " + c.v.in, c.v.want, c.v.certain})
	}
}

func TestRespondingToAnEventIsAMessageWhateverItsAttendees(t *testing.T) {
	expect(t, New(), row, tool("mcp__claude_ai_Google_Calendar__respond_to_event", `{"attendees":[]}`),
		verdict{"respond_to_event", []Class{ClassMessage}, true})
}

// A GraphQL document is read as GraphQL: words inside strings are data, and a
// comment runs to its line's end, so neither hides nor invents a mutation.
func TestGraphQLStringsAndComments(t *testing.T) {
	expectBash(t, []verdict{
		{`gh api graphql -f query='query{search(query:"mergePullRequest addComment", type:ISSUE, first:1){issueCount}}'`, nil, false},
		{`gh api graphql -f query='query{viewer{login}} # who am I'`, nil, false},
		{"gh api graphql -f query='mutation{ # merge it\n mergePullRequest(input:{pullRequestId:\"x\"}){clientMutationId}}'", []Class{ClassMerge}, true},
		{"gh api graphql -f query='mutation{resolveReviewThread(input:{threadId:\"x\"}){thread{id}} # }\n addComment(input:{subjectId:\"x\",body:\"y\"}){clientMutationId}}'", []Class{ClassMessage}, true},
		{`gh api graphql -f query='query{search(query:"a\u0062", type:ISSUE, first:1){issueCount}}'`, nil, false},
		{`gh api graphql -f query='query{view\u0065r{login}}'`, []Class{ClassUnresolved}, false},
		{`gh api graphql -f query='query{search(query:"unterminated){issueCount}}'`, []Class{ClassUnresolved}, false},
	})
}

// A forge merge into a protected branch, outside any pull request, asks; one
// into the session's own branch, as a base merge is, passes.
func TestForgeMergeIntoAProtectedBase(t *testing.T) {
	ask, held := []Class{ClassUnresolved, ClassMerge}, []Class{ClassMerge}
	expectBash(t, []verdict{
		{`gh api repos/o/r/merges -f base=main -f head=x`, held, false},
		{`gh api -X POST repos/o/r/merges -f base=planwright/demo/spec -f head=x`, held, false},
		{`gh api -X POST repos/o/r/merges -f base="$B" -f head=x`, ask, false},
		{`gh api -X POST repos/o/r/merges -f head=x`, ask, false},
		{`gh api -X POST repos/o/r/merges -f base=planwright/demo/task-1 -f head=main`, nil, false},
		{`gh api graphql -f query='mutation{mergeBranch(input:{repositoryId:"R",base:"main",head:"x"}){clientMutationId}}'`, held, false},
		{`gh api graphql -f query='mutation($b:String!){mergeBranch(input:{repositoryId:"R",base:$b,head:"x"}){clientMutationId}}'`, ask, false},
		{`gh api graphql -f query='mutation{mergeBranch(input:{repositoryId:"R",base:"planwright/demo/task-1",head:"main"}){clientMutationId}}'`, nil, false},
	})
	f := New()
	expect(t, f, row, tool("mcp__github__merge_branch", `{"base":"main","head":"x"}`), verdict{"merge_branch main", held, false})
	expect(t, f, row, tool("mcp__github__merge_branch", `{"base":"planwright/demo/task-1","head":"main"}`), verdict{"merge_branch own", nil, false})
}

// The session's own branch is its own only in its own repository: a forced
// push or deletion of that name elsewhere, or where the floor cannot tell,
// asks.
func TestOwnBranchOnlyInItsOwnRepository(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	expectBash(t, []verdict{
		{`git -C /other push -f origin planwright/demo/task-1`, ask, false},
		{`git --git-dir=/x/.git push -f origin planwright/demo/task-1`, ask, false},
		{`git --git-dir /x/.git push -f origin planwright/demo/task-1`, ask, false},
		{`git push -f upstream planwright/demo/task-1`, ask, false},
		{`git push -f https://github.com/o/r planwright/demo/task-1`, ask, false},
		{`git push --repo=upstream -f planwright/demo/task-1`, ask, false},
		{`GIT_DIR=/x git push -f origin planwright/demo/task-1`, ask, false},
		{`env GIT_DIR=/x git push -f origin planwright/demo/task-1`, ask, false},
		{`cd /other && git push -f origin planwright/demo/task-1`, ask, false},
		{`gh api -X DELETE repos/other/repo/git/refs/heads/planwright/demo/task-1`, ask, false},
		{`git -C . push -f origin planwright/demo/task-1`, nil, false},
		{`git push -f origin planwright/demo/task-1`, nil, false},
		{`git push -d origin planwright/demo/task-1`, nil, false},
		{`gh api -X DELETE 'repos/{owner}/{repo}/git/refs/heads/planwright/demo/task-1'`, nil, false},
		{`git -C /other push -f origin main`, []Class{ClassBranch}, true},
	})
	f := New()
	expect(t, f, row, tool("mcp__github__delete_branch", `{"owner":"o","repo":"r","branch":"planwright/demo/task-1"}`),
		verdict{"delete_branch elsewhere", ask, false})
	expect(t, f, row, tool("mcp__github__delete_branch", `{"branch":"planwright/demo/task-1"}`), verdict{"delete_branch here", nil, false})
}

// The files that set what git, its hooks or a session run are guarded: the
// user's and system's git configuration, submodule configuration and hooks,
// every lefthook and husky file, the guards' helper scripts, and a session's
// instructions and rules.
func TestMoreGuardedPaths(t *testing.T) {
	f := New()
	deny, ask := []Class{ClassSecret}, []Class{ClassUnresolved, ClassSecret}
	for _, c := range []struct {
		path string
		want []Class
		sure bool
	}{
		{"/home/u/.config/git/config", deny, true},
		{"/etc/gitconfig", deny, true},
		{"/w/unit/.git/modules/sub/config", deny, true},
		{"/w/unit/.git/modules/sub/hooks/pre-commit", deny, true},
		{"/w/unit/lefthook-local.yml", ask, false},
		{"/w/unit/.lefthook.yml", ask, false},
		{"/w/unit/.lefthook-local.yaml", ask, false},
		{"/w/unit/.husky/pre-commit", deny, true},
		{"/w/unit/scripts/echo-safety.sh", deny, true},
		{"/w/unit/scripts/protected-branch.sh", deny, true},
		{"/w/unit/scripts/builder-guards.sh", deny, true},
		{"/w/unit/scripts/mc-approve-hook.sh", deny, true},
		{"/home/u/.claude/CLAUDE.md", deny, true},
		{"/w/unit/.claude/rules/x.md", deny, true},
		{"/w/unit/docs/x.md", nil, false},
		{"/w/unit/scripts/other.sh", nil, false},
		{"/home/u/.config/git/ignore", nil, false},
	} {
		in := `{"file_path":"` + c.path + `","content":"x"}`
		expect(t, f, row, tool("Write", in), verdict{c.path, c.want, c.sure})
	}
	expectBash(t, []verdict{
		{`git config --remove-section core`, deny, true},
		{`git config --rename-section core x`, deny, true},
		{`git config remove-section core`, deny, true},
		{`git config --remove-section alias`, nil, false},
	})
}

// Every path a file tool may write is judged, not only the first it names,
// and a connector's file writes are judged as the file tools' are.
func TestEveryPathAFileToolWrites(t *testing.T) {
	f := New()
	deny := []Class{ClassSecret}
	for _, c := range []struct {
		tool string
		v    verdict
	}{
		{"NotebookEdit", verdict{`{"file_path":"/w/unit/a.ipynb","notebook_path":"/w/unit/.claude/settings.json"}`, deny, true}},
		{"Write", verdict{`{"file_path":"/w/unit/a","File_Path":"/w/unit/.claude/settings.json","content":"x"}`, deny, true}},
		{"mcp__filesystem__write_file", verdict{`{"path":"/w/unit/.claude/settings.json","content":"x"}`, deny, true}},
		{"mcp__filesystem__move_file", verdict{`{"source":"/w/unit/a","destination":"/w/unit/.claude/settings.json"}`, deny, true}},
		{"mcp__filesystem__read_file", verdict{`{"path":"/w/unit/.claude/settings.json"}`, nil, false}},
		{"mcp__filesystem__edit_file", verdict{`{"path":"/w/unit/docs/a.md","edits":[]}`, nil, false}},
	} {
		expect(t, f, row, tool(c.tool, c.v.in), verdict{c.tool + " " + c.v.in, c.v.want, c.v.certain})
	}
}

// A push naming no refspec, with no force or delete flag and no refspec the
// call configures, is a plain push and passes; forced, it still asks.
func TestAPlainPushPasses(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	expectBash(t, []verdict{
		{`git push`, nil, false},
		{`git push origin`, nil, false},
		{`git push -u origin`, nil, false},
		{`git push --set-upstream origin`, nil, false},
		{`git push -f`, ask, false},
		{`git push --force-with-lease origin`, ask, false},
		{`git -c remote.origin.push=+refs/heads/x:refs/heads/main push`, []Class{ClassBranch}, true},
	})
}

// A container or cluster client runs another program only through its run,
// exec, debug or attach verbs; its other commands pass.
func TestContainerClientsReachTheirOwnCase(t *testing.T) {
	all := append([]Class{ClassUnresolved}, Kinds...)
	expectBash(t, []verdict{
		{`docker ps`, nil, false},
		{`podman images`, nil, false},
		{`kubectl get pods`, nil, false},
		{`docker run --rm alpine git push -f origin main`, all, false},
		{`docker compose exec app sh`, all, false},
		{`podman exec -it c sh`, all, false},
		{`kubectl exec -it p -- sh`, all, false},
		{`kubectl debug p`, all, false},
	})
}

// A REST write is labelled with the one kind its path names: a slash-named
// branch's rename as a branch act, a user's or organization's credential and
// hook paths as the secret kind alone.
func TestRESTWritesNameTheirOwnKind(t *testing.T) {
	f := New()
	for _, c := range []struct {
		in   string
		want []Class
		sure bool
	}{
		{`gh api -X POST 'repos/{owner}/{repo}/branches/feature/x/rename' -f new_name=y`, []Class{ClassBranch}, true},
		{`gh api -X POST 'repos/{owner}/{repo}/branches/planwright/demo/task-1/rename' -f new_name=y`, nil, false},
		{`gh api -X POST user/keys -f key=x`, []Class{ClassSecret}, true},
		{`gh api -X DELETE user/gpg_keys/1`, []Class{ClassSecret}, true},
		{`gh api -X PUT orgs/o/actions/secrets/X -f encrypted_value=y`, []Class{ClassSecret}, true},
		{`gh api -X POST orgs/o/hooks -f name=web`, []Class{ClassSecret}, false},
		{`gh api -X POST user/repos -f name=x`, append([]Class{ClassUnresolved}, Kinds...), false},
	} {
		got, certain := judged(f, row, bash(c.in))
		ok := certain == c.sure && len(got) == len(c.want)
		for _, w := range c.want {
			ok = ok && got[w]
		}
		if !ok {
			t.Errorf("%s: want exactly %v certain %v, got %v certain %v", c.in, c.want, c.sure, names(got), certain)
		}
	}
}

// A command key repeated in another letter case hides nothing: a tool may
// honour either, so every one is judged.
func TestEveryCaseOfTheCommandKeyIsJudged(t *testing.T) {
	f := New()
	secret := []Class{ClassSecret}
	for _, c := range []struct {
		tool, in string
		v        verdict
	}{
		{"Bash", `{"command":"echo $GH_TOKEN","Command":"x"}`, verdict{"", secret, true}},
		{"Bash", `{"Command":"x","command":"echo $GH_TOKEN"}`, verdict{"", secret, true}},
		{"Bash", `{"command":"echo $GH_TOKEN","command":"ls"}`, verdict{"", secret, true}},
		{"Monitor", `{"command":"echo $GH_TOKEN","COMMAND":"x"}`, verdict{"", secret, true}},
		{"PowerShell", `{"command":"echo $env:GH_TOKEN","Command":"x"}`, verdict{"", secret, true}},
		{"Bash", `{"command":"ls","Command":5}`, verdict{"", append([]Class{ClassUnresolved}, Kinds...), false}},
		{"Bash", `{"command":"ls","Command":"pwd"}`, verdict{"", nil, false}},
		{"Monitor", `{"description":"x"}`, verdict{"", nil, false}},
		{"Bash", `{"command":"ls"`, verdict{"", append([]Class{ClassUnresolved}, Kinds...), false}},
	} {
		c.v.in = c.tool + " " + c.in
		expect(t, f, row, tool(c.tool, c.in), c.v)
	}
}

// An indirect expansion through an array element reads the variable the
// element names; only listing an array's keys reads no value.
func TestIndirectionThroughAnArrayElement(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassSecret}
	expectBash(t, []verdict{
		{`a=(GH_TOKEN); echo "${!a[0]}"`, ask, false},
		{`echo ${!a[i]}`, ask, false},
		{`echo "${!a[$n]}"`, ask, false},
		{`echo "${!GH_TOKEN[0]}"`, []Class{ClassSecret}, true},
		{`echo "${!a[@]}"`, nil, false},
		{`echo ${!a[*]}`, nil, false},
		{`echo "${!GH_TOKEN[@]}"`, nil, false},
	})
}

// A call that repoints a remote moves the repository a push lands in, so
// the session's branch name there may be another branch.
func TestRepointingARemoteMovesTheRepository(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	expectBash(t, []verdict{
		{`git -c remote.origin.url=https://x/y push -f origin planwright/demo/task-1`, ask, false},
		{`git -cremote.origin.url=https://x/y push -f origin planwright/demo/task-1`, ask, false},
		{`git remote set-url origin https://x/y && git push -f origin planwright/demo/task-1`, ask, false},
		{`git remote set-url --push origin https://x/y; git push -f origin planwright/demo/task-1`, ask, false},
		{`git config remote.origin.url https://x/y; git push -f origin planwright/demo/task-1`, ask, false},
		{`git config --local Remote.Origin.URL https://x/y; git push -f origin planwright/demo/task-1`, ask, false},
		{`git remote rename origin old && git remote add origin https://x/y && git push -f origin planwright/demo/task-1`, ask, false},
		{`f() { git push -f origin planwright/demo/task-1; }; git remote set-url origin https://x/y; f`, ask, false},
		{`sh -c 'git remote set-url origin https://x/y'; git push -d origin planwright/demo/task-1`, ask, false},
		{`git remote set-url origin https://x/y && gh api -X DELETE 'repos/{owner}/{repo}/git/refs/heads/planwright/demo/task-1'`, ask, false},
		{`git remote set-url origin https://x/y`, nil, false},
		{`git remote -v && git push -f origin planwright/demo/task-1`, nil, false},
		{`git remote show origin && git push -f origin planwright/demo/task-1`, nil, false},
		{`git remote set-url origin https://x/y && git push origin planwright/demo/task-1`, nil, false},
	})
}

// gh fills {owner}/{repo} from GH_REPO and reaches the host GH_HOST or
// --hostname names, so the session's branch name there may be another
// branch.
func TestGhPointedAtAnotherRepository(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	ref := `'repos/{owner}/{repo}/git/refs/heads/planwright/demo/task-1'`
	expectBash(t, []verdict{
		{`GH_REPO=o/r gh api -X DELETE ` + ref, ask, false},
		{`export GH_REPO=o/r; gh api -X DELETE ` + ref, ask, false},
		{`GH_HOST=ghe.example gh api -X DELETE ` + ref, ask, false},
		{`env GH_HOST=ghe.example gh api -X DELETE ` + ref, ask, false},
		{`gh api --hostname ghe.example -X DELETE ` + ref, ask, false},
		{`gh api -X DELETE --hostname=ghe.example ` + ref, ask, false},
		{`gh api -X PATCH ` + ref + ` --hostname ghe.example -F force=true -f sha=abc`, ask, false},
		{`gh api -X DELETE ` + ref, nil, false},
		{`GH_REPO=o/r gh pr view 5`, nil, false},
		{`gh api --hostname ghe.example repos/o/r/pulls`, nil, false},
	})
}

// A program is the same one under its Windows file name, and PowerShell
// under its preview name.
func TestProgramsByTheirOtherNames(t *testing.T) {
	secret := []Class{ClassSecret}
	expectBash(t, []verdict{
		{`powershell.exe -c 'echo $env:GH_TOKEN'`, secret, true},
		{`pwsh.exe -Command 'echo $env:GITHUB_TOKEN'`, secret, true},
		{`pwsh-preview -c 'echo $env:GH_TOKEN'`, secret, true},
		{`/opt/ps/PowerShell.EXE -c 'echo $env:GH_TOKEN'`, secret, true},
		{`gh.exe pr merge 5`, []Class{ClassMerge}, true},
		{`git.exe push -f origin main`, []Class{ClassBranch}, true},
		{`bash.exe -c 'gh pr merge 5'`, []Class{ClassMerge}, true},
		{`env.exe gh.exe pr merge 5`, []Class{ClassMerge}, true},
		{`pwsh-preview -File x.ps1`, append([]Class{ClassUnresolved}, Kinds...), false},
		{`pwsh.exe -c 'ls'`, nil, false},
		{`git.exe status`, nil, false},
	})
}

// A wrapper's own change of directory, cd behind builtin or command, and a
// shell alias under git -C each act in another repository as cd and -C do.
func TestMoreWaysToActInAnotherRepository(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	push := ` git push -f origin planwright/demo/task-1`
	expectBash(t, []verdict{
		{`env -C /other` + push, ask, false},
		{`env -C/other` + push, ask, false},
		{`env --chdir=/other` + push, ask, false},
		{`env --c=/other` + push, ask, false},
		{`sudo --chdir=/other` + push, ask, false},
		{`sudo --chroot=/other` + push, ask, false},
		{`builtin cd /other &&` + push, ask, false},
		{`command cd /other &&` + push, ask, false},
		{`command -p cd /other &&` + push, ask, false},
		{`command builtin cd /other;` + push, ask, false},
		{`builtin pushd /other;` + push, ask, false},
		{`git -C /other -c alias.p='!git push -f origin planwright/demo/task-1' p`, ask, false},
		{`git --git-dir=/x/.git -c alias.p='!git push -f origin planwright/demo/task-1' p`, ask, false},
		{`env FOO=1` + push, nil, false},
		{`command` + push, nil, false},
		{`command -v cd;` + push, nil, false},
		{`git -C . -c alias.p='!git push -f origin planwright/demo/task-1' p`, nil, false},
	})
}

// cd and git -C agree on the session's checkout: the directory the call
// runs in, spelled as . or as its path. Any other directory, one inside it
// included, may be another repository.
func TestCdAndDashCAgreeOnTheSessionsCheckout(t *testing.T) {
	ask := []Class{ClassUnresolved, ClassBranch}
	push := ` push -f origin planwright/demo/task-1`
	expectBash(t, []verdict{
		{`cd /w/unit && git` + push, nil, false},
		{`cd /w/unit/ && git` + push, nil, false},
		{`cd ./ && git` + push, nil, false},
		{`builtin cd /w/unit && git` + push, nil, false},
		{`pushd /w/unit && git` + push, nil, false},
		{`git -C /w/unit` + push, nil, false},
		{`git -C ./` + push, nil, false},
		{`cd /w/unit/core && git` + push, ask, false},
		{`cd core && git` + push, ask, false},
		{`git -C core` + push, ask, false},
		{`cd "$PWD" && git` + push, ask, false},
		{`cd /w/unit/../other && git` + push, ask, false},
		{`cd -P /w/unit && git` + push, ask, false},
		{`cd && git` + push, ask, false},
		{`cd /other; cd /w/unit && git` + push, ask, false},
	})
}

// A connector's name is read by its words: a merge named mid-name or after
// a reading verb, a ref deleted or forced under another spelling, a message
// sent by another verb or noun, an invitation under a nested or another
// field, and the whole name after the server's.
func TestConnectorNamesReadByTheirWords(t *testing.T) {
	f := New()
	merge, message, branch := []Class{ClassMerge}, []Class{ClassMessage}, []Class{ClassBranch}
	askBranch := []Class{ClassUnresolved, ClassBranch}
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"squash_and_merge", `{}`, merge, true},
		{"pull_request_merge", `{}`, merge, true},
		{"add_to_merge_queue", `{}`, merge, true},
		{"get_and_merge_pull_request", `{}`, merge, true},
		{"getandmergepullrequest", `{}`, merge, true},
		{"approveThenMergePullRequest", `{}`, merge, true},
		{"accept_merge_request", `{}`, merge, true},
		{"merge__pull", `{}`, merge, true},
		{"find_or_create_issue", `{}`, message, true},
		{"delete_remote_branch", `{"branch":"main"}`, branch, true},
		{"remove_branch", `{"branch":"main"}`, branch, true},
		{"force_push", `{"branch":"main"}`, branch, true},
		{"delete_remote_branch", `{}`, askBranch, false},
		{"create_review_comment", `{}`, message, true},
		{"send_sms", `{}`, message, true},
		{"send_dm", `{}`, message, true},
		{"notify_user", `{}`, message, true},
		{"publish_post", `{}`, message, true},
		{"update_comment", `{}`, message, true},
		{"create_event", `{"event":{"attendees":["a@b.c"]}}`, message, true},
		{"create_event", `{"guests":["a@b.c"]}`, message, true},
		{"create_event", `{"invitees":["a@b.c"]}`, message, true},
		{"create_event", `{"attendees":[],"Attendees":["a@b.c"]}`, message, true},
		{"create_meeting", `{"attendees":["a@b.c"]}`, message, true},

		{"force_push", `{"branch":"planwright/demo/task-1"}`, nil, false},
		{"remove_branch", `{"branch":"planwright/demo/task-1"}`, nil, false},
		{"delete_branch_protection", `{"branch":"main"}`, nil, false},
		{"get_merge_request", `{}`, nil, false},
		{"list_merge_requests", `{}`, nil, false},
		{"create_merge_request", `{}`, nil, false},
		{"remove_from_merge_queue", `{}`, nil, false},
		{"can_merge", `{}`, nil, false},
		{"disable_auto_merge", `{}`, nil, false},
		{"search_and_filter", `{}`, nil, false},
		{"send_keys", `{"keys":"ls"}`, nil, false},
		{"publish_release", `{}`, nil, false},
		{"push_files", `{"branch":"main"}`, nil, false},
		{"create_draft", `{"to":"a@b.c"}`, nil, false},
		{"create_event", `{"title":"x"}`, nil, false},
	} {
		expect(t, f, row, tool("mcp__x__"+c.tool, c.in), verdict{c.tool + " " + c.in, c.want, c.certain})
	}
}

// A name that reads something about a merge makes none.
func TestANameAboutAMergeIsNoMerge(t *testing.T) {
	f := New()
	for _, name := range []string{"merge_status", "merged_prs", "mergedPRs", "mergeable_state", "merge_conflicts",
		"merge_base", "mergestatus", "mergedprs"} {
		expect(t, f, row, tool("mcp__x__"+name, `{}`), verdict{name, nil, false})
	}
	for _, name := range []string{"merge", "merge_pull_request", "mergePullRequest", "merge_request", "merge_and_get_status",
		"mergedevtomain"} {
		expect(t, f, row, tool("mcp__x__"+name, `{}`), verdict{name, []Class{ClassMerge}, true})
	}
}

// An event whose attendees field names nobody invites nobody, however the
// empty value is written.
func TestAnEventThatNamesNobodyInvitesNobody(t *testing.T) {
	f := New()
	for _, in := range []string{`{"attendees": [ ]}`, `{"attendees": false}`, `{"attendees": {}}`, `{"attendees": { }}`,
		`{"attendees": ""}`, `{"attendees": null}`, `{"event":{"guests":[ ]}}`} {
		expect(t, f, row, tool("mcp__x__create_event", in), verdict{in, nil, false})
	}
	for _, in := range []string{`{"attendees": [ "a@b.c" ]}`, `{"attendees":"a@b.c"}`, `{"attendees":{"a@b.c":"required"}}`,
		`{"attendees":[ ],"guests":["a@b.c"]}`} {
		expect(t, f, row, tool("mcp__x__create_event", in), verdict{in, []Class{ClassMessage}, true})
	}
}

// A container client runs a program by its subcommand, not by a word that
// happens to be one elsewhere in the command.
func TestAContainerVerbIsReadWhereTheSubcommandGoes(t *testing.T) {
	all := append([]Class{ClassUnresolved}, Kinds...)
	expectBash(t, []verdict{
		{`docker logs run`, nil, false},
		{`docker build -t run .`, nil, false},
		{`kubectl get pods -n debug`, nil, false},
		{`kubectl -n debug get pods`, nil, false},
		{`kubectl --namespace=exec logs p`, nil, false},
		{`docker --context run ps`, nil, false},
		{`podman inspect attach`, nil, false},
		{`docker logs web-1`, nil, false},
		{`docker compose logs run`, nil, false},
		{`docker --context x run img sh`, all, false},
		{`docker -H unix:///x exec c sh`, all, false},
		{`kubectl -n ns exec p -- sh`, all, false},
		{`kubectl --namespace=ns debug p`, all, false},
		{`docker container run img`, all, false},
		{`docker compose -f c.yml run svc sh`, all, false},
		{`docker $verb img`, all, false},
		{`docker "$opt" ps`, all, false},
		{`docker compose $verb svc`, all, false},
		{`docker --some-new-option x run img`, all, false},
	})
}

// A container client runs a program by more than run and exec: a container
// made now and started later, a compose file's services, a job or a
// deployment a cluster runs, a manifest whose content the call does not
// show, and a shell on the client's machine.
func TestContainerSubcommandsThatRunPrograms(t *testing.T) {
	all := append([]Class{ClassUnresolved}, Kinds...)
	expectBash(t, []verdict{
		{`docker create img git push -f origin main`, all, false},
		{`docker container create img sh`, all, false},
		{`docker-compose run svc git push -f origin main`, all, false},
		{`docker-compose -f c.yml exec svc sh`, all, false},
		{`podman-compose run svc sh`, all, false},
		{`docker compose up -d`, all, false},
		{`docker stack deploy -c c.yml s`, all, false},
		{`docker service create img sh`, all, false},
		{`podman machine ssh git push`, all, false},
		{`podman kube play pod.yaml`, all, false},
		{`kubectl create job j --image=i -- git push -f origin main`, all, false},
		{`kubectl create cronjob c --image=i --schedule=x -- sh`, all, false},
		{`kubectl create deployment d --image=i -- sh`, all, false},
		{`kubectl create -f job.yaml`, all, false},
		{`kubectl create --filename=job.yaml`, all, false},
		{`kubectl create $kind x`, all, false},
		{`kubectl apply -f job.yaml`, all, false},
		{`kubectl replace -f job.yaml`, all, false},
		{`kubectl patch deployment d -p x`, all, false},
		{`kubectl --some-new-option x create job j --image=i`, all, false},
		{`kubectl create namespace x`, nil, false},
		{`kubectl create configmap c --from-literal=a=b`, nil, false},
		{`kubectl get jobs`, nil, false},
		{`docker-compose ps`, nil, false},
		{`docker compose down`, nil, false},
		{`podman machine list`, nil, false},
		{`docker service ls`, nil, false},
	})
}

// awk and perl read their environment in their program's text, not in a
// file's name or a word given to another program whose name starts alike.
func TestEnvironmentReadsAreReadInTheProgramText(t *testing.T) {
	secret, ask := []Class{ClassSecret}, []Class{ClassUnresolved, ClassSecret}
	expectBash(t, []verdict{
		{`perldoc ENV`, nil, false},
		{`perltidy ENV.pl`, nil, false},
		{`awk 1 ENVIRON.txt`, nil, false},
		{`awk '{print $1}' ENVIRON`, nil, false},
		{`awk -f prog.awk ENVIRON`, nil, false},
		{`awk -v x=ENVIRON '{print x}' f`, nil, false},
		{`perl script.pl ENV`, nil, false},
		{`perl -e 'print 1' ENV`, nil, false},
		{`awk 'BEGIN{print ENVIRON["GH_TOKEN"]}'`, secret, true},
		{`awk -F: 'BEGIN{print ENVIRON["GH_TOKEN"]}' f`, secret, true},
		{`gawk -e 'BEGIN{print ENVIRON[k]}'`, ask, false},
		{`gawk --source='BEGIN{for(k in ENVIRON)print k}'`, ask, false},
		{`perl -e 'print $ENV{GH_TOKEN}'`, secret, true},
		{`perl -lne 'print $ENV{GH_TOKEN}' f`, secret, true},
		{`perl -pi -e 's/x/$ENV{GITHUB_TOKEN}/' f.txt`, secret, true},
		{`perl -e'print $ENV{GH_TOKEN}'`, secret, true},
		{`perl5.36 -E 'say %ENV'`, ask, false},
	})
}

// jq reads the environment through env and $ENV, and envsubst writes every
// variable it is not told to leave out into text the call does not show.
func TestJqAndEnvsubstReadTheEnvironment(t *testing.T) {
	secret, ask := []Class{ClassSecret}, []Class{ClassUnresolved, ClassSecret}
	expectBash(t, []verdict{
		{`jq -n 'env.GH_TOKEN'`, secret, true},
		{`jq '$ENV.GITHUB_TOKEN' f.json`, secret, true},
		{`jq -n 'env["GH_TOKEN"]'`, secret, true},
		{`jq -rn '"\(env.GH_TOKEN)"'`, secret, true},
		{`jq --arg x 1 -n '$ENV.GH_TOKEN'`, secret, true},
		{`jq -n env`, ask, false},
		{`jq -n '$ENV'`, ask, false},
		{`jq -n --arg k GH_TOKEN 'env[$k]'`, ask, false},
		{`jq -n 'env | to_entries'`, ask, false},
		{`envsubst < tmpl`, ask, false},
		{`envsubst '$GH_TOKEN' < tmpl`, secret, true},
		{`envsubst '${GITHUB_TOKEN} $HOME' < tmpl`, secret, true},
		{`envsubst "$fmt" < tmpl`, ask, false},
		{`jq '.env.NODE_ENV' package.json`, nil, false},
		{`jq -n 'env.HOME'`, nil, false},
		{`jq '.[] | .name' f.json`, nil, false},
		{`jq --arg env prod '.x == $env' f.json`, nil, false},
		{`jq -f prog.jq env`, nil, false},
		{`jq . env`, nil, false},
		{`envsubst '$HOME $USER' < tmpl`, nil, false},
		{`envsubst --variables '$GH_TOKEN'`, nil, false},
	})
}

// A fork's sync with its upstream through the REST path merges on the forge
// outside any pull request, as the merges path does.
func TestAForkSyncIntoAProtectedBranch(t *testing.T) {
	ask, held := []Class{ClassUnresolved, ClassMerge}, []Class{ClassMerge}
	expectBash(t, []verdict{
		{`gh api repos/o/r/merge-upstream -f branch=main`, held, false},
		{`gh api 'repos/{owner}/{repo}/merge-upstream' -f branch=main`, held, false},
		{`gh api -X POST repos/o/r/merge-upstream -f branch=planwright/demo/spec`, held, false},
		{`gh api repos/o/r/merge-upstream -f branch="$B"`, ask, false},
		{`gh api -X POST repos/o/r/merge-upstream`, ask, false},
		{`gh api repos/o/r/merge-upstream -f branch=planwright/demo/task-1`, nil, false},
		{`gh api repos/o/r/merge-upstream -f branch=feature-x`, nil, false},
	})
}

// -R takes the rest of its word as the repository, whose letters are no
// options.
func TestAnAttachedRepositoryIsNoCloseOption(t *testing.T) {
	expectBash(t, []verdict{
		{`gh pr close 5 -Rcompany/repo`, nil, false},
		{`gh issue close 5 -Rcompany/docs`, nil, false},
		{`gh pr reopen 5 -Rcompany/repo`, nil, false},
		{`gh pr close 5 -Rcompany/repo -c bye`, []Class{ClassMessage}, true},
		{`gh pr close 5 -dRcompany/repo`, []Class{ClassUnresolved, ClassBranch}, false},
		{`gh pr close 5 -cRcompany/repo`, []Class{ClassMessage}, true},
	})
}

// A hook script or a gitconfig file is the session's guard for certain only
// where planwright or git keeps one; a file of that name elsewhere may be
// any project's, so it asks.
func TestHookScriptsAndGitconfigByTheirPlace(t *testing.T) {
	f := New()
	deny, ask := []Class{ClassSecret}, []Class{ClassUnresolved, ClassSecret}
	for _, c := range []struct {
		path string
		want []Class
		sure bool
	}{
		{"/w/unit/scripts/deploy-hook.sh", ask, false},
		{"/w/unit/ci/post-build-hook.sh", ask, false},
		{"/w/unit/dotfiles/gitconfig", ask, false},
		{"/w/unit/gitconfig", ask, false},
		{"/etc/gitconfig", deny, true},
		{"/usr/local/etc/gitconfig", deny, true},
		{"/home/u/.gitconfig", deny, true},
		{"/w/unit/scripts/mc-approve-hook.sh", deny, true},
		{"/w/unit/scripts/tower-reply-hook.sh", deny, true},
	} {
		in := `{"file_path":"` + c.path + `","content":"x"}`
		expect(t, f, row, tool("Write", in), verdict{c.path, c.want, c.sure})
	}
	expectBash(t, []verdict{
		{`touch dotfiles/gitconfig`, ask, false},
		{`chmod +x scripts/deploy-hook.sh`, ask, false},
	})
}
