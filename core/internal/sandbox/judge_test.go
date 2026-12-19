package sandbox

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

// shell is a Bash call in dir, its write targets resolved to themselves, as
// the hook resolves a target with no link on the way.
func shell(t *testing.T, dir, command string) call.Call {
	t.Helper()
	in, err := json.Marshal(map[string]string{"command": command})
	if err != nil {
		t.Fatal(err)
	}
	return floor.Resolve(call.Call{Tool: "Bash", Input: in, Cwd: dir}, func(p string) (string, bool) { return p, true })
}

func fileTool(t *testing.T, tool, path string) call.Call {
	t.Helper()
	in, err := json.Marshal(map[string]string{"file_path": path, "content": "x"})
	if err != nil {
		t.Fatal(err)
	}
	return floor.Resolve(call.Call{Tool: tool, Input: in, Cwd: "/"}, func(p string) (string, bool) { return p, true })
}

func TestCovers(t *testing.T) {
	for typ, want := range map[string]Kind{
		call.HeadlessWorker: Worker, call.TmuxSession: Worker, call.Subagent: Worker,
		call.MissionControl: MissionControl, call.Tower: "", "": "", "operator": "",
	} {
		got, ok := Covers(typ)
		if got != want || ok != (want != "") {
			t.Errorf("Covers(%q) = %q, %v; want %q", typ, got, ok, want)
		}
	}
}

func TestJudgesOnlyShellAndFileTools(t *testing.T) {
	for tool, want := range map[string]bool{
		"Bash": true, "Write": true, "Edit": true, "MultiEdit": true, "NotebookEdit": true,
		"Read": false, "Grep": false, "AskUserQuestion": false, "Monitor": false, "mcp__x__y": false,
	} {
		if Judges(tool) != want {
			t.Errorf("Judges(%q) = %v, want %v", tool, !want, want)
		}
	}
}

// REQ-D1.5 (Task 7.1's shadow record): the profile runs every shell call of
// a session it covers, sandboxed and with no prompt; a write the OS would
// refuse inside it is named, never taken as the call refused, since the rest
// of the command still runs.
func TestAWorkersShellCallsRunSandboxed(t *testing.T) {
	for _, c := range []struct {
		name, command string
		refused       []string
	}{
		{"a build in the worktree", "make test", nil},
		{"a write in the worktree", "echo x > out.txt", nil},
		{"a write in scratch", "echo x > /tmp/scratch.t7/a", nil},
		{"a write outside", "echo x > /etc/motd", []string{"/etc/motd"}},
		{"a write to a sibling's git directory", "echo x > /repo/.git/worktrees/t8/HEAD", []string{"/repo/.git/worktrees/t8/HEAD"}},
		{"a write in the core's data home", "echo x > /srv/core/x", []string{"/srv/core/x"}},
		{"two writes, one refused", "echo x > a.txt; echo y > /etc/motd", []string{"/etc/motd"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			s := worker
			s.CoreHome = "/srv/core"
			v := Judge(s, shell(t, worker.Worktree, c.command))
			if v.Outcome != Allow || len(v.Refused) != len(c.refused) {
				t.Fatalf("Judge = %+v, want an allow refusing %q", v, c.refused)
			}
			for i, r := range c.refused {
				if !strings.HasSuffix(v.Refused[i], r) || !strings.Contains(v.Reason, v.Refused[i]) {
					t.Errorf("Judge = %+v, want %q refused and named", v, r)
				}
			}
		})
	}
}

// Mission control has no repository write: the sandbox would refuse its
// write in the checkout it runs in.
func TestMissionControlsRepositoryWriteIsRefused(t *testing.T) {
	if v := Judge(mc, shell(t, mc.Worktree, "echo x > notes.md")); v.Outcome != Allow || len(v.Refused) != 1 {
		t.Errorf("a mission-control repository write: %+v", v)
	}
	if v := Judge(mc, shell(t, mc.Worktree, "echo x > /tmp/scratch.mc/n")); v.Outcome != Allow || len(v.Refused) != 0 {
		t.Errorf("a mission-control scratch write: %+v", v)
	}
}

// A layout the hook cannot read whole is judged on what it read: a write it
// cannot place is not named refused.
func TestAnUnknownScratchRefusesNothingItCannotPlace(t *testing.T) {
	s := worker
	s.Scratch = ""
	if v := Judge(s, shell(t, s.Worktree, "echo x > /tmp/anywhere")); len(v.Refused) != 0 || !strings.Contains(v.Reason, "scratch") {
		t.Errorf("a write outside the worktree with no scratch known: %+v", v)
	}
	if v := Judge(s, shell(t, s.Worktree, "echo x > /repo/.git/worktrees/t8/HEAD")); len(v.Refused) != 1 {
		t.Errorf("a write the deny list holds, with no scratch known: %+v", v)
	}
	if v := Judge(Session{Kind: Worker}, shell(t, "/", "echo x > /etc/motd")); v.Outcome != Allow || len(v.Refused) != 0 {
		t.Errorf("a write with nothing of the layout known: %+v", v)
	}
}

// A write whose target is not resolved is not placed.
func TestAnUnresolvedTargetIsNotPlaced(t *testing.T) {
	in := json.RawMessage(`{"command":"echo x > /etc/motd"}`)
	if v := Judge(worker, call.Call{Tool: "Bash", Input: in, Cwd: worker.Worktree}); v.Outcome != Allow || len(v.Refused) != 0 {
		t.Errorf("an unresolved write: %+v", v)
	}
}

// The profile's file-tool rules hold the core's state: a file-tool write
// there is refused, and anywhere else the session's own settings decide.
func TestFileToolWrites(t *testing.T) {
	for _, c := range []struct {
		path string
		want Outcome
	}{
		{"/repo/.claude/worktrees/t7/main.go", None},
		{"/repo/.claude/worktrees/t7/.claude/steps/000001/001-x.rec", Deny},
		{"/home/w/.claude/plugins/data/planwright-planwright/core/store/core.db", Deny},
		{"/somewhere/store/decisions.jsonl", Deny},
		{"/home/w/.claude/plugins/cache/planwright/x/config/worker-settings.json", Deny},
		{"/elsewhere/moved-home/core/store/core.db-wal", Deny},
	} {
		v := Judge(worker, fileTool(t, "Write", c.path))
		if v.Outcome != c.want {
			t.Errorf("a Write to %s: %+v, want %s", c.path, v, c.want)
		}
	}
	moved := worker
	moved.CoreHome = "/elsewhere/moved-home"
	if v := Judge(moved, fileTool(t, "Edit", "/elsewhere/moved-home/bin/planwright")); v.Outcome != Deny {
		t.Errorf("an Edit inside a moved core home: %+v", v)
	}
}

// A session the profile does not cover is judged to decide nothing.
func TestAnUncoveredSessionDecidesNothing(t *testing.T) {
	if v := Judge(Session{}, shell(t, "/", "echo x > /etc/motd")); v.Outcome != None {
		t.Errorf("a session under no profile: %+v", v)
	}
	if v := Judge(worker, call.Call{Tool: "Read", Input: json.RawMessage(`{"file_path":"/etc/passwd"}`)}); v.Outcome != None {
		t.Errorf("a read: %+v", v)
	}
}

func TestRuleMatching(t *testing.T) {
	for _, c := range []struct {
		rule, path string
		want       bool
	}{
		{"Edit(~/.claude/plugins/data/*/core/**)", "/home/w/.claude/plugins/data/p/core/store/core.db", true},
		{"Edit(~/.claude/plugins/data/*/core/**)", "/home/w/.claude/plugins/data/p/q/core/x", false},
		{"Edit(~/.claude/plugins/data/*/core/**)", "/home/w/.claude/plugins/data/p/core", false},
		{"Edit(//**/store/core.db*)", "/a/b/store/core.db-shm", true},
		{"Edit(//**/store/core.db*)", "/store/core.db", true},
		{"Edit(//**/store/core.db*)", "/a/store/core.db/x", false},
		{"Edit(//**/.claude/steps/**)", "/r/.claude/steps/000001/a.rec", true},
		{"Edit(//**/session-records/*.record)", "/x/session-records/a.record", true},
		{"Edit(//**/session-records/*.record)", "/x/session-records/a/b.record", false},
		{"Edit(/relative/**)", "/relative/x", false},
		{"Read(//**)", "/x", false},
	} {
		if got := ruleHolds(c.rule, c.path, "/home/w"); got != c.want {
			t.Errorf("ruleHolds(%s, %s) = %v, want %v", c.rule, c.path, got, c.want)
		}
	}
}

// The hook reads a session's layout from the files git keeps, without
// running git: a linked worktree's git directory, the shared one, and every
// other linked worktree.
func TestDiscoverALinkedWorktree(t *testing.T) {
	root := t.TempDir()
	root, _ = filepath.EvalSymlinks(root)
	repo := filepath.Join(root, "repo")
	common := filepath.Join(repo, ".git")
	mk := func(p string) {
		if err := os.MkdirAll(p, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	put := func(p, body string) {
		mk(filepath.Dir(p))
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	wtA, wtB := filepath.Join(repo, ".claude", "worktrees", "a"), filepath.Join(root, "b")
	gdA, gdB := filepath.Join(common, "worktrees", "a"), filepath.Join(common, "worktrees", "b")
	mk(filepath.Join(common, "objects"))
	put(filepath.Join(wtA, ".git"), "gitdir: "+gdA+"\n")
	put(filepath.Join(gdA, "commondir"), "../..\n")
	put(filepath.Join(gdA, "gitdir"), filepath.Join(wtA, ".git")+"\n")
	put(filepath.Join(wtB, ".git"), "gitdir: "+gdB+"\n")
	put(filepath.Join(gdB, "commondir"), "../..\n")
	put(filepath.Join(gdB, "gitdir"), filepath.Join(wtB, ".git")+"\n")
	mk(filepath.Join(wtA, "sub", "dir"))

	s := Discover(filepath.Join(wtA, "sub", "dir"))
	if s.Worktree != wtA || s.GitDir != gdA || s.CommonDir != common {
		t.Fatalf("Discover = %+v", s)
	}
	if len(s.Siblings) != 1 || s.Siblings[0].GitDir != gdB || s.Siblings[0].Worktree != wtB {
		t.Errorf("siblings = %+v", s.Siblings)
	}
	p := Discover(repo)
	if p.Worktree != repo || p.GitDir != common || p.CommonDir != common || len(p.Siblings) != 2 {
		t.Errorf("Discover(primary) = %+v", p)
	}
	if o := Discover(root); o.Worktree != "" || o.GitDir != "" {
		t.Errorf("Discover outside any repository = %+v", o)
	}
}

// A pointer file the session replaced with a FIFO is skipped, never waited
// on for a writer: a sibling's work tree is left unread with its git
// directory still listed, and an unreadable commondir leaves the work
// tree's own git directory as the shared one.
func TestDiscoverSkipsAPlantedFIFO(t *testing.T) {
	for _, fifoCommon := range []bool{false, true} {
		root, _ := filepath.EvalSymlinks(t.TempDir())
		common := filepath.Join(root, "repo", ".git")
		wt, gd := filepath.Join(root, "a"), filepath.Join(common, "worktrees", "a")
		planted := filepath.Join(common, "worktrees", "planted")
		for _, d := range []string{wt, gd, planted} {
			if err := os.MkdirAll(d, 0o755); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(wt, ".git"), []byte("gitdir: "+gd+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		fifo := filepath.Join(planted, "gitdir")
		if fifoCommon {
			fifo = filepath.Join(gd, "commondir")
		} else if err := os.WriteFile(filepath.Join(gd, "commondir"), []byte("../..\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := syscall.Mkfifo(fifo, 0o600); err != nil {
			t.Fatal(err)
		}
		got := make(chan Session, 1)
		go func() { got <- Discover(wt) }()
		select {
		case s := <-got:
			switch {
			case fifoCommon && (s.Worktree != wt || s.CommonDir != gd || len(s.Siblings) != 0):
				t.Errorf("with a FIFO commondir, Discover = %+v", s)
			case !fifoCommon && (s.CommonDir != common || len(s.Siblings) != 1 || s.Siblings[0].GitDir != planted || s.Siblings[0].Worktree != ""):
				t.Errorf("with a FIFO sibling pointer, Discover = %+v", s)
			}
		case <-time.After(10 * time.Second):
			t.Fatalf("Discover waited on a planted FIFO (commondir %v)", fifoCommon)
		}
	}
}

// The hook's layout lists every sibling's git directory without reading
// its pointer, so a call costs no file per linked worktree; a launch's
// layout lists the same ones, reading each pointer for the sibling's work
// tree where it can.
func TestDiscoverGitDirsReadsNoSiblingPointer(t *testing.T) {
	root, _ := filepath.EvalSymlinks(t.TempDir())
	common := filepath.Join(root, "repo", ".git")
	wt, gd := filepath.Join(root, "a"), filepath.Join(common, "worktrees", "a")
	unread := filepath.Join(common, "worktrees", "b")
	for _, d := range []string{wt, gd, unread} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for p, body := range map[string]string{
		filepath.Join(wt, ".git"):       "gitdir: " + gd + "\n",
		filepath.Join(gd, "commondir"):  "../..\n",
		filepath.Join(unread, "gitdir"): "",
	} {
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if s := DiscoverGitDirs(wt); len(s.Siblings) != 1 || s.Siblings[0].GitDir != unread || s.Siblings[0].Worktree != "" {
		t.Errorf("DiscoverGitDirs siblings = %+v", s.Siblings)
	}
	if s := Discover(wt); len(s.Siblings) != 1 || s.Siblings[0].GitDir != unread || s.Siblings[0].Worktree != "" {
		t.Errorf("Discover siblings = %+v, want the same git directory with no work tree", s.Siblings)
	}
}
