package act

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

// hookContext is what a push hands its pre-push check: what to hold the refs
// to, and the hooks directory the repository's own pre-push hook is in.
type hookContext struct {
	Check
	Hooks string `json:"hooks"`
}

// GitIn runs git in dir under env, its standard input given.
func GitIn(ctx context.Context, dir string, env []string) push.Git {
	return func(stdin string, args ...string) (string, error) {
		cmd := exec.CommandContext(ctx, "git", gitargs.Hardened(args...)...) //nolint:gosec // G204: git, its arguments each one word the verb built
		cmd.Dir, cmd.Env, cmd.Stdin = dir, env, strings.NewReader(stdin)
		var out, errOut bytes.Buffer
		cmd.Stdout, cmd.Stderr = &out, &errOut
		if err := cmd.Run(); err != nil {
			return out.String(), fmt.Errorf("git %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(errOut.String()))
		}
		return out.String(), nil
	}
}

func quote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// GitPusher pushes from dir, with a pre-push hook of its own that runs check
// (the core's pre-push check: a command and its leading arguments, to which
// the context file and git's own hook arguments are added) and then the
// repository's own pre-push hook, after holding the settings to the
// transport check just before git starts. Git's output goes to out and errw.
func GitPusher(dir string, env, check []string, out, errw io.Writer) Pusher {
	return func(ctx context.Context, remote, refspec string, c Check) error {
		git := GitIn(ctx, dir, env)
		hooks, err := git("", "rev-parse", "--path-format=absolute", "--git-path", "hooks")
		if err != nil {
			// %v: git's exit status here is not the push's.
			return fmt.Errorf("the checkout's hooks cannot be read: %v", err) //nolint:errorlint // see above
		}
		tmp, err := os.MkdirTemp("", "planwright-push-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(tmp)
		b, err := json.Marshal(hookContext{Check: c, Hooks: strings.TrimSpace(hooks)})
		if err != nil {
			return err
		}
		ctxFile := filepath.Join(tmp, "context.json")
		if err := os.WriteFile(ctxFile, b, 0o600); err != nil {
			return err
		}
		words := make([]string, 0, len(check)+1)
		for _, w := range append(append([]string{}, check...), ctxFile) {
			words = append(words, quote(w))
		}
		script := "#!/bin/sh\nexec " + strings.Join(words, " ") + " \"$@\"\n"
		if err := os.WriteFile(filepath.Join(tmp, "pre-push"), []byte(script), 0o700); err != nil { //nolint:gosec // G306: the hook must be executable, by its owner alone
			return err
		}
		// git uses the settings to connect and authenticate before any hook
		// runs, so they are held to the check once more as late as can be.
		if refusal := settingsAgain(git, c, envLookup(env)); refusal != nil {
			return &RefusedError{Refusal: refusal}
		}
		cmd := exec.CommandContext(ctx, "git", gitargs.Hardened("-c", "core.hooksPath="+tmp, "push", "--end-of-options", remote, refspec)...) //nolint:gosec // G204: the remote and refspec are the verb's own, after --end-of-options
		cmd.Dir, cmd.Env, cmd.Stdout, cmd.Stderr = dir, env, out, errw
		return cmd.Run()
	}
}

// envLookup reads a variable from an environment list. A nil list is the
// process's own, as exec reads it.
func envLookup(env []string) func(string) (string, bool) {
	if env == nil {
		return os.LookupEnv
	}
	return func(k string) (string, bool) {
		val, ok := "", false
		for _, kv := range env {
			if name, v, found := strings.Cut(kv, "="); found && name == k {
				val, ok = v, true
			}
		}
		return val, ok
	}
}

// settingsAgain holds the settings git pushes under to the transport check
// once more. The call's environment was judged by the verb, so only the
// variables that choose which files git reads are taken from lookup.
func settingsAgain(git push.Git, c Check, lookup func(string) (string, bool)) *verb.Refusal {
	v := c.Intent.Verb
	out, err := git("", "config", "--list", "--show-scope", "--show-origin", "-z")
	if err != nil {
		return unreadable(v, err)
	}
	settings, err := push.ParseSettings(out)
	if err != nil {
		return unreadable(v, err)
	}
	vars := map[string]string{}
	for _, k := range []string{"HOME", "XDG_CONFIG_HOME", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM"} {
		if val, ok := lookup(k); ok {
			vars[k] = val
		}
	}
	return push.Transport(v, c.Remote, settings, push.Env{Vars: vars, Home: c.Home})
}

// RefusedError is the push's own check refusing it, before git runs or in
// the pre-push check, which stops the push.
type RefusedError struct{ Refusal *verb.Refusal }

func (e *RefusedError) Error() string { return e.Refusal.String() }

// PrePush is the core's pre-push check: it holds the URL git resolved to the
// one the verb checked and the remote's settings to the transport check
// again (which stops the ref send, not a connection git already made under
// them), reads the refs git resolved for the push from stdin and holds them
// to the context, and runs the repository's own pre-push hook with the same
// arguments and input. git runs in the pushing checkout.
func PrePush(ctx context.Context, ctxFile string, args []string, stdin io.Reader, git push.Git, out, errw io.Writer) error {
	b, err := os.ReadFile(ctxFile) //nolint:gosec // G304: the context file the push verb wrote for this push
	if err != nil {
		return err
	}
	var hc hookContext
	if err := json.Unmarshal(b, &hc); err != nil {
		return fmt.Errorf("the push's context cannot be read: %w", err)
	}
	got := ""
	if len(args) >= 2 {
		got = args[1]
	}
	if hc.URL == "" || got != hc.URL {
		return &RefusedError{Refusal: verb.Refuse(hc.Intent.Verb, verb.ByVerb, hc.Intent.Verb,
			"git resolved the push to %q, not the URL the verb checked; the same verb pushes once the remote is unchanged", got)}
	}
	// By now git has connected under the settings; a setting written since
	// the pusher's own look is caught here only before the refs are sent.
	if refusal := settingsAgain(git, hc.Check, os.LookupEnv); refusal != nil {
		return &RefusedError{Refusal: refusal}
	}
	input, err := io.ReadAll(stdin)
	if err != nil {
		return err
	}
	ups, err := push.ParseUpdates(bytes.NewReader(input))
	if err != nil {
		return err
	}
	descends := func(old, tip string) (bool, error) {
		_, err := git("", "merge-base", "--is-ancestor", "--end-of-options", old, tip)
		var exit *exec.ExitError
		switch {
		case err == nil:
			return true, nil
		case errors.As(err, &exit) && exit.ExitCode() == 1:
			return false, nil
		}
		return false, err
	}
	if refusal := push.Judge(hc.Row, hc.Intent, ups, descends); refusal != nil {
		return &RefusedError{Refusal: refusal}
	}
	own := filepath.Join(hc.Hooks, "pre-push")
	fi, err := os.Stat(own)
	if errors.Is(err, os.ErrNotExist) || (err == nil && (fi.IsDir() || fi.Mode()&0o111 == 0)) {
		// git itself runs no hook that is absent or not executable.
		return nil
	}
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, own, args...) //nolint:gosec // G204: the repository's own pre-push hook, which git would run for this push
	cmd.Stdin, cmd.Stdout, cmd.Stderr = bytes.NewReader(input), out, errw
	return cmd.Run()
}
