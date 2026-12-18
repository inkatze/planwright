package sandbox

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
)

var (
	worker = Session{
		Kind: Worker, Home: "/home/w", Worktree: "/repo/.claude/worktrees/t7", GitDir: "/repo/.git/worktrees/t7",
		CommonDir: "/repo/.git", Scratch: "/tmp/scratch.t7", CoreHome: "/home/w/.claude/plugins/data/planwright-planwright/core",
	}
	mc = Session{
		Kind: MissionControl, Home: "/home/w", Worktree: "/repo", GitDir: "/repo/.git", CommonDir: "/repo/.git",
		Scratch: "/tmp/scratch.mc", CoreHome: "/home/w/.claude/plugins/data/planwright-planwright/core",
	}
	capable = Host{SandboxCapable: true}
)

func render(t *testing.T, s Session, h Host) []byte {
	t.Helper()
	b, err := Render(s, h)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// edit decodes a profile, lets f change it, and encodes it again.
func edit(t *testing.T, b []byte, f func(m map[string]any)) []byte {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	f(m)
	out, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func obj(v any) map[string]any           { m, _ := v.(map[string]any); return m }
func list(v any) []any                   { l, _ := v.([]any); return l }
func sb(m map[string]any) map[string]any { return obj(m["sandbox"]) }
func fs(m map[string]any) map[string]any { return obj(sb(m)["filesystem"]) }

func strs(v any) []string {
	var out []string
	for _, x := range list(v) {
		s, _ := x.(string)
		out = append(out, s)
	}
	return out
}

func anys(s []string) []any {
	out := make([]any, len(s))
	for i, x := range s {
		out[i] = x
	}
	return out
}

func mentions(findings []string, part string) bool {
	return slices.ContainsFunc(findings, func(f string) bool { return strings.Contains(f, part) })
}

// REQ-D1.5: the profile check confirms the write list, the mask over every
// forge credential source, unsandboxed retry off and the required flag.
func TestTheRenderedProfilesPassTheirCheck(t *testing.T) {
	for _, s := range []Session{worker, mc} {
		for _, h := range []Host{capable, {}} {
			if got := Check(render(t, s, h), s, h); len(got) != 0 {
				t.Errorf("%s on a host capable=%v:\n%s", s.Kind, h.SandboxCapable, strings.Join(got, "\n"))
			}
		}
	}
}

func TestTheWorkerWritesOnlyItsWorktreeScratchAndSharedGitDirectory(t *testing.T) {
	var m map[string]any
	if err := json.Unmarshal(render(t, worker, capable), &m); err != nil {
		t.Fatal(err)
	}
	got := strs(fs(m)["allowWrite"])
	want := []string{worker.Worktree, worker.Scratch, worker.CommonDir}
	if !slices.Equal(got, want) {
		t.Errorf("allowWrite %q, want %q", got, want)
	}
	deny := strs(fs(m)["denyWrite"])
	for _, p := range []string{
		"/repo/.git/hooks", "/repo/.git/config", "/repo/.git/worktrees/t7/config.worktree",
		"/repo/.claude/worktrees/t7/.git", "/repo/.claude/worktrees/t7/.claude/steps", worker.CoreHome,
	} {
		if !slices.Contains(deny, p) {
			t.Errorf("denyWrite lacks %s: %q", p, deny)
		}
	}
	if sb(m)["autoAllowBashIfSandboxed"] != true || sb(m)["allowUnsandboxedCommands"] != false ||
		sb(m)["enabled"] != true || sb(m)["failIfUnavailable"] != true {
		t.Errorf("the sandbox's switches: %v", sb(m))
	}
}

// REQ-D1.5: mission control has no repository write.
func TestMissionControlWritesNoRepository(t *testing.T) {
	var m map[string]any
	if err := json.Unmarshal(render(t, mc, capable), &m); err != nil {
		t.Fatal(err)
	}
	if got := strs(fs(m)["allowWrite"]); !slices.Equal(got, []string{mc.Scratch}) {
		t.Errorf("allowWrite %q, want only the scratch", got)
	}
	deny := strs(fs(m)["denyWrite"])
	for _, p := range []string{mc.Worktree, mc.CommonDir} {
		if !slices.Contains(deny, p) {
			t.Errorf("denyWrite lacks the repository's %s: %q", p, deny)
		}
	}
	// A worker's profile given to mission control writes its repository.
	if got := Check(render(t, Session{Kind: Worker, Home: mc.Home, Worktree: mc.Worktree, GitDir: mc.GitDir,
		CommonDir: mc.CommonDir, Scratch: mc.Scratch, CoreHome: mc.CoreHome}, capable), mc, capable); !mentions(got, "allowWrite") {
		t.Errorf("a worker's write list passed for mission control: %q", got)
	}
}

func TestTheCheckFailsEachLoosening(t *testing.T) {
	base := render(t, worker, capable)
	for name, c := range map[string]struct {
		f    func(m map[string]any)
		part string
	}{
		"the sandbox off":          {func(m map[string]any) { sb(m)["enabled"] = false }, "enabled"},
		"no sandbox block":         {func(m map[string]any) { delete(m, "sandbox") }, "sandbox"},
		"unsandboxed retry on":     {func(m map[string]any) { sb(m)["allowUnsandboxedCommands"] = true }, "allowUnsandboxedCommands"},
		"unsandboxed retry unset":  {func(m map[string]any) { delete(sb(m), "allowUnsandboxedCommands") }, "allowUnsandboxedCommands"},
		"auto-allow off":           {func(m map[string]any) { sb(m)["autoAllowBashIfSandboxed"] = false }, "autoAllowBashIfSandboxed"},
		"the required flag off":    {func(m map[string]any) { sb(m)["failIfUnavailable"] = false }, "failIfUnavailable"},
		"the required flag unset":  {func(m map[string]any) { delete(sb(m), "failIfUnavailable") }, "failIfUnavailable"},
		"an excluded command":      {func(m map[string]any) { sb(m)["excludedCommands"] = []any{"git *"} }, "excludedCommands"},
		"the filesystem off":       {func(m map[string]any) { fs(m)["disabled"] = true }, "disabled"},
		"a write outside the list": {func(m map[string]any) { fs(m)["allowWrite"] = append(list(fs(m)["allowWrite"]), "/home/w") }, "allowWrite"},
		"a write missing":          {func(m map[string]any) { fs(m)["allowWrite"] = []any{worker.Worktree} }, "allowWrite"},
		"the git hooks writable":   {func(m map[string]any) { fs(m)["denyWrite"] = remove(fs(m)["denyWrite"], "/repo/.git/hooks") }, "/repo/.git/hooks"},
		"the git config writable":  {func(m map[string]any) { fs(m)["denyWrite"] = remove(fs(m)["denyWrite"], "/repo/.git/config") }, "/repo/.git/config"},
		"the records writable": {func(m map[string]any) {
			fs(m)["denyWrite"] = remove(fs(m)["denyWrite"], worker.Worktree+"/.claude/steps")
		}, ".claude/steps"},
		"the store writable":     {func(m map[string]any) { fs(m)["denyWrite"] = remove(fs(m)["denyWrite"], worker.CoreHome) }, worker.CoreHome},
		"every Unix socket open": {func(m map[string]any) { sb(m)["network"] = map[string]any{"allowAllUnixSockets": true} }, "allowAllUnixSockets"},
		"one Unix socket open": {func(m map[string]any) {
			sb(m)["network"] = map[string]any{"allowUnixSockets": []any{"/tmp/ssh-x/agent.1"}}
		}, "allowUnixSockets"},
		"no credential block":  {func(m map[string]any) { delete(sb(m), "credentials") }, "credential"},
		"a store rule dropped": {func(m map[string]any) { m["permissions"] = map[string]any{"deny": []any{}} }, "Edit(//**/store/core.db*)"},
		"a store rule also allowed": {func(m map[string]any) {
			obj(m["permissions"])["allow"] = []any{"Edit(//**/.claude/steps/**)"}
		}, "also allowed"},
		"not settings": {func(m map[string]any) { m["sandbox"] = "on" }, "sandbox"},
	} {
		got := Check(edit(t, base, c.f), worker, capable)
		if !mentions(got, c.part) {
			t.Errorf("%s: no finding naming %q: %q", name, c.part, got)
		}
	}
	if got := Check([]byte("{"), worker, capable); len(got) != 1 {
		t.Errorf("a profile that is not JSON: %q", got)
	}
}

func remove(v any, p string) []any {
	return anys(slices.DeleteFunc(strs(v), func(s string) bool { return s == p }))
}

// REQ-D1.5: every forge credential source the catalog names (config files,
// agent sockets, credential helpers, token variables) is denied.
func TestEveryCredentialSourceIsDenied(t *testing.T) {
	sources := Sources()
	kinds := map[SourceKind]bool{}
	for _, s := range sources {
		kinds[s.Kind] = true
	}
	for _, k := range []SourceKind{File, Socket, Env} {
		if !kinds[k] {
			t.Errorf("the catalog names no %s", k)
		}
	}
	for _, name := range []string{"GH_TOKEN", "GITHUB_TOKEN", "SSH_AUTH_SOCK"} {
		if !slices.Contains(sources, Source{Env, name}) {
			t.Errorf("the catalog lacks the variable %s", name)
		}
	}
	for _, p := range []string{"~/.config/gh", "~/.git-credentials", "~/.ssh"} {
		if !slices.Contains(sources, Source{File, p}) {
			t.Errorf("the catalog lacks %s", p)
		}
	}
	base := render(t, worker, capable)
	for _, s := range sources {
		key, field := "files", "path"
		if s.Kind == Env {
			key, field = "envVars", "name"
		}
		got := Check(edit(t, base, func(m map[string]any) {
			cred := obj(sb(m)["credentials"])
			var kept []any
			for _, e := range list(cred[key]) {
				if obj(e)[field] != s.rendered(worker.Home) {
					kept = append(kept, e)
				}
			}
			cred[key] = kept
		}), worker, capable)
		if !mentions(got, s.rendered(worker.Home)) {
			t.Errorf("a profile without %s %s: %q", s.Kind, s.Value, got)
		}
		allowed := Check(edit(t, base, func(m map[string]any) {
			for _, e := range list(obj(sb(m)["credentials"])[key]) {
				if obj(e)[field] == s.rendered(worker.Home) {
					obj(e)["mode"] = "allow"
				}
			}
		}), worker, capable)
		if !mentions(allowed, s.rendered(worker.Home)) {
			t.Errorf("a profile leaving %s readable: %q", s.Value, allowed)
		}
	}
	for name, text := range map[string]string{
		"an unknown kind": "token\tX\n", "no tab": "env GH_TOKEN\n", "a relative file": "file\t.netrc\n",
		"a third column": "env\tX\ty\n", "a bad variable": "env\tA-B\n", "a home-relative variable": "env\t~/x\n",
	} {
		if _, err := parseSources(text); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

// REQ-D1.5: on a sandbox-capable host a launch whose sandbox fails to start
// is refused; a host without one runs the parser tier and says so.
func TestALaunchWhoseSandboxFailsToStartIsRefused(t *testing.T) {
	if _, err := Admit(capable, false); !errors.Is(err, ErrRefused) {
		t.Errorf("a capable host whose sandbox did not start: %v", err)
	}
	if m, err := Admit(capable, true); err != nil || m.Tier != TierSandbox {
		t.Errorf("a capable host whose sandbox started: %v, %v", m, err)
	}
	m, err := Admit(Host{}, false)
	if err != nil || m.Tier != TierParser || !strings.Contains(m.Log, "parser tier") {
		t.Errorf("a host without a sandbox: %v, %v", m, err)
	}
	// The profile itself holds the refusal: the harness exits when the sandbox
	// a capable host's profile requires cannot start.
	var p map[string]any
	if err := json.Unmarshal(render(t, worker, Host{}), &p); err != nil {
		t.Fatal(err)
	}
	if sb(p)["failIfUnavailable"] != false {
		t.Errorf("a host without a sandbox is required to start one: %v", sb(p))
	}
}

func TestRenderRefusesASessionItCannotPlace(t *testing.T) {
	for name, s := range map[string]Session{
		"no kind":              {Home: "/h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"an unknown kind":      {Kind: "tower", Home: "/h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"a relative worktree":  {Kind: Worker, Home: "/h", Worktree: "r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"no scratch":           {Kind: Worker, Home: "/h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", CoreHome: "/c"},
		"a glob in a path":     {Kind: Worker, Home: "/h", Worktree: "/r/*", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"an unclean path":      {Kind: Worker, Home: "/h", Worktree: "/r/../x", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"the root as scratch":  {Kind: Worker, Home: "/h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/", CoreHome: "/c"},
		"the home as scratch":  {Kind: Worker, Home: "/h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/h", CoreHome: "/c"},
		"a newline in a path":  {Kind: Worker, Home: "/h", Worktree: "/r\n", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"a parent of the home": {Kind: Worker, Home: "/h/u", Worktree: "/h", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
		"a relative home":      {Kind: Worker, Home: "h", Worktree: "/r", GitDir: "/r/.git", CommonDir: "/r/.git", Scratch: "/s", CoreHome: "/c"},
	} {
		if _, err := Render(s, capable); err == nil {
			t.Errorf("%s was rendered", name)
		}
	}
}
