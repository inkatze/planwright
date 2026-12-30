package launchrules

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// PurposeInput is the input's name in a refusal and an event.
const PurposeInput = "purpose"

// ReasonLimit is the longest reason taken, in bytes.
const ReasonLimit = 1000

var launchShape = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._:/-]{0,199}$`)

// Purpose is what a launch is for: the goal it moves, the reason it moves
// none, or, for one sent here from another host, the launch that holds its
// reason there.
type Purpose struct{ Goal, Reason, HeldBy string }

// None says that nothing was given.
func (p Purpose) None() bool { return p == Purpose{} }

// Check says whether each part can stand on a line of a record.
func (p Purpose) Check() error {
	switch {
	case p.Goal != "" && !goalName.MatchString(p.Goal):
		return errors.New("a goal's name is lowercase letters, digits and hyphens, at most 64")
	case strings.TrimSpace(p.Reason) == "-":
		return errors.New("a hyphen, which a row holds for no reason, is no reason")
	case len(p.Reason) > ReasonLimit:
		return fmt.Errorf("a reason is at most %d bytes", ReasonLimit)
	case !utf8.ValidString(p.Reason) || strings.ContainsFunc(p.Reason, func(r rune) bool {
		return unicode.IsControl(r) || unicode.In(r, unicode.Cf, unicode.Zl, unicode.Zp)
	}):
		return errors.New("a reason is one line of plain text")
	case p.HeldBy != "" && !launchShape.MatchString(p.HeldBy):
		return errors.New("a reason is held by a launch's name")
	}
	return nil
}

// Worded is p without a reason that holds no letter and no digit, which states
// nothing.
func (p Purpose) Worded() Purpose {
	if !strings.ContainsFunc(p.Reason, func(r rune) bool {
		// The Hangul fillers are letters that show nothing.
		return (unicode.IsLetter(r) || unicode.IsNumber(r)) && !strings.ContainsRune("\u115f\u1160\u3164\uffa0", r)
	}) {
		p.Reason = ""
	}
	return p
}

func (p Purpose) reasoned() bool { return p.Reason != "" || p.HeldBy != "" }

// ListState is what became of reading the goals list.
type ListState string

// The states. One not named here counts as a setting that cannot be read, and
// ListUnread is a list no launch needed.
const (
	ListUnread        ListState = "unread"
	NoList            ListState = "none"
	ListRead          ListState = "read"
	ListUnreadable    ListState = "unreadable"
	SettingUnreadable ListState = "setting-unreadable"
)

// Listing is the goals list as read for a launch, and why it was not.
type Listing struct {
	State ListState
	Why   string
	List  List
}

// PurposeFact is what a launch gave or took for its purpose.
type PurposeFact string

// The facts.
const (
	Without         PurposeFact = "none"
	OnList          PurposeFact = "listed-goal"
	OffList         PurposeFact = "unlisted-goal"
	Stated          PurposeFact = "reason"
	Taken           PurposeFact = "taken"
	TakenUnreadable PurposeFact = "taken-unreadable"
	Replayed        PurposeFact = "replayed"
)

// Ask is the launch the rules judge.
type Ask struct {
	// Kind is the launch's kind or settings profile, empty for none.
	Kind  string
	Given Purpose
	// Queued says the launch is replayed from the usage hold's queue, which
	// judged its purpose when it took it.
	Queued bool
}

// Reads is where the rules read from, each asked at most once and only where
// the answer turns on it.
type Reads struct {
	List func(context.Context) Listing
	// Taken is the purpose recorded for this work, else that of the session
	// that starts it, else none.
	Taken func(context.Context) (Purpose, error)
}

// changesNothing are the kinds whose settings profile changes no repository.
var changesNothing = []string{"mission-control", "tower", "orchestrator"}

// Asked says whether a launch of kind is asked what it is for.
func Asked(kind string) bool { return !slices.Contains(changesNothing, kind) }

// Judge judges one launch.
func Judge(ctx context.Context, a Ask, r Reads) Judgement {
	a.Given = a.Given.Worded()
	j := Judgement{Facts: Facts{Asked: Asked(a.Kind)}}
	if !j.Facts.Asked {
		j.Facts.Purpose, j.Facts.List, j.Purpose = Without, ListUnread, a.Given
		j.keepListed(ctx, r)
		return j
	}
	j.purpose(ctx, a, r)
	return j
}

func (j *Judgement) purpose(ctx context.Context, a Ask, r Reads) {
	f := &j.Facts
	f.Purpose, f.List, j.Purpose = Without, ListUnread, a.Given
	why := ""
	switch {
	case a.Queued:
		f.Purpose = Replayed
		if a.Given.None() {
			if p, err := r.Taken(ctx); err == nil {
				j.Purpose, j.Taken = p, !p.None()
			}
		}
	case a.Given.reasoned():
		f.Purpose = Stated
		j.keepListed(ctx, r)
	case a.Given.Goal == "":
		j.Purpose = Purpose{}
		p, err := r.Taken(ctx)
		switch {
		case err != nil:
			f.Purpose, why = TakenUnreadable, err.Error()
		case !p.None():
			f.Purpose, j.Purpose, j.Taken = Taken, p, true
		}
	}
	var l Listing
	if f.Purpose == Without || f.Purpose == TakenUnreadable {
		l = r.List(ctx)
		if !slices.Contains([]ListState{NoList, ListRead, ListUnreadable}, l.State) {
			l.State = SettingUnreadable
		}
		f.List = l.State
		if f.Purpose != TakenUnreadable || l.State == SettingUnreadable {
			why = l.Why
		}
		if a.Given.Goal != "" {
			f.Purpose = OffList
			if slices.Contains(l.List.Names(), a.Given.Goal) {
				f.Purpose = OnList
			}
		}
	}
	switch purposeVerdict(*f) {
	case unreadable:
		j.Holds = append(j.Holds, Hold{Input: PurposeInput, Unreadable: true, Why: why})
	case held:
		j.Holds = append(j.Holds, Hold{Input: PurposeInput, Why: missing(a.Given.Goal, l)})
	case passes:
	}
}

// keepListed drops a goal that nothing asked for and no list holds, so that
// what is recorded names one from the list. Whether the launch passes does not
// turn on it.
func (j *Judgement) keepListed(ctx context.Context, r Reads) {
	goal := j.Purpose.Goal
	if goal == "" {
		return
	}
	if l := r.List(ctx); l.State != NoList && (l.State != ListRead || !slices.Contains(l.List.Names(), goal)) {
		j.Purpose.Goal, j.Dropped = "", goal
	}
}

func missing(goal string, l Listing) string {
	switch {
	case goal != "":
		return fmt.Sprintf("goal %q is not on the list; %s", goal, l.List.said())
	case l.State == ListUnreadable:
		return "it names no goal and states no reason, and the goals list cannot be read"
	}
	return "it names no goal and states no reason; " + l.List.said()
}

// MustAllow are the launches the rules let through, asserted here: no refusal
// of one was ever recorded, since none of them is a tool call.
var MustAllow = []Case{
	{"a session that changes no repository", Facts{Purpose: Without, List: ListUnread}},
	{"a listed goal", Facts{Asked: true, Purpose: OnList, List: ListRead}},
	{"a stated reason", Facts{Asked: true, Purpose: Stated, List: ListUnread}},
	{"a purpose taken from this work's record or its starter", Facts{Asked: true, Purpose: Taken, List: ListUnread}},
	{"a replay from the queue", Facts{Asked: true, Purpose: Replayed, List: ListUnread}},
	{"no list and nothing given", Facts{Asked: true, Purpose: Without, List: NoList}},
	{"no list and a goal", Facts{Asked: true, Purpose: OffList, List: NoList}},
	{"no list and a starter that cannot be read", Facts{Asked: true, Purpose: TakenUnreadable, List: NoList}},
	{"a finished task, or one of a plan that is not signed", Facts{Asked: true, Purpose: Stated, List: ListUnread, Task: NotHeld}},
	{"a dispatched task", Facts{Asked: true, Purpose: Taken, List: ListUnread, Task: Dispatched}},
	{"a dispatched task with no list", Facts{Asked: true, Purpose: Without, List: NoList, Task: Dispatched}},
	{"a task whose pull request is open", Facts{Asked: true, Purpose: Stated, List: ListUnread, Task: OpenPull}},
}
