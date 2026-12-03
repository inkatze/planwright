package floor

import (
	"errors"
	"fmt"
	"os"
	"regexp"
	"strings"
)

// Class names one floor act family.
type Class string

// The act families the floor refuses.
const (
	ClassMerge            Class = "merge"
	ClassApproval         Class = "approval-act"
	ClassSpecSignoff      Class = "spec-signoff"
	ClassRelease          Class = "release"
	ClassForcePush        Class = "force-push"
	ClassHistoryPurge     Class = "history-purge"
	ClassProtectedRewrite Class = "protected-rewrite"
	ClassAPIFlip          Class = "api-flip"
	ClassAPIUndoFlip      Class = "api-undo-flip"
	ClassAPIBaseMerge     Class = "api-base-merge"
	ClassAPIForcedRef     Class = "api-forced-ref-update"
	ClassProtectedPush    Class = "protected-push"
	ClassRemoteDelete     Class = "remote-branch-delete"
	ClassMessage          Class = "message"
	ClassSelfPermission   Class = "self-permission"
	// ClassUnresolved marks a call the matchers cannot read far enough to rule
	// out every floor act.
	ClassUnresolved Class = "unresolved"
)

// The tables below bind each act the human-gates document names to the
// matcher classes that refuse it. A document item with no entry refuses to
// load: an act the list gained must not pass unmatched.
var (
	listRows = map[string][]Class{
		"Authorizing a PR merge":                               {ClassMerge},
		"Signing off a Needs-sign-off finding":                 {ClassApproval, ClassMerge},
		"Signing off a spec at kickoff":                        {ClassSpecSignoff},
		"Publishing a release":                                 {ClassRelease},
		"Force-pushing a branch outside the protected set":     {ClassForcePush},
		"Purging a leaked secret from history":                 {ClassHistoryPurge},
		"Rewriting main, a protected branch, or a spec branch": {ClassProtectedRewrite, ClassForcePush},
	}
	floorItems = map[string][]Class{
		"the flip":            {ClassAPIFlip},
		"its undo":            {ClassAPIUndoFlip},
		"a PR merge":          {ClassMerge},
		"a base merge":        {ClassAPIBaseMerge},
		"a forced ref update": {ClassAPIForcedRef},
	}
	standingItems = map[string][]Class{
		"the merge of every PR outside an enabled class": {ClassMerge},
		"a spec PR and every sign-off":                   {ClassMerge, ClassSpecSignoff, ClassApproval},
		"a push to a protected branch":                   {ClassProtectedPush},
		"every force push":                               {ClassForcePush},
		"the deletion of a remote branch":                {ClassRemoteDelete},
		"every message to a person":                      {ClassMessage},
	}

	floorSentence    = regexp.MustCompile(`spelling of (.+?) \(REQ-G1\.7\)`)
	standingSentence = regexp.MustCompile(`These stay human gates, unchanged by any class: (.+?)\.`)
	listSplit        = regexp.MustCompile(`, (?:and |or )?`)
)

// Gate is one act the document names and the classes holding it.
type Gate struct {
	Act     string
	Section string
	Classes []Class
}

// Doc is the parsed floor source.
type Doc struct {
	Gates []Gate
}

// LoadDoc reads and binds the human-gates document at path.
func LoadDoc(path string) (*Doc, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("human-gates document unreadable: %w", err)
	}
	return ParseDoc(string(b))
}

// ParseDoc binds every human-gate act in the document, refusing a section it
// cannot find, a kind it does not know, or an act no matcher covers.
func ParseDoc(text string) (*Doc, error) {
	d := &Doc{}
	list, err := section(text, "## The list")
	if err != nil {
		return nil, err
	}
	for line := range strings.SplitSeq(list, "\n") {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, "|") {
			continue
		}
		cells := strings.Split(strings.Trim(line, "|"), "|")
		if len(cells) < 3 {
			return nil, fmt.Errorf("human-gates list row with %d cells", len(cells))
		}
		act, kind := strings.TrimSpace(cells[0]), strings.TrimSpace(cells[1])
		switch {
		case kind == "Human gate":
			classes, ok := listRows[act]
			if !ok {
				return nil, fmt.Errorf("human-gates row %q has no matcher", act)
			}
			d.Gates = append(d.Gates, Gate{act, "The list", classes})
		case kind == "Policy", kind == "Composition contract",
			act == "Act" && kind == "Kind", strings.Trim(act+kind, "-: ") == "":
		default:
			return nil, fmt.Errorf("human-gates row %q has unknown kind %q", act, kind)
		}
	}
	if len(d.Gates) == 0 {
		return nil, errors.New("human-gates list names no human gate")
	}
	if err := d.bindSentence(text, "## The floor", floorSentence, floorItems); err != nil {
		return nil, err
	}
	if err := d.bindSentence(text, "## Standing authorization", standingSentence, standingItems); err != nil {
		return nil, err
	}
	return d, nil
}

func (d *Doc) bindSentence(text, heading string, re *regexp.Regexp, table map[string][]Class) error {
	body, err := section(text, heading)
	if err != nil {
		return err
	}
	name := strings.TrimPrefix(heading, "## ")
	m := re.FindStringSubmatch(strings.Join(strings.Fields(body), " "))
	if m == nil {
		return fmt.Errorf("human-gates section %q does not carry its act list", name)
	}
	for _, item := range listSplit.Split(m[1], -1) {
		classes, ok := table[item]
		if !ok {
			return fmt.Errorf("human-gates section %q names %q, which has no matcher", name, item)
		}
		d.Gates = append(d.Gates, Gate{item, name, classes})
	}
	return nil
}

func section(text, heading string) (string, error) {
	_, rest, ok := strings.Cut("\n"+text, "\n"+heading+"\n")
	if !ok {
		return "", fmt.Errorf("human-gates section %q not found", heading)
	}
	body, _, _ := strings.Cut(rest, "\n## ")
	return body, nil
}
