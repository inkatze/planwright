package harness

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// root stands for the installed tree in the process tables below; at gives it
// a directory of its own, reached through a link as an installed one may be.
const root = "/opt/pw"

func at(t *testing.T) func(table) (string, table) {
	t.Helper()
	dir := t.TempDir()
	link := filepath.Join(t.TempDir(), "plugin")
	if err := os.Symlink(dir, link); err != nil {
		t.Fatal(err)
	}
	return func(p table) (string, table) {
		for id, proc := range p {
			proc.Command = strings.ReplaceAll(proc.Command, root+"/", link+"/")
			p[id] = proc
		}
		return dir, p
	}
}

// table is a process table: each process's parent and command line, by id.
type table map[int]Process

func (t table) read(pid int) (Process, error) {
	p, ok := t[pid]
	if !ok {
		return Process{}, errors.New("no such process")
	}
	return p, nil
}

// started is the chain the harness makes for a hook: the launcher runs the
// core below a copy of itself, the entry script runs the launcher from a
// subshell.
func started() table {
	return table{
		60: {50, "/data/core/1.0.0/linux-amd64/planwright hook posttooluse"},
		50: {45, "/bin/sh /opt/pw/scripts/../libexec/planwright hook posttooluse"},
		45: {40, "/bin/sh /opt/pw/scripts/../libexec/planwright hook posttooluse"},
		40: {30, "/bin/sh /opt/pw/scripts/core-shadow-hook.sh posttooluse"},
		30: {20, `/bin/sh -c "${CLAUDE_PLUGIN_ROOT}"/scripts/core-shadow-hook.sh posttooluse`},
		20: {1, "claude -p --input-format stream-json"},
	}
}

func TestAHookTheHarnessStartedIsKnown(t *testing.T) {
	placed := at(t)
	for name, change := range map[string]func(table){
		"as registered": func(table) {},
		// A shell may replace itself with the last command it is given.
		"the shell replaced itself": func(p table) { delete(p, 30); p[40] = Process{20, p[40].Command} },
		"bash as the shell": func(p table) {
			p[40] = Process{30, "/bin/bash /opt/pw/scripts/core-shadow-hook.sh posttooluse"}
		},
		"an installed harness by its path": func(p table) { p[20] = Process{1, "/home/u/.local/bin/claude --resume"} },
		"a harness on node":                func(p table) { p[20] = Process{1, "node /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js"} },
	} {
		p := started()
		change(p)
		dir, p := placed(p)
		if err := StartedHook(60, dir, "posttooluse", p.read); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestAnyOtherStartIsRefused(t *testing.T) {
	placed := at(t)
	for name, change := range map[string]func(table){
		"no harness above": func(p table) { p[20] = Process{1, "/usr/sbin/cron"} },
		"no parent left":   func(p table) { p[30] = Process{1, p[30].Command} },
		"another command line": func(p table) {
			p[30] = Process{20, `/bin/bash -c eval 'x | /opt/pw/scripts/core-shadow-hook.sh posttooluse'`}
		},
		"more than the entry": func(p table) { p[30] = Process{20, p[30].Command + "; true"} },
		"a program between":   func(p table) { p[30] = Process{20, "python3 run.py"} },
		"no entry script":     func(p table) { p[45] = Process{30, p[45].Command} },
		"no launcher":         func(p table) { p[60] = Process{40, p[60].Command} },
		"another event":       func(p table) { p[40] = Process{30, "/bin/sh /opt/pw/scripts/core-shadow-hook.sh pretooluse"} },
		"another tree":        func(p table) { p[40] = Process{30, "/bin/sh /tmp/x/scripts/core-shadow-hook.sh posttooluse"} },
		"a process gone":      func(p table) { delete(p, 45) },
	} {
		p := started()
		change(p)
		dir, p := placed(p)
		if err := StartedHook(60, dir, "posttooluse", p.read); !errors.Is(err, ErrNotHarness) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestAChainPastTheBoundIsRefused(t *testing.T) {
	dir := t.TempDir()
	loop := func(int) (Process, error) {
		return Process{50, "/bin/sh " + dir + "/scripts/../libexec/planwright hook posttooluse"}, nil
	}
	if err := StartedHook(60, dir, "posttooluse", loop); !errors.Is(err, ErrNotHarness) {
		t.Errorf("an endless chain: %v", err)
	}
}

func TestReadGivesThisProcess(t *testing.T) {
	p, err := Read(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if p.Parent != os.Getppid() || !strings.Contains(p.Command, "harness.test") {
		t.Errorf("read %+v, want the parent %d and this test's command", p, os.Getppid())
	}
}
