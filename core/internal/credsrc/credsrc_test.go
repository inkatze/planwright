package credsrc

import (
	"slices"
	"testing"
)

// REQ-D1.5: the catalog names every kind of forge credential source (config
// files, agent sockets, credential helpers, token variables).
func TestTheCatalogNamesEachKindOfSource(t *testing.T) {
	sources := Sources()
	kinds := map[Kind]bool{}
	for _, s := range sources {
		kinds[s.Kind] = true
	}
	for _, k := range []Kind{File, Socket, Env} {
		if !kinds[k] {
			t.Errorf("the catalog names no %s", k)
		}
	}
	for _, name := range []string{
		"GH_TOKEN", "GITHUB_TOKEN", "SSH_AUTH_SOCK", "HOMEBREW_GITHUB_API_TOKEN", "GITLAB_ACCESS_TOKEN", "OAUTH_TOKEN",
	} {
		if !slices.Contains(sources, Source{Env, name}) {
			t.Errorf("the catalog lacks the variable %s", name)
		}
	}
	for _, p := range []string{"~/.config/gh", "~/.git-credentials", "~/.ssh", "~/.config/github-copilot", "~/.docker/config.json"} {
		if !slices.Contains(sources, Source{File, p}) {
			t.Errorf("the catalog lacks %s", p)
		}
	}
	for name, text := range map[string]string{
		"an unknown kind": "token\tX\n", "no tab": "env GH_TOKEN\n", "a relative file": "file\t.netrc\n",
		"a third column": "env\tX\ty\n", "a bad variable": "env\tA-B\n", "a home-relative variable": "env\t~/x\n",
		"a dot segment": "file\t~/./x\n", "a trailing slash": "file\t~/x/\n", "an empty segment": "file\t~//x\n",
		"a climb": "file\t~/x/../y\n",
	} {
		if _, err := Parse(text); err == nil {
			t.Errorf("%s was read", name)
		}
	}
	if got := (Source{File, "~/.config/gh"}).Rendered("/"); got != "/.config/gh" {
		t.Errorf("a source under the root home renders %s", got)
	}
}

// A variable that moves a credential source moves the path a launch hides.
func TestEachMoverMovesItsSources(t *testing.T) {
	files, err := Files("/home/u", map[string]string{
		"GH_CONFIG_DIR": "/m/gh", "GLAB_CONFIG_DIR": "/m/glab", "HUB_CONFIG": "/m/hub.yml",
		"GCM_PLAINTEXT_STORE_PATH": "/m/gcm", "DOCKER_CONFIG": "/m/docker",
		"XDG_CONFIG_HOME": "/m/cfg", "XDG_CACHE_HOME": "/m/cache",
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{
		"/m/gh", "/m/glab", "/m/hub.yml", "/m/gcm", "/m/docker/config.json", "/m/cfg/gh", "/m/cfg/glab-cli",
		"/m/cfg/git/credentials", "/m/cache/git/credential", "/home/u/.config/gh", "/home/u/.docker/config.json",
	} {
		if !slices.Contains(files, p) {
			t.Errorf("the hidden files lack %s: %q", p, files)
		}
	}
	for name, env := range map[string]map[string]string{
		"a relative directory":        {"GH_CONFIG_DIR": "gh"},
		"the root":                    {"XDG_CONFIG_HOME": "/"},
		"a glob":                      {"DOCKER_CONFIG": "/opt/*"},
		"a variable it does not know": {"HOME": "/elsewhere"},
	} {
		if _, err := Files("/home/u", env); err == nil {
			t.Errorf("%s was read", name)
		}
	}
}

func TestNamesAreTheSourcesBelowTheHome(t *testing.T) {
	names := Names()
	for _, want := range [][]string{{".config", "gh"}, {".netrc"}, {".docker", "config.json"}, {".cache", "git", "credential"}} {
		if !slices.ContainsFunc(names, func(n []string) bool { return slices.Equal(n, want) }) {
			t.Errorf("the names lack %q: %q", want, names)
		}
	}
}
