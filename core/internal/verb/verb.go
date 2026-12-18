// Package verb holds the typed verbs: the fixed argument schema of each
// outward act, the match of its identifiers against the session's row, and
// the refusal a verb or the engine returns, with the path it carries.
package verb

import (
	"path"
	"regexp"
	"slices"
	"sort"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

// The typed verbs, one per outward act.
const (
	Push           = "push"
	KickoffPublish = "kickoff-publish"
	PRWrite        = "pr-write"
	PRReview       = "pr-review"
	ReadyFlip      = "ready-flip"
	MergeAdmit     = "merge-admit"
	ThreadReply    = "thread-reply"
	Message        = "message"
	Record         = "record"
	ReleaseCreate  = "release-create"
)

// The options the verbs take.
const (
	Repo        = "repo"
	Branch      = "branch"
	Tag         = "tag"
	Pull        = "pr"
	Issue       = "issue"
	Base        = "base"
	Title       = "title"
	BodyFile    = "body-file"
	AddLabel    = "add-label"
	RemoveLabel = "remove-label"
	Event       = "event"
	Comments    = "comments-file"
	Approval    = "approval"
	Thread      = "thread"
	To          = "to"
	SHA         = "sha"
	Context     = "context"
	State       = "state"
	Description = "description"
	NotesFile   = "notes-file"
	Spec        = "spec"
)

// EventComment is the one review event the review verb posts.
const EventComment = "comment"

var grammars = map[string]*regexp.Regexp{
	Repo:        regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$`),
	Branch:      regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._/-]{0,199}$`),
	Tag:         regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$`),
	Pull:        regexp.MustCompile(`^[1-9][0-9]{0,9}$`),
	Thread:      regexp.MustCompile(`^[A-Za-z0-9_=-]{1,128}$`),
	To:          regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}(?:\[bot\])?$`),
	SHA:         regexp.MustCompile(`^[0-9a-f]{40}$`),
	Context:     regexp.MustCompile(`^planwright/[a-z0-9][a-z0-9/_-]{0,63}$`),
	State:       regexp.MustCompile(`^(?:pending|success|failure|error)$`),
	Event:       regexp.MustCompile(`^comment$`),
	Approval:    regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$`),
	Spec:        regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`),
	Title:       nil,
	Description: nil,
	AddLabel:    nil,
	RemoveLabel: nil,
	BodyFile:    nil,
	NotesFile:   nil,
	Comments:    nil,
}

func init() {
	grammars[Issue], grammars[Base] = grammars[Pull], grammars[Branch]
}

// schema is one verb's fixed arguments. Every option takes one word and is
// given at most once.
type schema struct {
	// positional names the bare words the verb takes, in order.
	positional []string
	required   []string
	optional   []string
	// oneOf holds groups of which exactly one option is given.
	oneOf [][]string
}

var schemas = map[string]schema{
	Push:           {required: []string{Repo}, oneOf: [][]string{{Branch, Tag}}},
	KickoffPublish: {positional: []string{Spec}, optional: []string{Approval}},
	PRWrite: {
		required: []string{Repo}, oneOf: [][]string{{Pull, Branch}},
		optional: []string{Base, Title, BodyFile, AddLabel, RemoveLabel},
	},
	PRReview:      {required: []string{Repo, Pull, Event, BodyFile}, optional: []string{Comments, Approval}},
	ReadyFlip:     {required: []string{Repo, Pull}},
	MergeAdmit:    {required: []string{Repo, Pull}},
	ThreadReply:   {required: []string{Repo, Pull, Thread, BodyFile}, optional: []string{Approval}},
	Message:       {required: []string{Repo, Issue, To, BodyFile}, optional: []string{Approval}},
	Record:        {required: []string{Repo, SHA, Context, State}, optional: []string{Description}},
	ReleaseCreate: {required: []string{Repo, Tag, NotesFile}, optional: []string{Title}},
}

func (s schema) takes(name string) bool {
	if slices.Contains(s.required, name) || slices.Contains(s.optional, name) {
		return true
	}
	for _, g := range s.oneOf {
		if slices.Contains(g, name) {
			return true
		}
	}
	return false
}

// Args are one call's arguments, read against its verb's schema.
type Args struct {
	Verb string
	vals map[string]string
}

// Get returns an option's word, or "" when the call did not give it.
func (a Args) Get(name string) string { return a.vals[name] }

// Has reports whether the call gave the option.
func (a Args) Has(name string) bool {
	_, ok := a.vals[name]
	return ok
}

// Names lists the verbs, sorted.
func Names() []string {
	out := make([]string, 0, len(schemas))
	for n := range schemas {
		out = append(out, n)
	}
	sort.Strings(out)
	return out
}

// Known reports whether name is a verb the core has.
func Known(name string) bool {
	_, ok := schemas[name]
	return ok
}

// malformed refuses a call its verb's schema does not take. The path is the
// verb itself: the same act, spelled as the schema has it.
func malformed(verb, format string, args ...any) *Refusal {
	return Refuse(verb, ByVerb, verb, format, args...)
}

// Parse reads argv against the verb's fixed schema: `--name word` pairs, each
// option once, and the verb's bare words first. Nothing else is taken, so no
// spelling of an argument reaches the act it names.
func Parse(verb string, argv []string) (Args, *Refusal) {
	s, ok := schemas[verb]
	if !ok {
		return Args{}, &Refusal{Verb: verb, Reason: "the core has no such verb"}
	}
	a := Args{Verb: verb, vals: map[string]string{}}
	set := func(name, word string) *Refusal {
		if _, dup := a.vals[name]; dup {
			return malformed(verb, "--%s is given twice", name)
		}
		if !WellFormed(name, word) {
			return malformed(verb, "the %s is not of the form the verb takes", name)
		}
		a.vals[name] = word
		return nil
	}
	words := argv
	for pos := 0; len(words) > 0; {
		word := words[0]
		words = words[1:]
		name, isOption := strings.CutPrefix(word, "--")
		switch {
		case !isOption && len(a.vals) == pos && pos < len(s.positional):
			if r := set(s.positional[pos], word); r != nil {
				return Args{}, r
			}
			pos++
			continue
		case !isOption:
			return Args{}, malformed(verb, "the verb takes no bare word there")
		case !s.takes(name):
			return Args{}, malformed(verb, "the verb takes no such option")
		case len(words) == 0:
			return Args{}, malformed(verb, "--%s has no word", name)
		}
		if r := set(name, words[0]); r != nil {
			return Args{}, r
		}
		words = words[1:]
	}
	for _, name := range append(slices.Clone(s.positional), s.required...) {
		if !a.Has(name) {
			return Args{}, malformed(verb, "the %s is missing", name)
		}
	}
	for _, group := range s.oneOf {
		given := 0
		for _, name := range group {
			if a.Has(name) {
				given++
			}
		}
		if given != 1 {
			return Args{}, malformed(verb, "exactly one of --%s is given", strings.Join(group, ", --"))
		}
	}
	return a, nil
}

// WellFormed holds a word to its option's grammar. A word with no grammar is
// free text or a file's path: short, with no control character, and never
// one that reads as an option.
func WellFormed(name, word string) bool {
	if re := grammars[name]; re != nil {
		if !re.MatchString(word) {
			return false
		}
		if name == Branch || name == Base {
			return plainBranch(word)
		}
		if name == Repo {
			return !strings.HasSuffix(word, ".git")
		}
		return name != Spec || word != "flight"
	}
	return word != "" && len(word) <= 1024 && !strings.HasPrefix(word, "-") &&
		!strings.ContainsFunc(word, unicode.IsControl)
}

// plainBranch refuses the names git itself refuses for a branch, so the word
// is one ref and nothing git expands.
func plainBranch(b string) bool {
	if strings.Contains(b, "..") || strings.Contains(b, "//") || strings.HasSuffix(b, "/") ||
		strings.HasSuffix(b, ".") || strings.HasPrefix(b, "refs/") {
		return false
	}
	for part := range strings.SplitSeq(b, "/") {
		if strings.HasPrefix(part, ".") || strings.HasSuffix(part, ".lock") {
			return false
		}
	}
	return true
}

var (
	specBranch = regexp.MustCompile(`(?i)^planwright/([^/]+)/(spec|spec-rework[^/]*|amendment-[^/]*)$`)
	botLogin   = regexp.MustCompile(`\[bot\]$`)
)

var kickoffBranch = regexp.MustCompile(`^planwright/([a-z0-9][a-z0-9-]{0,63})/(?:spec|amendment-[0-9]+)$`)

// KickoffBranch reports whether the kickoff publish pushes b: a spec's
// sign-off branch or a numbered amendment branch, the spec named as the
// publish takes it. A refusal names the publish as its path only for such a
// branch.
func KickoffBranch(b string) bool {
	m := kickoffBranch.FindStringSubmatch(b)
	return len(m) == 2 && m[1] != "flight"
}

// SpecRefusal refuses a push to the spec branch b, naming the kickoff publish
// when it takes b and otherwise the session the branch belongs to.
func SpecRefusal(v, b, format string, args ...any) *Refusal {
	if KickoffBranch(b) {
		return Refuse(v, ByVerb, KickoffPublish, format, args...)
	}
	return Refuse(v, BySession, call.HeadlessWorker, format, args...)
}

// SpecBranch reports whether b is a spec's sign-off, rework or amendment
// branch, as scripts/policy-guard.sh reads one: the floor's planwright/*/spec,
// or an amendment-* or spec-rework* branch outside the flight namespace, in
// any case.
func SpecBranch(b string) bool {
	m := specBranch.FindStringSubmatch(b)
	return len(m) == 3 && (strings.EqualFold(m[2], "spec") || !strings.EqualFold(m[1], "flight"))
}

// Protected reports whether b is a branch no session pushes: the core's own
// (main, master and every spec branch) and the ones the row adds. It reads
// as scripts/protected-branch.sh does: names and entries compare
// case-folded, without a refs/heads/ prefix, and a glob matches segment by
// segment.
func Protected(row *call.Session, b string) bool {
	b = branchKey(b)
	if b == "main" || b == "master" || SpecBranch(b) {
		return true
	}
	if row == nil {
		return false
	}
	for _, p := range row.Protected {
		if ok, err := path.Match(branchKey(p), b); err != nil || ok {
			// A pattern that cannot be read protects.
			return true
		}
	}
	return false
}

// branchKey is a branch name or entry as the protected set compares it.
func branchKey(b string) string {
	const heads = "refs/heads/"
	if len(b) >= len(heads) && strings.EqualFold(b[:len(heads)], heads) {
		b = b[len(heads):]
	}
	return strings.ToLower(b)
}

// Automated reports whether a login is an automated reviewer's by its name.
func Automated(login string) bool { return botLogin.MatchString(login) }

// elsewhere refuses an identifier the row does not name: the act belongs to
// the session whose row does.
func elsewhere(verb, what string) *Refusal {
	return Refuse(verb, BySession, call.HeadlessWorker, "the %s is not the one this session's row names", what)
}

// Validate holds a parsed call's identifiers to the session's row. A call from
// a session with no row, or of a type the core does not know, is refused.
func Validate(row *call.Session, a Args) *Refusal {
	v := a.Verb
	if row == nil || row.ID == "" || !call.KnownType(row.Type) {
		return Refuse(v, BySession, call.HeadlessWorker, "the session has no readable row")
	}
	if v == KickoffPublish {
		// It names a spec; the branch it publishes is read where it runs.
		return nil
	}
	if row.Repo == "" || !strings.EqualFold(a.Get(Repo), row.Repo) {
		return elsewhere(v, "repository")
	}
	switch v {
	case Push:
		if a.Has(Tag) {
			return releaseOnly(row, a)
		}
		return ownBranch(row, v, a.Get(Branch))
	case ReleaseCreate:
		return releaseOnly(row, a)
	case PRWrite:
		return prWrite(row, a)
	case ThreadReply, Record:
		if v == ThreadReply && (row.PR == "" || a.Get(Pull) != row.PR) {
			return elsewhere(v, "pull request")
		}
	case ReadyFlip:
		// Mission control flips any pull request of its repository.
		if row.Type != call.MissionControl && (row.PR == "" || a.Get(Pull) != row.PR) {
			return elsewhere(v, "pull request")
		}
	case MergeAdmit:
		if row.PR == "" || a.Get(Pull) != row.PR || row.Policy["merge_policy"] != "policy-class" {
			return Held(v, floor.ClassMerge, "no merge setting the operator turned on admits this pull request for this session")
		}
	case Message:
		if !Automated(a.Get(To)) && !a.Has(Approval) {
			return Held(v, floor.ClassMessage, "a message to a person names no approval record")
		}
		if Automated(a.Get(To)) && (row.PR == "" || a.Get(Issue) != row.PR) {
			return elsewhere(v, "pull request")
		}
	}
	return nil
}

// ownBranch passes only the unit branch the row names. A protected branch
// takes its change through a pull request, a spec branch through the kickoff
// publish, and another unit's branch belongs to that unit's session.
func ownBranch(row *call.Session, v, b string) *Refusal {
	switch {
	case SpecBranch(b):
		return SpecRefusal(v, b, "%s is a spec branch, which no unit session pushes", b)
	case Protected(row, b):
		return Refuse(v, ByVerb, PRWrite, "%s is protected: a change reaches it through a pull request", b)
	case row.Branch == "" || b != row.Branch:
		return elsewhere(v, "branch")
	}
	return nil
}

// releaseOnly passes a tag only for the release worker whose launch record
// names that version.
func releaseOnly(row *call.Session, a Args) *Refusal {
	if row.Type != call.HeadlessWorker || row.Release == "" {
		return Refuse(a.Verb, BySession, call.HeadlessWorker, "only a release worker, launched for the release it publishes, publishes a version")
	}
	if a.Get(Tag) != "v"+row.Release {
		return Refuse(a.Verb, BySession, call.HeadlessWorker, "%s is not the version this release worker was launched for", a.Get(Tag))
	}
	return nil
}

// prWrite passes an edit of the row's own pull request, and the opening of a
// draft from the row's own branch. A release worker's relabel of its merged
// release pull request is held to the forge where it runs.
func prWrite(row *call.Session, a Args) *Refusal {
	if a.Has(Branch) {
		if r := ownBranch(row, a.Verb, a.Get(Branch)); r != nil {
			return r
		}
		if !a.Has(Base) || !a.Has(Title) || !a.Has(BodyFile) || a.Has(AddLabel) || a.Has(RemoveLabel) {
			return malformed(a.Verb, "opening a pull request takes its base, title and body file, and nothing else")
		}
		return nil
	}
	if a.Has(Base) {
		return malformed(a.Verb, "an edit does not move a pull request's base")
	}
	if row.Release != "" && row.Type == call.HeadlessWorker {
		if a.Has(Title) || a.Has(BodyFile) || !a.Has(AddLabel) {
			return malformed(a.Verb, "a release worker only relabels its release's pull request")
		}
		return nil
	}
	if row.PR == "" || a.Get(Pull) != row.PR {
		return elsewhere(a.Verb, "pull request")
	}
	return nil
}
