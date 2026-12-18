package push

import (
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/verb"
)

const home = "/home/op"

func listing(settings ...Setting) string {
	var out strings.Builder
	for _, s := range settings {
		out.WriteString(s.Scope + "\x00" + s.Origin + "\x00" + s.Key + "\n" + s.Value + "\x00")
	}
	return out.String()
}

func origin() Setting {
	return Setting{Scope: "local", Origin: "file:.git/config", Key: "remote.origin.url", Value: "git@github.com:acme/widgets.git"}
}

func TestSettingsAreReadAsGitListsThem(t *testing.T) {
	got, err := ParseSettings("local\x00file:.git/config\x00core.bare\x00" + listing(origin()) + "command\x00command line:\x00core.sshcommand\nssh -i k\x00")
	want := []Setting{
		{Scope: "local", Origin: "file:.git/config", Key: "core.bare"},
		origin(),
		{Scope: "command", Origin: "command line:", Key: "core.sshcommand", Value: "ssh -i k"},
	}
	if err != nil || len(got) != len(want) {
		t.Fatalf("%+v, %v", got, err)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("setting %d: %+v", i, got[i])
		}
	}
	if got, err := ParseSettings(""); err != nil || len(got) != 0 {
		t.Errorf("an empty listing: %+v, %v", got, err)
	}
	for _, bad := range []string{"local\x00file:x\x00", "local\x00", "local\x00file:x\x00k\nv"} {
		if _, err := ParseSettings(bad); err == nil {
			t.Errorf("%q was read", bad)
		}
	}
}

// The redirecting settings REQ-D1.15 names, each as git lists it.
var redirects = map[string]Setting{
	"a second URL":           {Key: "remote.origin.pushurl", Value: "git@evil.example:acme/widgets.git"},
	"a rewritten URL":        {Key: "url.git@evil.example:.insteadof", Value: "git@github.com:"},
	"a rewritten push URL":   {Key: "url.git@evil.example:.pushinsteadof", Value: "git@github.com:"},
	"a remote helper":        {Key: "remote.origin.vcs", Value: "ext"},
	"a replaced ssh command": {Key: "core.sshcommand", Value: "ssh -o ProxyCommand=x"},
	"a proxy command":        {Key: "core.gitproxy", Value: "/tmp/proxy"},
	"a proxy":                {Key: "http.proxy", Value: "http://evil.example"},
	"a proxy for one URL":    {Key: "http.https://github.com/.proxy", Value: "http://evil.example"},
	"a proxy for the remote": {Key: "remote.origin.proxy", Value: "http://evil.example"},
	"a replaced receiver":    {Key: "remote.origin.receivepack", Value: "/tmp/receive"},
	"a replaced uploader":    {Key: "remote.origin.uploadpack", Value: "/tmp/upload"},
	"an askpass program":     {Key: "core.askpass", Value: "/tmp/askpass"},
	"a credential helper":    {Key: "credential.helper", Value: "!/tmp/helper"},
	"a helper for one URL":   {Key: "credential.https://github.com.helper", Value: "!/tmp/helper"},
	"no certificate check":   {Key: "http.sslverify", Value: "false"},
	"no check for one URL":   {Key: "http.https://github.com/.sslverify", Value: "false"},
	"another certificate":    {Key: "http.sslcainfo", Value: "/tmp/ca.pem"},
	"an extra header":        {Key: "http.extraheader", Value: "Authorization: x"},
	"a header for one URL":   {Key: "http.https://github.com/.extraheader", Value: "Authorization: x"},
	"an ssh variant":         {Key: "ssh.variant", Value: "simple"},
}

func at(scope, where string, s Setting) Setting {
	s.Scope, s.Origin = scope, where
	return s
}

// REQ-D1.15: a setting read from the user's or the system's own configuration
// refuses no push.
func TestTheOperatorsOwnConfigurationRefusesNoPush(t *testing.T) {
	env := Env{Home: home, Vars: map[string]string{"HOME": home, "XDG_CONFIG_HOME": home + "/.config", "GIT_TERMINAL_PROMPT": "0"}}
	for name, s := range redirects {
		for scope, where := range map[string]string{"global": "file:" + home + "/.gitconfig", "system": "file:/etc/gitconfig"} {
			if r := Transport(verb.Push, "origin", []Setting{origin(), at(scope, where, s)}, env); r != nil {
				t.Errorf("%s in the %s configuration: %v", name, scope, r)
			}
		}
	}
	if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home}); r != nil {
		t.Errorf("a plain remote: %v", r)
	}
	// Another remote's settings are not this push's.
	other := Setting{Scope: "local", Origin: "file:.git/config", Key: "remote.fork.pushurl", Value: "git@github.com:me/widgets.git"}
	if r := Transport(verb.Push, "origin", []Setting{origin(), other}, Env{Home: home}); r != nil {
		t.Errorf("another remote's push URL: %v", r)
	}
}

// REQ-D1.15: the same setting read from the repository, the worktree or the
// call is refused.
func TestARedirectFromTheRepositoryOrTheCallIsRefused(t *testing.T) {
	env := Env{Home: home, Vars: map[string]string{"HOME": home}}
	for name, s := range redirects {
		for scope, where := range map[string]string{
			"local": "file:.git/config", "worktree": "file:.git/worktrees/w/config.worktree", "command": "command line:",
			"unknown": "blob:abc",
		} {
			r := Transport(verb.Push, "origin", []Setting{origin(), at(scope, where, s)}, env)
			if r == nil {
				t.Errorf("%s at the %s scope passed", name, scope)
				continue
			}
			if err := verb.Check(r, nil); err != nil {
				t.Error(err)
			}
		}
	}
	second := origin()
	second.Value = "git@evil.example:acme/widgets.git"
	for name, settings := range map[string][]Setting{
		"a second URL for the remote": {origin(), second},
		"a helper as the URL":         {{Scope: "local", Origin: "file:.git/config", Key: "remote.origin.url", Value: "ext::sh -c 'x' acme/widgets"}},
		"no URL at all":               {},
	} {
		if r := Transport(verb.Push, "origin", settings, env); r == nil {
			t.Errorf("%s passed", name)
		}
	}
}

// The call carries only what a push may: any git variable outside a short
// allowlist is refused, and so is any key of a transport namespace (URL
// rewrites, credentials, HTTP, ssh, protocols) or of the remote outside its
// refspec and fetch settings. A key nobody listed is refused, not passed.
func TestTheCallCarriesOnlyWhatAPushMay(t *testing.T) {
	base := map[string]string{"HOME": home}
	for _, name := range []string{
		"GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_PARAMETERS", "GIT_TRACE_PACKET",
		"GIT_TRACE2_EVENT", "GIT_NEW_THING", "GIT_DIR", "Http_Proxy", "HTTP_PROXY",
		"SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "LD_PRELOAD", "LD_LIBRARY_PATH", "DYLD_INSERT_LIBRARIES",
		"DYLD_LIBRARY_PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE", "SSLKEYLOGFILE",
		"OPENSSL_CONF", "OPENSSL_ENGINES", "OPENSSL_MODULES", "GCONV_PATH", "GNUTLS_SYSTEM_PRIORITY_FILE",
	} {
		vars := map[string]string{"HOME": home, name: "x"}
		if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: vars}); r == nil {
			t.Errorf("the environment variable %s passed", name)
		}
	}
	// git turns TLS verification off when GIT_SSL_NO_VERIFY merely exists.
	for _, name := range []string{"GIT_SSL_NO_VERIFY", "GIT_SSH_COMMAND", "https_proxy"} {
		vars := map[string]string{"HOME": home, name: ""}
		if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: vars}); r == nil {
			t.Errorf("the empty environment variable %s passed", name)
		}
	}
	for _, name := range []string{
		"GIT_TERMINAL_PROMPT", "GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_DATE",
		"GIT_CONFIG_NOSYSTEM", "NO_PROXY", "no_proxy", "PATH", "LANG", "SSH_AUTH_SOCK",
	} {
		vars := map[string]string{"HOME": home, name: "x"}
		if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: vars}); r != nil {
			t.Errorf("the environment variable %s: %v", name, r)
		}
	}
	for _, key := range []string{
		"http.postbuffer", "http.https://github.com/.cookiefile", "protocol.allow", "protocol.ext.allow",
		"credential.username", "url.x.insteadof", "ssh.variant", "core.sshcommand", "remote.origin.mirror",
		"remote.origin.newsetting", "push.recursesubmodules",
	} {
		s := Setting{Scope: "local", Origin: "file:.git/config", Key: key, Value: "x"}
		if r := Transport(verb.Push, "origin", []Setting{origin(), s}, Env{Home: home, Vars: base}); r == nil {
			t.Errorf("the setting %s passed", key)
		}
	}
	for _, key := range []string{
		"remote.origin.fetch", "remote.origin.push", "remote.origin.tagopt", "remote.origin.prune",
		"remote.fork.pushurl", "branch.main.remote", "core.hookspath", "core.filemode", "user.name", "push.default",
	} {
		s := Setting{Scope: "local", Origin: "file:.git/config", Key: key, Value: "x"}
		if r := Transport(verb.Push, "origin", []Setting{origin(), s}, Env{Home: home, Vars: base}); r != nil {
			t.Errorf("the setting %s: %v", key, r)
		}
	}
	// With several set, the refusal names the same one every time.
	vars := map[string]string{"HOME": home, "GIT_SSH": "x", "GIT_ASKPASS": "x", "https_proxy": "x", "GIT_EXEC_PATH": "x"}
	first := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: vars})
	for range 20 {
		if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: vars}); r == nil || first == nil || r.Reason != first.Reason {
			t.Fatalf("the refusal changed between runs: %v then %v", first, r)
		}
	}
	if !strings.Contains(first.Reason, "GIT_ASKPASS") {
		t.Errorf("the refusal does not name the first variable in order: %v", first)
	}
}

// REQ-D1.15: the call's environment redirects too, and one that repoints the
// user's or the system's configuration makes that file the call's.
func TestARedirectFromTheEnvironmentIsRefused(t *testing.T) {
	for _, name := range []string{
		"GIT_SSH", "GIT_SSH_COMMAND", "GIT_PROXY_COMMAND", "GIT_EXEC_PATH", "GIT_ASKPASS",
		"GIT_SSL_NO_VERIFY", "GIT_SSL_CAINFO", "http_proxy", "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy",
	} {
		env := Env{Home: home, Vars: map[string]string{"HOME": home, name: "/tmp/x"}}
		r := Transport(verb.Push, "origin", []Setting{origin()}, env)
		if r == nil {
			t.Errorf("%s passed", name)
			continue
		}
		if err := verb.Check(r, nil); err != nil {
			t.Error(err)
		}
	}
	global := at("global", "file:/w/unit/.gitconfig", redirects["a replaced ssh command"])
	system := at("system", "file:/tmp/sys", redirects["a rewritten URL"])
	for name, c := range map[string]struct {
		vars map[string]string
		s    Setting
	}{
		"a user configuration repointed into the repository": {map[string]string{"HOME": home, "GIT_CONFIG_GLOBAL": "/w/unit/.gitconfig"}, global},
		"a user configuration repointed outside it":          {map[string]string{"HOME": home, "GIT_CONFIG_GLOBAL": "/tmp/elsewhere"}, global},
		"a home that is not the operator's":                  {map[string]string{"HOME": "/w/unit"}, global},
		"no home at all":                                     {map[string]string{}, global},
		"a repointed XDG directory":                          {map[string]string{"HOME": home, "XDG_CONFIG_HOME": "/w/unit/x"}, global},
		"a repointed system configuration":                   {map[string]string{"HOME": home, "GIT_CONFIG_SYSTEM": "/tmp/sys"}, system},
	} {
		if r := Transport(verb.Push, "origin", []Setting{origin(), c.s}, Env{Home: home, Vars: c.vars}); r == nil {
			t.Errorf("%s passed", name)
		}
		// A repointed file that redirects nothing refuses nothing.
		if r := Transport(verb.Push, "origin", []Setting{origin()}, Env{Home: home, Vars: c.vars}); r != nil {
			t.Errorf("%s, redirecting nothing: %v", name, r)
		}
	}
	// A home the core cannot learn makes the user's file the call's.
	if r := Transport(verb.Push, "origin", []Setting{origin(), global}, Env{Vars: map[string]string{"HOME": home}}); r == nil {
		t.Error("an unknown home passed a redirect from the user's configuration")
	}
	// The system's file is not repointed by a repointed home.
	sys := at("system", "file:/etc/gitconfig", redirects["a rewritten URL"])
	if r := Transport(verb.Push, "origin", []Setting{origin(), sys}, Env{Home: home, Vars: map[string]string{"HOME": "/w/unit"}}); r != nil {
		t.Errorf("the system's own configuration under a repointed home: %v", r)
	}
}

// The remote the push goes to is the repository the session's row names, on
// the forge's own host: a local path, or another host serving the same path,
// is not it.
func TestTheRemoteIsTheRowsRepository(t *testing.T) {
	for url, want := range map[string]bool{
		"git@github.com:acme/widgets.git":              true,
		"git@github.com:acme/widgets":                  true,
		"https://github.com/acme/widgets.git":          true,
		"https://github.com/Acme/Widgets/":             true,
		"ssh://git@github.com/acme/widgets.git":        true,
		"ssh://git@GitHub.com:22/acme/widgets.git":     true,
		"https://token@github.com/acme/widgets.git":    true,
		"work:acme/widgets.git":                        false,
		"/srv/git/acme/widgets.git":                    false,
		"file:///srv/git/acme/widgets.git":             false,
		"http://github.com/acme/widgets.git":           false,
		"git://github.com/acme/widgets.git":            false,
		"./acme/widgets.git":                           false,
		"https://evil.example/acme/widgets.git":        false,
		"git@evil.example:acme/widgets.git":            false,
		"https://github.com.evil.example/acme/widgets": false,
		"git@github.com:acme/widgets-fork.git":         false,
		"git@github.com:evil/widgets.git":              false,
		"git@github.com:evil/acme/widgets.git":         false,
		"https://github.com/acme/widgets.git/x":        false,
		"acme/widgets":                                 false,
		"":                                             false,
	} {
		if got := Names(url, "github.com", "acme/widgets"); got != want {
			t.Errorf("%q: %v", url, got)
		}
	}
	if Names("git@github.com:acme/widgets.git", "github.com", "") {
		t.Error("a row with no repository named a remote")
	}
	if Names("git@github.com:acme/widgets.git", "", "acme/widgets") {
		t.Error("a remote was named with no forge host to hold it to")
	}
}

// git lists a remote's push URLs one per line, and a URL may hold a space.
func TestPushURLsAreLines(t *testing.T) {
	for out, want := range map[string][]string{
		"":                                     nil,
		"\n":                                   nil,
		"https://github.com/acme/my repo\n":    {"https://github.com/acme/my repo"},
		"git@github.com:a/b.git\n/srv/b.git\n": {"git@github.com:a/b.git", "/srv/b.git"},
		"a b\r\nc\r\n":                         {"a b", "c"},
	} {
		if got := URLs(out); !slices.Equal(got, want) {
			t.Errorf("URLs(%q) = %q, want %q", out, got, want)
		}
	}
}
