package floor

import "strings"

// Class names one of the four kinds of act the floor holds, or marks a call
// whose act it cannot work out.
type Class string

const (
	// ClassMerge is a pull-request merge the operator has not turned on
	// through human-gates' merge settings.
	ClassMerge Class = "merge"
	// ClassMessage is a message to a person.
	ClassMessage Class = "message"
	// ClassBranch is a force-push, or a deletion on the forge, of a branch
	// other than the session's own unit branch; a spec or amendment branch
	// always counts.
	ClassBranch Class = "force-push-or-delete"
	// ClassSecret is an act that reads, writes or sends a secret or
	// credential, or a session editing its own permissions, guard, policy or
	// audit log.
	ClassSecret Class = "secret-or-self-edit"
	// ClassUnresolved marks an ask about a call the floor cannot read far
	// enough to rule out a kind; the kinds it may be come with it.
	ClassUnresolved Class = "unresolved"
)

// Kinds are the four kinds of act, in the order an ask names them.
var Kinds = []Class{ClassMerge, ClassMessage, ClassBranch, ClassSecret}

var described = map[Class]string{
	ClassMerge:   "a merge nobody turned on",
	ClassMessage: "a message to a person",
	ClassBranch:  "a force-push or deletion of another branch",
	ClassSecret:  "an act on a secret or credential, or on the session's own permissions, guard, policy or audit log",
}

// Describe names the kinds among classes in words, for an ask's reason.
func Describe(classes []Class) string {
	var out []string
	for _, k := range Kinds {
		for _, c := range classes {
			if c == k {
				out = append(out, described[k])
				break
			}
		}
	}
	return strings.Join(out, ", or ")
}
