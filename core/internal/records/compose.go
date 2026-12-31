package records

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

// Want is an act a session needs the operator's approval for, and what the
// record written from the answer will name.
type Want struct {
	Act, Target, Commit string
	// Text is the exact text the act sends, "" for an act that sends none.
	Text string
	// Scope, when not "", asks for a record that answers more than once,
	// until Expires.
	Scope   string
	Expires time.Time
}

// maxShown is the longest text a question shows. The operator approves what
// they read, so a longer one is refused, never cut.
const maxShown = 4000

// phrase is how the core puts one act to the operator: the question, with
// the target and the commit in place, and the approving option's label.
type phrase struct {
	ask, yes string
	sends    bool
}

var phrases = map[string]phrase{
	store.ActReadyFlip:       {"Should pull request %s be marked ready for review, at commit %s?", "Mark it ready", false},
	verb.KickoffPublish:      {"Should the branch %s be published, at commit %s?", "Publish it", false},
	verb.Message:             {"Should this message be sent to %s?", "Send it", true},
	verb.PRReview:            {"Should this review be posted on %s?", "Post it", true},
	liveswitch.ActOn:         {"Should %s start deciding for real, at version %s?", "Turn it on", false},
	liveswitch.ActOff:        {"Should %s stop deciding, at version %s?", "Turn it off", false},
	liveswitch.ActTrial:      {"Should %s go back to its trial, at version %s?", "Start the trial again", false},
	store.ActKillSwitch:      {"Should every session go back to the shell scripts (the kill switch for the %s), at commit %s?", "Throw the switch", false},
	store.ActKillSwitchReset: {"Should the kill switch for the %s be reset, at commit %s?", "Reset the switch", false},
	store.ActHostEnable:      {"Should this computer be allowed to run planwright's %s, at commit %s?", "Allow it", false},
	store.ActHostDisable:     {"Should this computer stop running planwright's %s, at commit %s?", "Stop it", false},
}

// readable refuses a character the operator would not see as it is.
func readable(s string) bool {
	return !strings.ContainsFunc(s, func(r rune) bool { return r != '\n' && !unicode.IsPrint(r) })
}

// word reports a name shown inside a sentence: one line, no spaces.
func word(s string) bool { return readable(s) && !strings.ContainsFunc(s, unicode.IsSpace) }

// Compose is the selector question that asks the operator for w, in the
// core's own words, and the label of the answer that approves it. A session
// shows it as it is: one changed in any part is another question.
func Compose(w Want) (json.RawMessage, string, error) {
	p, ok := phrases[w.Act]
	switch {
	case !ok:
		return nil, "", fmt.Errorf("records: no approval record answers for %q", w.Act)
	case w.Target == "" || !word(w.Target) || !word(w.Commit):
		return nil, "", errors.New("records: the target and the commit are each one plain word")
	case p.sends && w.Text == "":
		return nil, "", errors.New("records: the act sends a text, which the question must show")
	case p.sends && w.Commit != "" || !p.sends && w.Text != "":
		return nil, "", errors.New("records: an act names a commit or the text it sends, not both")
	case !p.sends && w.Commit == "":
		return nil, "", errors.New("records: the act needs the commit it applies to")
	case len(w.Text) > maxShown:
		return nil, "", fmt.Errorf("records: the text is %d bytes, and a question shows at most %d", len(w.Text), maxShown)
	case !readable(w.Text) || !word(strings.ReplaceAll(w.Scope, " ", "")):
		return nil, "", errors.New("records: the text or the scope holds a character that would not be seen")
	case (w.Scope == "") != w.Expires.IsZero():
		return nil, "", errors.New("records: a scope and its end go together")
	}
	ask := fmt.Sprintf(p.ask, w.Target)
	if !p.sends {
		ask = fmt.Sprintf(p.ask, w.Target, w.Commit)
	}
	does := "It is done once, for exactly this and nothing else."
	if w.Scope != "" {
		does = fmt.Sprintf("It may be done more than once for exactly this, for %s, only until %s.", w.Scope, w.Expires.UTC().Format("2006-01-02 15:04 UTC"))
	}
	if p.sends {
		does += " The text, whole:\n\n" + w.Text
	}
	type option struct {
		Label       string `json:"label"`
		Description string `json:"description"`
	}
	b, err := json.Marshal(struct {
		Question string   `json:"question"`
		Header   string   `json:"header"`
		Multi    bool     `json:"multiSelect"`
		Options  []option `json:"options"`
	}{ask, "Approval", false, []option{
		{p.yes, does},
		{"No", "Nothing is done; it does not stop anyone from asking again."},
	}})
	return b, p.yes, err
}
