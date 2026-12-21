// Package sandbox is the worker and mission-control sandbox profile: the
// settings that put a session's shell under the host's OS sandbox, writing
// only where its kind of session may, with every forge credential source
// hidden and no way back out of the sandbox. It renders a profile for one
// launch, checks any profile against what that launch needs, and admits a
// launch only where the sandbox the host can run has started.
package sandbox

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/credsrc"
)

// Kind is the kind of session a profile is for.
type Kind string

// The kinds of session that run under the sandbox.
const (
	Worker         Kind = "worker"
	MissionControl Kind = "mission-control"
)

// Host is what the host's capability row says of its sandbox.
type Host struct {
	SandboxCapable bool
}

// Session is where one launch's session lives. Every path is absolute, clean
// and already resolved, with no symbolic link in it: the profile compares
// paths as text, so a linked or aliased spelling of a sibling would escape
// the nesting refusal. For mission control the worktree is the repository
// checkout it runs in, which it may not write.
type Session struct {
	Kind Kind
	Home string
	// Worktree is the session's working tree.
	Worktree string
	// GitDir is the worktree's own git directory, CommonDir the git directory
	// every worktree of the repository shares.
	GitDir, CommonDir string
	Scratch           string
	// CoreHome is the core's data home, which holds the store.
	CoreHome string
	// Siblings are the repository's other worktrees at launch, none of whose
	// git directories the session may write.
	Siblings []Sibling
	// ConfigEnv holds the launch's values of the variables that move a forge
	// credential source (those credsrc.Movers lists), each set one.
	ConfigEnv map[string]string
}

// Sibling is another worktree of the session's repository: its working tree
// and its own git directory.
type Sibling struct {
	GitDir, Worktree string
}

// TierName names what decides a session's shell commands.
type TierName string

// The two ways a launch runs.
const (
	TierSandbox TierName = "sandbox"
	TierParser  TierName = "parser"
)

// Admission is how an admitted launch runs, and the line it logs.
type Admission struct {
	Tier TierName
	Log  string
}

// ErrRefused is returned for a launch the sandbox's absence refuses.
var ErrRefused = errors.New("the launch is refused")

// Admit admits a launch. On a host whose capability row says it can run the
// sandbox, a launch whose sandbox did not start is refused, never run
// without it. A host without one runs the parser tier, and the admission
// says so for the log.
func Admit(h Host, started bool) (Admission, error) {
	switch {
	case h.SandboxCapable && started:
		return Admission{Tier: TierSandbox, Log: "the session runs under the host's sandbox"}, nil
	case h.SandboxCapable:
		return Admission{}, fmt.Errorf("%w: the host can run the sandbox, and this launch's did not start", ErrRefused)
	}
	return Admission{Tier: TierParser, Log: "the host has no sandbox, so the parser tier judges the session's shell commands"}, nil
}

// Profile is the settings fragment a launch merges into its profile.
type Profile struct {
	Sandbox     Settings    `json:"sandbox"`
	Permissions Permissions `json:"permissions"`
}

// Settings is the harness's sandbox block.
type Settings struct {
	Enabled                  bool        `json:"enabled"`
	AutoAllowBashIfSandboxed bool        `json:"autoAllowBashIfSandboxed"`
	AllowUnsandboxedCommands bool        `json:"allowUnsandboxedCommands"`
	FailIfUnavailable        bool        `json:"failIfUnavailable"`
	ExcludedCommands         []string    `json:"excludedCommands"`
	Filesystem               Filesystem  `json:"filesystem"`
	Credentials              Credentials `json:"credentials"`
	Network                  Network     `json:"network"`
}

// Filesystem holds where the sandbox's commands may write.
type Filesystem struct {
	AllowWrite []string `json:"allowWrite"`
	DenyWrite  []string `json:"denyWrite"`
}

// Credentials holds the credential sources hidden from the sandbox.
type Credentials struct {
	Files   []Hidden `json:"files"`
	EnvVars []Hidden `json:"envVars"`
}

// Hidden is one hidden source: a file's path or a variable's name.
type Hidden struct {
	Path string `json:"path,omitempty"`
	Name string `json:"name,omitempty"`
	Mode string `json:"mode"`
}

// Network holds the sandbox's local sockets: none is opened to it.
type Network struct {
	AllowAllUnixSockets bool `json:"allowAllUnixSockets"`
}

// Permissions holds the profile's file-tool deny rules.
type Permissions struct {
	Deny []string `json:"deny"`
}

const denied = "deny"

// writes is where a session of the kind may write, and what inside that
// stays unwritable: whatever an unsandboxed git later reads as configuration
// or as a pointer to another git directory, and every other worktree's.
func writes(s Session) (allow, deny []string) {
	git := []string{
		filepath.Join(s.CommonDir, "hooks"), filepath.Join(s.CommonDir, "config"),
		filepath.Join(s.CommonDir, "config.worktree"), filepath.Join(s.CommonDir, "modules"),
	}
	if s.GitDir != s.CommonDir {
		git = append(git, filepath.Join(s.GitDir, "config.worktree"), filepath.Join(s.GitDir, "commondir"),
			filepath.Join(s.GitDir, "gitdir"))
	}
	for _, sib := range s.Siblings {
		git = append(git, sib.GitDir)
	}
	state := []string{filepath.Join(s.Worktree, ".claude", "steps"), s.CoreHome}
	if s.Kind == MissionControl {
		return []string{s.Scratch}, append([]string{s.Worktree, s.CommonDir}, append(git, state...)...)
	}
	// A primary checkout's .git is the shared git directory its commits write.
	if dotGit := filepath.Join(s.Worktree, ".git"); dotGit != s.CommonDir {
		git = append(git, dotGit)
	}
	return []string{s.Worktree, s.Scratch, s.CommonDir}, append(git, state...)
}

// coreHomeRule is the file-tool deny rule over the launch's own core data
// home, wherever it was moved: the store and the hook executable both.
func coreHomeRule(s Session) StateRule {
	return StateRule{What: "core data home", Rule: "Edit(/" + s.CoreHome + "/**)"}
}

// Render builds one launch's profile. failIfUnavailable follows the host's
// capability row: a capable host's harness exits rather than run a session
// whose sandbox did not start.
func Render(s Session, h Host) ([]byte, error) {
	if err := s.check(); err != nil {
		return nil, err
	}
	files, err := credsrc.Files(s.Home, s.ConfigEnv)
	if err != nil {
		return nil, err
	}
	allow, deny := writes(s)
	p := Profile{Sandbox: Settings{
		Enabled: true, AutoAllowBashIfSandboxed: true, FailIfUnavailable: h.SandboxCapable,
		ExcludedCommands: []string{}, Filesystem: Filesystem{AllowWrite: allow, DenyWrite: deny},
		Credentials: Credentials{Files: []Hidden{}, EnvVars: []Hidden{}},
	}}
	for _, f := range files {
		p.Sandbox.Credentials.Files = append(p.Sandbox.Credentials.Files, Hidden{Path: f, Mode: denied})
	}
	for _, src := range credsrc.Sources() {
		if src.Kind == credsrc.Env {
			p.Sandbox.Credentials.EnvVars = append(p.Sandbox.Credentials.EnvVars, Hidden{Name: src.Value, Mode: denied})
		}
	}
	for _, r := range append(StateRules(), coreHomeRule(s)) {
		p.Permissions.Deny = append(p.Permissions.Deny, r.alternatives()[0])
	}
	return json.MarshalIndent(p, "", "  ")
}

// plainPath is a path the sandbox reads as written: no glob, no control
// character, nothing the harness or a shell would expand.
var plainPath = regexp.MustCompile(`^/[^*?\[\]{}~$\x00-\x1f\x7f]*$`)

func (s Session) check() error {
	if s.Kind != Worker && s.Kind != MissionControl {
		return fmt.Errorf("sandbox: %q is not a kind of session the sandbox profile is for", s.Kind)
	}
	for name, p := range map[string]string{
		"home": s.Home, "worktree": s.Worktree, "git directory": s.GitDir, "shared git directory": s.CommonDir,
		"scratch": s.Scratch, "core data home": s.CoreHome,
	} {
		if !plain(p) {
			return fmt.Errorf("sandbox: the %s %q is not a plain absolute path", name, p)
		}
	}
	for _, sib := range s.Siblings {
		switch p := sib.GitDir; {
		case !plain(p):
			return fmt.Errorf("sandbox: the sibling git directory %q is not a plain absolute path", p)
		case within(s.GitDir, p):
			return fmt.Errorf("sandbox: the sibling git directory %s holds the session's own %s", p, s.GitDir)
		case sib.Worktree == "":
			// A sibling whose pointer cannot be read names no work tree; its
			// git directory is denied all the same.
		case !plain(sib.Worktree):
			return fmt.Errorf("sandbox: the sibling worktree %q is not a plain absolute path", sib.Worktree)
		// Inside a worker's worktree a sibling's files and its .git pointer
		// would be writable; mission control writes no worktree.
		case s.Kind == Worker && within(sib.Worktree, s.Worktree):
			return fmt.Errorf("sandbox: the sibling worktree %s lies inside the session's worktree %s", sib.Worktree, s.Worktree)
		}
	}
	// A writable directory holding the home writes the session's own
	// settings and every credential file.
	for name, p := range map[string]string{"worktree": s.Worktree, "scratch": s.Scratch, "shared git directory": s.CommonDir} {
		if p == "/" || within(s.Home, p) {
			return fmt.Errorf("sandbox: the %s %s holds the home %s", name, p, s.Home)
		}
	}
	_, deny := writes(s)
	for _, d := range deny {
		if within(s.Scratch, d) {
			return fmt.Errorf("sandbox: the scratch %s lies in %s, which the session may not write", s.Scratch, d)
		}
	}
	return nil
}

func plain(p string) bool { return plainPath.MatchString(p) && filepath.Clean(p) == p }

// within reports whether p is dir or lies under it.
func within(p, dir string) bool {
	return p == dir || strings.HasPrefix(p, strings.TrimSuffix(dir, "/")+"/")
}

// Check holds a profile to what the launch needs, returning one line a
// finding: the sandbox on and required on a capable host, no unsandboxed
// retry and no excluded command, the auto-allow of sandboxed commands on,
// writes to the kind's list and nowhere else, git's hooks and config and the
// core's state unwritable, every credential source hidden, no Unix socket
// opened, and the file-tool rules over the core's state.
func Check(profile []byte, s Session, h Host) []string {
	var raw struct {
		Sandbox *struct {
			Enabled                  *bool    `json:"enabled"`
			AutoAllowBashIfSandboxed *bool    `json:"autoAllowBashIfSandboxed"`
			AllowUnsandboxedCommands *bool    `json:"allowUnsandboxedCommands"`
			FailIfUnavailable        *bool    `json:"failIfUnavailable"`
			ExcludedCommands         []string `json:"excludedCommands"`
			Filesystem               *struct {
				Disabled   bool     `json:"disabled"`
				AllowWrite []string `json:"allowWrite"`
				DenyWrite  []string `json:"denyWrite"`
			} `json:"filesystem"`
			Credentials *Credentials `json:"credentials"`
			Network     *struct {
				AllowAllUnixSockets bool     `json:"allowAllUnixSockets"`
				AllowUnixSockets    []string `json:"allowUnixSockets"`
			} `json:"network"`
		} `json:"sandbox"`
	}
	if err := json.Unmarshal(profile, &raw); err != nil || raw.Sandbox == nil {
		return []string{"the profile is not settings with a sandbox block"}
	}
	sbx := raw.Sandbox
	var out []string
	add := func(format string, args ...any) { out = append(out, fmt.Sprintf(format, args...)) }
	// Go matches a key in any case and keeps the last of a repeated one; the
	// harness reads neither so, so the check reads only keys as it knows them.
	if k, ok := repeatedKey(profile); ok {
		add("the key %q is repeated, so readers may disagree on its value", k)
	}
	out = append(out, unknownKeys("", profile, profileShape)...)
	is := func(b *bool, want bool) bool { return b != nil && *b == want }
	if !is(sbx.Enabled, true) {
		add("sandbox.enabled is not true")
	}
	if !is(sbx.AllowUnsandboxedCommands, false) {
		add("sandbox.allowUnsandboxedCommands is not false, so a command may be retried outside the sandbox")
	}
	if !is(sbx.AutoAllowBashIfSandboxed, true) {
		add("sandbox.autoAllowBashIfSandboxed is not true")
	}
	if h.SandboxCapable && !is(sbx.FailIfUnavailable, true) {
		add("sandbox.failIfUnavailable is not true on a host that can run the sandbox")
	}
	if len(sbx.ExcludedCommands) > 0 {
		add("sandbox.excludedCommands runs %q outside the sandbox", sbx.ExcludedCommands)
	}
	allow, deny := writes(s)
	if fsys := sbx.Filesystem; fsys == nil {
		add("sandbox.filesystem is missing, so the allowWrite list is not the %s's", s.Kind)
	} else {
		if fsys.Disabled {
			add("sandbox.filesystem.disabled turns the write limits off")
		}
		if a, b := slices.Sorted(slices.Values(fsys.AllowWrite)), slices.Sorted(slices.Values(allow)); !slices.Equal(a, b) {
			add("sandbox.filesystem.allowWrite is %q, not the %s's %q", fsys.AllowWrite, s.Kind, allow)
		}
		for _, p := range deny {
			if !slices.Contains(fsys.DenyWrite, p) {
				add("sandbox.filesystem.denyWrite lacks %s", p)
			}
		}
	}
	out = append(out, checkCredentials(sbx.Credentials, s)...)
	if n := sbx.Network; n != nil {
		if n.AllowAllUnixSockets {
			add("sandbox.network.allowAllUnixSockets opens every local socket, an agent's or a credential helper's among them")
		}
		if len(n.AllowUnixSockets) > 0 {
			add("sandbox.network.allowUnixSockets opens %q", n.AllowUnixSockets)
		}
	}
	return append(out, CheckState("the profile", profile, append(StateRules(), coreHomeRule(s)))...)
}

func checkCredentials(c *Credentials, s Session) []string {
	if c == nil {
		return []string{"sandbox.credentials is missing, so no forge credential source is hidden"}
	}
	files, err := credsrc.Files(s.Home, s.ConfigEnv)
	if err != nil {
		return []string{err.Error()}
	}
	hides := func(list []Hidden, want string, field func(Hidden) string) bool {
		return slices.ContainsFunc(list, func(h Hidden) bool { return field(h) == want && h.Mode == denied })
	}
	var out []string
	for _, f := range files {
		if !hides(c.Files, f, func(h Hidden) string { return h.Path }) {
			out = append(out, "sandbox.credentials does not deny the path "+f)
		}
	}
	for _, src := range credsrc.Sources() {
		if src.Kind == credsrc.Env && !hides(c.EnvVars, src.Value, func(h Hidden) string { return h.Name }) {
			out = append(out, "sandbox.credentials does not deny the env "+src.Value)
		}
	}
	return out
}

// shape is the keys an object may hold, each with the shape of its value: nil
// for a value with no keys of its own. An array's elements take its shape.
type shape map[string]shape

var hiddenShape = shape{"path": nil, "name": nil, "mode": nil}

var sandboxShape = shape{
	"enabled": nil, "autoAllowBashIfSandboxed": nil, "allowUnsandboxedCommands": nil, "failIfUnavailable": nil,
	"excludedCommands": nil,
	"filesystem":       {"allowWrite": nil, "denyWrite": nil, "denyRead": nil, "disabled": nil},
	"credentials":      {"files": hiddenShape, "envVars": hiddenShape},
	"network":          {"allowAllUnixSockets": nil, "allowUnixSockets": nil},
}

// profileShape is every key a launch's profile fragment holds.
var profileShape = shape{
	"sandbox":     sandboxShape,
	"permissions": {"allow": nil, "deny": nil, "ask": nil},
}

// unknownKeys lists each key under at that its shape does not name.
func unknownKeys(at string, raw json.RawMessage, s shape) []string {
	var arr []json.RawMessage
	if json.Unmarshal(raw, &arr) == nil {
		var out []string
		for i, e := range arr {
			out = append(out, unknownKeys(fmt.Sprintf("%s[%d]", at, i), e, s)...)
		}
		return out
	}
	var obj map[string]json.RawMessage
	if json.Unmarshal(raw, &obj) != nil {
		return nil
	}
	var out []string
	for _, k := range slices.Sorted(maps.Keys(obj)) {
		name := k
		if at != "" {
			name = at + "." + k
		}
		sub, ok := s[k]
		switch {
		case !ok:
			out = append(out, name+" is not a key the profile check knows")
		case sub != nil:
			out = append(out, unknownKeys(name, obj[k], sub)...)
		}
	}
	return out
}

// repeatedKey finds a key one object of the document holds twice.
func repeatedKey(doc []byte) (string, bool) {
	type frame struct {
		keys    map[string]bool
		wantKey bool
	}
	d := json.NewDecoder(bytes.NewReader(doc))
	var stack []*frame // nil for an array
	for {
		tok, err := d.Token()
		if err != nil {
			return "", false
		}
		var top *frame
		if len(stack) > 0 {
			top = stack[len(stack)-1]
		}
		if delim, ok := tok.(json.Delim); ok {
			switch delim {
			case '{':
				stack = append(stack, &frame{keys: map[string]bool{}, wantKey: true})
			case '[':
				stack = append(stack, nil)
			default:
				stack = stack[:len(stack)-1]
				if len(stack) > 0 && stack[len(stack)-1] != nil {
					stack[len(stack)-1].wantKey = true
				}
			}
			continue
		}
		if top == nil {
			continue
		}
		if !top.wantKey {
			top.wantKey = true
			continue
		}
		k, _ := tok.(string)
		if top.keys[k] {
			return k, true
		}
		top.keys[k] = true
		top.wantKey = false
	}
}
