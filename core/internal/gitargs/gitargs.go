// Package gitargs holds the settings every git the core runs itself carries.
package gitargs

// settings keep a git run from executing a command a session could have
// configured: a command-line setting outranks every config file, and git
// passes it on to any git it starts for a submodule. push.recurseSubmodules
// stays out: the push transport check refuses it from any call, and with
// submodule.recurse off only the repository's own setting could turn it on,
// which that check refuses too.
var settings = []string{
	"-c", "core.fsmonitor=false",
	"-c", "diff.ignoreSubmodules=all",
	"-c", "status.submoduleSummary=false",
	"-c", "submodule.recurse=false",
}

// Hardened prefixes args with those settings.
func Hardened(args ...string) []string {
	return append(append(make([]string, 0, len(settings)+len(args)), settings...), args...)
}
