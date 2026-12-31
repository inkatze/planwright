package main

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/user"
	"regexp"
	"strconv"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/act"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/verb"
)

// prePushCheckCmd is the pre-push hook the push verb installs for one push:
// the context file it wrote, then git's own hook arguments.
func prePushCheckCmd(ctx context.Context, args []string, out, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, "usage: planwright pre-push-check <context-file> <remote> <url>")
		return exitUsage
	}
	err := act.PrePush(ctx, args[0], args[1:], os.Stdin, act.GitIn(ctx, "", nil), out, errw)
	var refused *act.RefusedError
	switch {
	case err == nil:
		return exitOK
	case errors.As(err, &refused):
		fmt.Fprintln(errw, "planwright: the push is refused:", refused.Refusal)
	default:
		fmt.Fprintln(errw, "planwright: pre-push check:", err)
	}
	return exitFailed
}

// verbsLiveCmd says whether the verbs act. They stay dark until a session
// has a row to hold a call to.
func verbsLiveCmd(args []string, out, errw io.Writer) int {
	if len(args) > 0 {
		fmt.Fprintln(errw, "usage: planwright verbs-live")
		return exitUsage
	}
	fmt.Fprintln(out, "dark")
	return exitOK
}

// verbCmd reads a verb call against its schema. While the verbs are dark no
// session has a row, so a well-formed call is refused.
func verbCmd(args []string, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, "usage: planwright verb <"+strings.Join(verb.Names(), "|")+"> [--<option> <word>]...")
		return exitUsage
	}
	if _, refusal := verb.Parse(args[0], args[1:]); refusal != nil {
		fmt.Fprintln(errw, "planwright: verb:", refusal)
		return exitUsage
	}
	fmt.Fprintf(errw, "planwright: verb: %s: the verbs are dark: no session has a row to hold the call to\n", args[0])
	return exitFailed
}

// repos collects each --repo.
type repos []string

func (r *repos) String() string { return strings.Join(*r, ",") }

func (r *repos) Set(s string) error {
	if !verb.WellFormed(verb.Repo, s) {
		return fmt.Errorf("%q is not a repository as owner/name", s)
	}
	*r = append(*r, s)
	return nil
}

func doctorCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	usage := "usage: planwright doctor forge-rules --repo <owner/name> [--repo <owner/name>]... | doctor failures --store <dir> [--root <dir>] | doctor processes [--store <dir>] [--root <dir>] | doctor rules [--store <dir>] [--root <dir>] | doctor ledger [--store <dir>] [--root <dir>] | doctor host [--store <dir>] [--root <dir>]"
	if len(args) > 0 && args[0] == "failures" {
		return doctorFailures(ctx, args[1:], clk, out, errw)
	}
	if len(args) > 0 && args[0] == "processes" {
		return doctorProcesses(ctx, args[1:], clk, out, errw)
	}
	if len(args) > 0 && args[0] == "rules" {
		return doctorRules(ctx, args[1:], clk, out, errw)
	}
	if len(args) > 0 && args[0] == "ledger" {
		return doctorLedger(ctx, args[1:], clk, out, errw)
	}
	if len(args) > 0 && args[0] == "host" {
		return doctorHost(ctx, args[1:], clk, out, errw)
	}
	if len(args) == 0 || args[0] != "forge-rules" {
		fmt.Fprintln(errw, usage)
		return exitUsage
	}
	fs := flag.NewFlagSet("doctor forge-rules", flag.ContinueOnError)
	fs.SetOutput(errw)
	var rs repos
	fs.Var(&rs, "repo", "a repository, owner/name")
	if fs.Parse(args[1:]) != nil || fs.NArg() > 0 || len(rs) == 0 {
		fmt.Fprintln(errw, usage)
		return exitUsage
	}
	if doctorForgeRules(ctx, forge.NewGH(gh), rs, out) {
		return exitFailed
	}
	return exitOK
}

// doctorForgeRules prints each repository whose default branch lacks one of
// the holds the forge keeps (a direct push, a force-push, a deletion), or
// whose rules cannot be read, as forge-rules, the repository, the branch ("-"
// when unread), missing or unreadable, and the holds or the error. A
// repository holding all three prints nothing. It reports whether it printed.
func doctorForgeRules(ctx context.Context, f forge.Forge, rs []string, out io.Writer) bool {
	found := false
	for _, r := range rs {
		branch, err := f.DefaultBranch(ctx, r)
		var rules forge.Rules
		if err != nil {
			branch = "-"
		} else {
			rules, err = f.Rules(ctx, r, branch)
		}
		switch missing := rules.Missing(); {
		case err != nil:
			fmt.Fprintf(out, "forge-rules\t%s\t%s\tunreadable\t%s\n", r, branch, oneLine(err.Error()))
		case len(missing) > 0:
			fmt.Fprintf(out, "forge-rules\t%s\t%s\tmissing\t%s\n", r, branch, strings.Join(missing, ", "))
		default:
			continue
		}
		found = true
	}
	return found
}

// oneLine is s as one line a terminal can show: its spaces single, and nothing
// in it that is not printable.
func oneLine(s string) string {
	return strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, strings.Join(strings.Fields(strings.ToValidUTF8(s, "")), " "))
}

// gh runs the forge's command line.
func gh(ctx context.Context, stdin []byte, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "gh", args...) //nolint:gosec // G204: gh, each argument a word the forge client built from checked identifiers
	cmd.Stdin = bytes.NewReader(stdin)
	var errOut bytes.Buffer
	cmd.Stderr = &errOut
	out, err := cmd.Output()
	if err != nil {
		return out, fmt.Errorf("gh: %w: %s", err, strings.TrimSpace(errOut.String()))
	}
	return out, nil
}

var specName = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)

// operatorHome is the account's home from the user database: $HOME is the
// call's, and a call that repoints it makes git's user file its own.
var operatorHome = func() (string, error) { return homeOf(user.LookupId) }

// selfCheck is the core's own pre-push check, as this executable runs it.
var selfCheck = func() ([]string, error) {
	exe, err := os.Executable()
	return []string{exe, "pre-push-check"}, err
}

// homeOf reads the account's home by its uid. user.Current would fall back
// to $HOME for an account the database lacks; with no entry there is none.
func homeOf(lookup func(uid string) (*user.User, error)) (string, error) {
	uid := strconv.Itoa(os.Getuid())
	u, err := lookup(uid)
	if err != nil {
		return "", err
	}
	if u.HomeDir == "" {
		return "", fmt.Errorf("the entry for uid %s has no home", uid)
	}
	return u.HomeDir, nil
}

// gitEnv is git's environment for the kickoff publish: no variable that
// points git at another repository or configuration, and the caller's
// locale for the hooks a push runs (C.UTF-8 when the caller sets none).
func gitEnv() []string {
	hookLC := os.Getenv("LC_ALL")
	if hookLC == "" && os.Getenv("LC_CTYPE")+os.Getenv("LANG") == "" {
		hookLC = "C.UTF-8"
	}
	drop := map[string]bool{"LC_ALL": true}
	for _, v := range []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
		"GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "GIT_NAMESPACE", "GIT_PREFIX"} {
		drop[v] = true
	}
	var env []string
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		numbered := strings.HasPrefix(k, "GIT_CONFIG_KEY_") || strings.HasPrefix(k, "GIT_CONFIG_VALUE_")
		if !drop[k] && !numbered {
			env = append(env, kv)
		}
	}
	if hookLC != "" {
		env = append(env, "LC_ALL="+hookLC)
	}
	return env
}

// kickoffPublishCmd pushes a spec's sign-off branch, or the amendment branch
// an amendment kickoff owns, and nothing else: one plain push of that branch
// by its full refspec. It is the shell original's port, the kickoff's path
// while the verbs are dark, with its messages and exit codes: 1 refused,
// otherwise git's own push status.
func kickoffPublishCmd(ctx context.Context, args []string, out, errw io.Writer) int {
	die := func(format string, a ...any) int {
		fmt.Fprintf(errw, "kickoff-spec-push: "+format+"\n", a...)
		return exitFailed
	}
	if len(args) != 1 {
		return die("usage: kickoff-spec-push.sh <spec>")
	}
	spec := args[0]
	switch {
	case !specName.MatchString(spec):
		return die("'%s' is not a spec name (lowercase letters, digits and hyphens)", spec)
	case len(spec) > 64:
		return die("'%s' is longer than 64 characters", spec)
	case spec == "flight":
		return die("'flight' is the flight namespace, not a spec")
	}
	env := gitEnv()
	form := "<installed root>/scripts/kickoff-spec-push.sh <spec>"
	cmd := exec.CommandContext(ctx, "git", gitargs.Hardened("symbolic-ref", "--quiet", "--short", "HEAD")...) //nolint:gosec // G204: constant arguments
	cmd.Env = env
	b, err := cmd.Output()
	if err != nil {
		return die("HEAD is detached; check out planwright/%s/spec or one of its amendment branches first (run as %s)", spec, form)
	}
	current := strings.TrimSuffix(string(b), "\n")
	specBranch, amendment := "planwright/"+spec+"/spec", "planwright/"+spec+"/amendment-"
	switch {
	case current == specBranch:
	case strings.HasPrefix(current, amendment):
		if !digits(strings.TrimPrefix(current, amendment)) {
			return die("this checkout is on '%s', not planwright/%s/spec or planwright/%s/amendment-<n> (digits only); run as %s", current, spec, spec, form)
		}
	default:
		return die("this checkout is on '%s', not planwright/%s/spec or planwright/%s/amendment-<n>; run as %s from one of them", current, spec, spec, form)
	}
	// The launch scope binds the push at run time: the guard reads the branch
	// before a command runs, and anything may move HEAD after it. No scope is
	// an attended run, which the branch checks alone govern.
	if scope := os.Getenv("PLANWRIGHT_WORKER_SCOPE"); scope != "" && scope != "kickoff-"+spec {
		n, ok := amendmentScope(scope, spec)
		if !ok {
			return die("this session is not the kickoff for %s (launch scope '%s'), so it may not push; only a session launched with scope kickoff-%s, or kickoff-%s-a<n> on planwright/%s/amendment-<n>, runs %s", spec, scope, spec, spec, spec, form)
		}
		if current != amendment+n {
			return die("amendment %s's kickoff for %s pushes only %s%s, and this checkout is on '%s'; check that branch out and run %s", n, spec, amendment, n, current, form)
		}
	}
	home, err := operatorHome()
	if err != nil {
		return die("the operator's home cannot be read from the user database (%v), so git's user file cannot be told from the call's; the publish runs once the account has an entry there", err)
	}
	repo, url, refused := kickoffRemote(ctx, env, home)
	if refused != "" {
		return die("%s", refused)
	}
	ref := "refs/heads/" + current
	head, err := act.Object(act.GitIn(ctx, "", env), ref+"^{commit}")
	switch {
	case err != nil:
		return die("the branch %s cannot be read: %v", current, err)
	case head == "":
		return die("the branch %s has no commit to publish", current)
	}
	check, err := selfCheck()
	if err != nil {
		return die("the pre-push check cannot be found: %v", err)
	}
	// The core's own pre-push check holds the push to this branch, its head
	// and the URL checked above; no upstream is written to the configuration
	// the checkout's worktrees share. A full refspec: a short name is mapped
	// through remote.origin.push, which can carry an amendment branch onto
	// the spec branch.
	row := &call.Session{ID: "kickoff-" + spec, Type: call.HeadlessWorker, Repo: repo, Branch: current}
	in := push.Intent{Verb: verb.KickoffPublish, Branch: current, Head: head}
	err = act.GitPusher("", env, check, out, errw)(ctx, "origin", ref+":"+ref,
		act.Check{Row: row, Intent: in, URL: url, Remote: "origin", Home: home})
	var exit *exec.ExitError
	var stopped *act.RefusedError
	switch {
	case err == nil:
		return exitOK
	case errors.As(err, &stopped):
		return die("%s", stopped.Refusal.Reason)
	case errors.As(err, &exit) && exit.ExitCode() > 0:
		return exit.ExitCode()
	}
	return die("git push could not run: %v", err)
}

// forgeHost is the forge a publish reaches.
const forgeHost = "github.com"

// kickoffRemote holds origin as the push verb holds a remote: no setting from
// the repository, the worktree, the call or its environment redirects the
// push, origin names a repository on the forge's host, and git pushes to it
// at one URL. It returns that repository and URL, or why the push is refused.
func kickoffRemote(ctx context.Context, env []string, home string) (repo, pushURL, refused string) {
	cmd := exec.CommandContext(ctx, "git", gitargs.Hardened("config", "--list", "--show-scope", "--show-origin", "-z")...) //nolint:gosec // G204: constant arguments
	cmd.Env = env
	b, err := cmd.Output()
	if err != nil {
		return "", "", fmt.Sprintf("git's settings cannot be read: %v", err)
	}
	settings, err := push.ParseSettings(string(b))
	if err != nil {
		return "", "", fmt.Sprintf("git's settings cannot be read: %v", err)
	}
	vars := make(map[string]string, len(env))
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		vars[k] = v
	}
	if refusal := push.Transport("kickoff-publish", "origin", settings, push.Env{Vars: vars, Home: home}); refusal != nil {
		return "", "", refusal.Reason
	}
	url := ""
	for _, s := range settings {
		if s.Key == "remote.origin.url" {
			url = s.Value
		}
	}
	repo, ok := push.Repo(url, forgeHost)
	if !ok || !verb.WellFormed(verb.Repo, repo) {
		return "", "", "the remote origin is not a repository on " + forgeHost
	}
	git := act.GitIn(ctx, "", env)
	resolved, err := git("", "remote", "get-url", "--push", "--all", "origin")
	if err != nil {
		return "", "", fmt.Sprintf("git's push URL for origin cannot be read: %v", err)
	}
	urls := push.URLs(resolved)
	if len(urls) != 1 {
		return "", "", fmt.Sprintf("git would push to origin at %d URLs; the publish pushes once it has exactly one", len(urls))
	}
	return repo, urls[0], ""
}

func digits(s string) bool {
	return s != "" && strings.Trim(s, "0123456789") == ""
}

// amendmentScope reads an amendment kickoff's launch scope,
// kickoff-<spec>-a<n> with an optional one-letter or -<word> suffix, and
// returns its amendment number.
func amendmentScope(scope, spec string) (string, bool) {
	rest, ok := strings.CutPrefix(scope, "kickoff-"+spec+"-a")
	i := len(rest) - len(strings.TrimLeft(rest, "0123456789"))
	if !ok || i == 0 {
		return "", false
	}
	n, rest := rest[:i], rest[i:]
	switch {
	case rest == "", len(rest) == 1 && rest[0] >= 'a' && rest[0] <= 'z':
		return n, true
	case strings.HasPrefix(rest, "-"):
		w := rest[1:]
		return n, w != "" && strings.Trim(w, "abcdefghijklmnopqrstuvwxyz0123456789") == ""
	}
	return "", false
}
