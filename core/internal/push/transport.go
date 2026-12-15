package push

import (
	"errors"
	"maps"
	"net/url"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/verb"
)

// Setting is one git setting with where git read it from, as
// `git config --list --show-scope --show-origin -z` lists it.
type Setting struct {
	Scope, Origin, Key, Value string
}

// ParseSettings reads git's NUL-separated listing of scope, origin and
// `key<newline>value`.
func ParseSettings(out string) ([]Setting, error) {
	if out == "" {
		return nil, nil
	}
	f := strings.Split(out, "\x00")
	if f[len(f)-1] != "" || (len(f)-1)%3 != 0 {
		return nil, errors.New("not a listing of git settings with their scope and origin")
	}
	settings := make([]Setting, 0, len(f)/3)
	for i := 0; i+2 < len(f); i += 3 {
		key, value, _ := strings.Cut(f[i+2], "\n")
		settings = append(settings, Setting{Scope: f[i], Origin: f[i+1], Key: key, Value: value})
	}
	return settings, nil
}

// Env is the environment a push runs in, and the home the account database
// gives the user, which the environment cannot repoint.
type Env struct {
	Vars map[string]string
	Home string
}

// userRepointed reports an environment under which git's "user" file is not
// the operator's own.
func (e Env) userRepointed() bool {
	home := e.Vars["HOME"]
	if e.Home == "" || home == "" || filepath.Clean(home) != filepath.Clean(e.Home) || e.Vars["GIT_CONFIG_GLOBAL"] != "" {
		return true
	}
	xdg := e.Vars["XDG_CONFIG_HOME"]
	return xdg != "" && filepath.Clean(xdg) != filepath.Join(filepath.Clean(e.Home), ".config")
}

// ofTheCall reports whether a setting is read from the repository, the
// worktree or the call, and not from the user's or the system's own file.
func (e Env) ofTheCall(s Setting) bool {
	switch s.Scope {
	case "global":
		return e.userRepointed()
	case "system":
		return e.Vars["GIT_CONFIG_SYSTEM"] != ""
	}
	return true
}

var helperURL = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9+.-]*::`)

// remoteKeys are the settings of the pushed-to remote a call may carry: its
// URL (held apart), its refspecs and how it fetches. Every other key of the
// remote is refused, a new one included.
var remoteKeys = map[string]bool{
	"url": true, "fetch": true, "push": true, "tagopt": true, "prune": true, "prunetags": true,
	"skipdefaultupdate": true, "skipfetchall": true,
}

// transportSpaces are the namespaces whose every key changes how a push
// reaches its remote or authenticates there.
var transportSpaces = []string{"url.", "credential.", "http.", "ssh.", "protocol."}

// transportKeys are the keys outside those namespaces that do the same.
var transportKeys = map[string]bool{
	"core.sshcommand": true, "core.gitproxy": true, "core.askpass": true, "push.recursesubmodules": true,
}

// redirecting names what a setting may do to a push to remote, or "" when
// it is not one of the transport's.
func redirecting(remote string, s Setting) string {
	if v, ok := strings.CutPrefix(s.Key, "remote."+remote+"."); ok {
		switch {
		case v == "url" && helperURL.MatchString(s.Value):
			return "hands the push to a remote helper"
		case !remoteKeys[v]:
			return "changes where or how the remote receives the push"
		}
		return ""
	}
	if transportKeys[s.Key] {
		return "changes how the push reaches its remote or authenticates"
	}
	for _, p := range transportSpaces {
		if strings.HasPrefix(s.Key, p) {
			return "changes how the push reaches its remote or authenticates"
		}
	}
	return ""
}

// gitVars are the git variables a call may carry: identity, prompts and the
// user's or system's file (whose settings then count as the call's).
var gitVars = map[string]bool{
	"GIT_TERMINAL_PROMPT": true, "GIT_AUTHOR_NAME": true, "GIT_AUTHOR_EMAIL": true, "GIT_AUTHOR_DATE": true,
	"GIT_COMMITTER_NAME": true, "GIT_COMMITTER_EMAIL": true, "GIT_COMMITTER_DATE": true,
	"GIT_CONFIG_NOSYSTEM": true, "GIT_CONFIG_GLOBAL": true, "GIT_CONFIG_SYSTEM": true,
	"GIT_EDITOR": true, "GIT_PAGER": true, "GIT_OPTIONAL_LOCKS": true,
}

// otherVars change how git or the programs it runs reach a remote, load code,
// trust a certificate or record session keys.
var otherVars = map[string]bool{
	"SSH_ASKPASS": true, "SSH_ASKPASS_REQUIRE": true, "SSL_CERT_FILE": true, "SSL_CERT_DIR": true, "CURL_CA_BUNDLE": true,
	"SSLKEYLOGFILE": true, "OPENSSL_CONF": true, "OPENSSL_ENGINES": true, "OPENSSL_MODULES": true, "GCONV_PATH": true,
	"GNUTLS_SYSTEM_PRIORITY_FILE": true,
}

// RedirectingVar reports a variable that may change how a push is made: any
// git variable outside gitVars, any proxy variable but no_proxy, a dynamic
// loader's, and otherVars.
func RedirectingVar(name string) bool {
	if strings.HasPrefix(name, "GIT_") {
		return !gitVars[name]
	}
	l := strings.ToLower(name)
	return (strings.HasSuffix(l, "_proxy") && l != "no_proxy") || otherVars[name] ||
		strings.HasPrefix(name, "LD_") || strings.HasPrefix(name, "DYLD_")
}

// Transport refuses a push to remote whose transport a setting redirects,
// when that setting is read from the repository, the worktree or the call:
// its arguments, its environment, or a user or system file the environment
// repoints. The same setting in the operator's own configuration refuses
// nothing.
func Transport(v, remote string, settings []Setting, env Env) *verb.Refusal {
	refuse := func(format string, args ...any) *verb.Refusal {
		return verb.Refuse(v, verb.ByVerb, v, format+"; the same verb pushes once it is gone", args...)
	}
	names := slices.Sorted(maps.Keys(env.Vars))
	for _, name := range names {
		// Set but empty still counts: git reads some by presence alone.
		if RedirectingVar(name) {
			return refuse("the call's environment sets %s, which may redirect the push or change how it is made", name)
		}
	}
	urls, called := 0, false
	for _, s := range settings {
		mine := env.ofTheCall(s)
		if s.Key == "remote."+remote+".url" {
			urls++
			called = called || mine
		}
		if what := redirecting(remote, s); what != "" && mine {
			return refuse("the setting %s, read from %s (%s), %s", s.Key, s.Origin, s.Scope, what)
		}
	}
	switch {
	case urls == 0:
		return refuse("the remote %s has no URL", remote)
	case urls > 1 && called:
		return refuse("the remote %s has a second URL", remote)
	}
	return nil
}

// URLs reads `git remote get-url --push --all`, which lists one URL a line.
func URLs(out string) []string {
	return strings.FieldsFunc(out, func(r rune) bool { return r == '\n' || r == '\r' })
}

// Names reports whether a remote's URL is the forge repository repo, as
// owner/name, on the forge's host: the whole path of an https or ssh URL or
// of an scp-style address on that host. A local path names no forge
// repository.
func Names(remoteURL, host, repo string) bool {
	p, ok := Repo(remoteURL, host)
	return ok && repo != "" && strings.EqualFold(p, repo)
}

// Repo reads the repository path a remote's URL names on the forge's host:
// the whole path of an https or ssh URL or of an scp-style address on that
// host.
func Repo(remoteURL, host string) (string, bool) {
	if host == "" || helperURL.MatchString(remoteURL) {
		return "", false
	}
	var at, p string
	switch {
	case strings.Contains(remoteURL, "://"):
		u, err := url.Parse(remoteURL)
		if err != nil || (u.Scheme != "https" && u.Scheme != "ssh") {
			return "", false
		}
		at, p = u.Hostname(), strings.TrimPrefix(u.Path, "/")
	default:
		h, rest, ok := strings.Cut(remoteURL, ":")
		if !ok || strings.Contains(h, "/") {
			return "", false
		}
		if _, after, found := strings.Cut(h, "@"); found {
			h = after
		}
		at, p = h, rest
	}
	if !strings.EqualFold(at, host) {
		return "", false
	}
	return strings.TrimSuffix(strings.TrimSuffix(p, "/"), ".git"), true
}
