// Package harness tells how the running hook was started: whether the
// processes above it are the ones the harness makes for the registered hook
// command.
package harness

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// ErrNotHarness is a hook the harness is not seen to have started.
var ErrNotHarness = errors.New("the harness is not seen to have started this hook")

// Process is one process: its parent, and its command line with the
// arguments joined by single spaces, all that every platform gives.
type Process struct {
	Parent  int
	Command string
}

// maxChain is more processes than the registered command ever makes.
const maxChain = 16

var (
	shell = regexp.MustCompile(`^(?:/\S*/)?(?:sh|bash|dash) `)
	// harnessed is the harness itself: its executable, or its script on node.
	harnessed = regexp.MustCompile(`^(?:/.*/)?claude(?: |$)|^(?:/\S*/)?node .*/claude[^/ ]*/`)
)

// tree is the directory a command line runs script from, "" where it runs
// anything else.
func tree(run, script string) string {
	dir, ok := strings.CutSuffix(run, script)
	if !ok || !filepath.IsAbs(dir) {
		return ""
	}
	return dir
}

// sameDir reports whether two paths are one directory, through their links.
func sameDir(a, b string) bool {
	fa, err := os.Stat(a)
	if err != nil {
		return false
	}
	fb, err := os.Stat(b)
	return err == nil && os.SameFile(fa, fb)
}

// StartedHook refuses unless the process pid runs under the launcher, the
// launcher under the entry script, both of the tree at root, and that directly
// under the harness or under the shell it gave the registered command.
func StartedHook(pid int, root, event string, read func(int) (Process, error)) error {
	refuse := func(why string) error { return fmt.Errorf("%w: %s", ErrNotHarness, why) }
	launcher := "/libexec/planwright hook " + event
	entry := "/scripts/core-shadow-hook.sh " + event
	registered := `-c "${CLAUDE_PLUGIN_ROOT}"/scripts/core-shadow-hook.sh ` + event

	p, err := read(pid)
	if err != nil {
		return refuse("the hook's own process cannot be read")
	}
	// Each step up is the same link again (a subshell) or the next one.
	const (
		atCore = iota
		atLauncher
		atEntry
		atShell
	)
	at := atCore
	for range maxChain {
		if p.Parent <= 1 {
			return refuse("its parents end before the harness")
		}
		if p, err = read(p.Parent); err != nil {
			return refuse("a parent process cannot be read")
		}
		run := shell.ReplaceAllString(p.Command, "")
		if run == p.Command {
			if at >= atEntry && harnessed.MatchString(p.Command) {
				return nil
			}
			return refuse("another program is above it")
		}
		run = strings.Replace(run, "/scripts/../libexec/", "/libexec/", 1)
		switch {
		case at <= atLauncher && sameDir(tree(run, launcher), root):
			at = atLauncher
		case (at == atLauncher || at == atEntry) && sameDir(tree(run, entry), root):
			at = atEntry
		case run == registered && at == atEntry:
			at = atShell
		default:
			return refuse("a shell above it runs another command")
		}
	}
	return refuse("it has more parents than the registered command makes")
}
