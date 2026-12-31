package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
)

// The installed plugin whole: the built executable behind the shipped
// launcher, asked by the panel's own script set to the core's lines.
func TestThePanelsScriptShowsWhatTheBuiltCoreReads(t *testing.T) {
	p := newPlugins(t)
	root := p.roots["1.0.0"]
	scripts := filepath.Join(root, "scripts")
	if err := os.Remove(scripts); err != nil {
		t.Fatal(err)
	}
	if err := os.CopyFS(scripts, os.DirFS(filepath.Join(repo(t), "scripts"))); err != nil {
		t.Fatal(err)
	}
	panel := filepath.Join(scripts, "mc-panel.sh")
	shipped, err := os.ReadFile(panel)
	if err != nil {
		t.Fatal(err)
	}
	set := bytes.Replace(shipped, []byte("\nLINES_FROM=shell\n"), []byte("\nLINES_FROM=core\n"), 1)
	if bytes.Equal(set, shipped) {
		t.Fatal("the script has no line LINES_FROM=shell")
	}
	writeFile(t, panel, string(set))
	overlay := t.TempDir()
	writeFile(t, filepath.Join(overlay, "planwright.yml"), "mission_control_programs: [alpha]\n")
	env := append(slices.Clone(p.env), "PLANWRIGHT_ADOPTER_OVERLAY="+overlay, "PLANWRIGHT_FLEET_STATE_DIR="+t.TempDir(), storeOverride+"="+p.store)
	read := regexp.MustCompile(` · read [0-9]{1,2} [A-Z][a-z]{2} [0-9]{2}:[0-9]{2}`)
	ask := func(verb string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "/bin/bash", panel, verb, "--program", "alpha")
		var errw strings.Builder
		cmd.Env, cmd.Dir, cmd.Stderr = env, p.dir, &errw
		out, err := cmd.Output()
		if err != nil {
			t.Fatalf("%s: %v\n%s", verb, err, errw.String())
		}
		return read.ReplaceAllString(string(out), "")
	}
	core := func() []string {
		t.Helper()
		var rows []string
		for row := range strings.Lines(ask("digest")) {
			if strings.HasPrefix(row, "core") {
				rows = append(rows, strings.TrimSuffix(row, "\n"))
			}
		}
		return rows
	}

	s := p.open(t)
	for slice, code := range map[string]string{sessions.Slice.Name: sessions.Code, records.Slice.Name: records.Code} {
		if err := s.UpdateSwitch(t.Context(), slice, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: store.SwitchOn, Version: "code " + code}, nil
		}); err != nil {
			t.Fatal(err)
		}
	}
	self, err := proc.System{}.Read(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Register(t.Context(), store.Session{ID: "w1", Type: call.HeadlessWorker, Program: "alpha", Unit: "alpha:1"}, store.Launch{},
		store.Registration{}, &store.Process{ID: self.ID, PGID: self.PID, Root: root}); err != nil {
		t.Fatal(err)
	}
	if err := s.OpenAsk(t.Context(), store.Ask{ID: "q", Session: "w1", Question: []byte(`{"question":"May the docs move?"}`)}); err != nil {
		t.Fatal(err)
	}
	if got, want := core(), []string{
		"core\tok",
		"core-line\twaiting\tA question for you, from A task of the alpha spec: May the docs move?",
		"core-line\tunknown\tready\tWhich pull requests are ready to merge is not on record, so one may wait for you",
		"core-line\tunit\tA task of the alpha spec: what it is doing is unknown",
	}; !slices.Equal(got, want) {
		t.Errorf("the digest holds\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	if got, want := ask("line"), "mission control alpha: something waits on you, and whether anything else waits on you is unknown, rung -\n"; got != want {
		t.Errorf("the line says %q, want %q", got, want)
	}
	if got, want := ask("text"), `mission control alpha
waiting on you:
  A question for you, from A task of the alpha spec: May the docs move?
ready to merge:
  Which pull requests are ready to merge is not on record, so one may wait for you
in progress:
  A task of the alpha spec: what it is doing is unknown
rung: - (no budget computed yet)
`; got != want {
		t.Errorf("the text panel says\n%s\nwant\n%s", got, want)
	}

	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(p.store, p.store+"-gone"); err != nil {
		t.Fatal(err)
	}
	if got, want := core(), []string{"core\tunread\tplanwright's own records are not on this machine yet"}; !slices.Equal(got, want) {
		t.Errorf("with no store the digest holds %q, want %q", got, want)
	}
}

func TestThePanelCommandReadsTheNamedStore(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		dir  string
		rows []string
		rc   int
	}{
		// A store no switch is on in keeps none of these records whole.
		{dir, []string{"format\t1", "unknown\twaiting", "unknown\twaiting", "unknown\tready", "unknown\tunit"}, exitOK},
		{filepath.Join(dir, "none"), nil, 3},
	} {
		var out, errw bytes.Buffer
		rc := run(t.Context(), []string{"panel", "--program", "alpha", "--store", c.dir}, fixed, &out, &errw)
		var rows []string
		for row := range strings.Lines(out.String()) {
			f := strings.Split(strings.TrimSuffix(row, "\n"), "\t")
			rows = append(rows, strings.Join(f[:min(len(f), 2)], "\t"))
		}
		if rc != c.rc || strings.Join(rows, "\n") != strings.Join(c.rows, "\n") {
			t.Errorf("panel of %s exits %d and prints %q (%s)", c.dir, rc, out.String(), errw.String())
		}
	}
}
