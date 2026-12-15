package push

import (
	"errors"
	"net/url"
	"path/filepath"
	"regexp"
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

// redirecting names what a setting does to a push to remote, or "" when it
// leaves the transport alone.
func redirecting(remote string, s Setting) string {
	if v, ok := strings.CutPrefix(s.Key, "remote."+remote+"."); ok {
		switch v {
		case "pushurl":
			return "gives the remote a second URL to push to"
		case "vcs":
			return "hands the push to a remote helper"
		case "proxy":
			return "sends the push through a proxy"
		case "receivepack":
			return "replaces the program that receives the push"
		case "uploadpack":
			return "replaces the program that serves the remote's refs"
		case "url":
			if helperURL.MatchString(s.Value) {
				return "hands the push to a remote helper"
			}
		}
		return ""
	}
	switch {
	case s.Key == "core.sshcommand":
		return "replaces the ssh command"
	case s.Key == "core.gitproxy":
		return "sends the push through a proxy command"
	case strings.HasPrefix(s.Key, "http.") && strings.HasSuffix(s.Key, ".proxy"):
		return "sends the push through a proxy"
	case strings.HasPrefix(s.Key, "url.") && (strings.HasSuffix(s.Key, ".insteadof") || strings.HasSuffix(s.Key, ".pushinsteadof")):
		return "rewrites the remote's URL"
	case s.Key == "core.askpass" || s.Key == "ssh.variant":
		return "replaces how the push authenticates"
	case strings.HasPrefix(s.Key, "credential."):
		return "hands the push's credentials to a helper"
	case strings.HasPrefix(s.Key, "http.") && (strings.Contains(s.Key, ".ssl") || strings.HasSuffix(s.Key, ".extraheader")):
		return "changes how the push's connection is verified or what it sends"
	}
	return ""
}

// redirectingEnv names the variables that replace a push's transport, its
// git programs, its credentials or its certificate check; a proxy variable
// counts in either case.
var redirectingEnv = []string{
	"GIT_SSH", "GIT_SSH_COMMAND", "GIT_PROXY_COMMAND", "GIT_EXEC_PATH", "GIT_ASKPASS",
	"GIT_SSL_NO_VERIFY", "GIT_SSL_CAINFO", "GIT_SSL_CAPATH",
	"http_proxy", "https_proxy", "all_proxy",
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
	for name, value := range env.Vars {
		if value == "" {
			continue
		}
		for _, r := range redirectingEnv {
			if name == r || (strings.HasSuffix(r, "_proxy") && strings.EqualFold(name, r)) {
				return refuse("the call's environment sets %s, which redirects the push or replaces how it is made", name)
			}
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

// Names reports whether a remote's URL is the forge repository repo, as
// owner/name, on the forge's host: the whole path of a URL or of an
// scp-style address on that host. A local path names no forge repository.
func Names(remoteURL, host, repo string) bool {
	if repo == "" || host == "" || helperURL.MatchString(remoteURL) {
		return false
	}
	var at, p string
	switch {
	case strings.Contains(remoteURL, "://"):
		u, err := url.Parse(remoteURL)
		if err != nil || (u.Scheme != "https" && u.Scheme != "ssh") {
			return false
		}
		at, p = u.Hostname(), strings.TrimPrefix(u.Path, "/")
	default:
		h, rest, ok := strings.Cut(remoteURL, ":")
		if !ok || strings.Contains(h, "/") {
			return false
		}
		if _, after, found := strings.Cut(h, "@"); found {
			h = after
		}
		at, p = h, rest
	}
	p = strings.TrimSuffix(strings.TrimSuffix(p, "/"), ".git")
	return strings.EqualFold(at, host) && strings.EqualFold(p, repo)
}
