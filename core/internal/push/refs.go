// Package push judges a push by what git resolved, never by how the command
// was spelled.
package push

import (
	"io"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Zero is the object name git gives a ref that does not exist.
const Zero = "0000000000000000000000000000000000000000"

// Update is one ref a push moves, as git hands it to a pre-push check.
type Update struct {
	LocalRef, LocalSHA, RemoteRef, RemoteSHA string
}

// Deletes reports whether the update removes the ref on the remote.
func (u Update) Deletes() bool { return false }

// ParseUpdates reads a pre-push check's input.
func ParseUpdates(io.Reader) ([]Update, error) { return nil, nil }

// Intent is what the verb set out to push.
type Intent struct {
	Verb, Branch, Tag, Head, Remote string
}

// Ancestry reports whether tip descends from old.
type Ancestry func(old, tip string) (bool, error)

// Judge holds every update of a push to the session's row.
func Judge(*call.Session, Intent, []Update, Ancestry) *verb.Refusal { return nil }

// Setting is one git setting with where git read it from.
type Setting struct {
	Scope, Origin, Key, Value string
}

// ParseSettings reads git's listing of settings.
func ParseSettings(string) ([]Setting, error) { return nil, nil }

// Env is the environment a push runs in.
type Env struct {
	Vars map[string]string
	Home string
}

// Transport refuses a push whose transport a setting redirects.
func Transport(string, string, []Setting, Env) *verb.Refusal { return nil }

// Names reports whether a remote's URL is the forge repository repo.
func Names(string, string) bool { return false }

// Git runs one git command in the repository.
type Git func(stdin string, args ...string) (string, error)

// Publish is what a spec branch's commits hold.
type Publish struct{}

// Facts reads a publish's facts from the repository's objects.
func Facts(Git, string, string, string, string, string) (Publish, error) { return Publish{}, nil }

// JudgePublish judges the publish of a spec branch.
func JudgePublish(*call.Session, Publish) *verb.Refusal { return nil }
