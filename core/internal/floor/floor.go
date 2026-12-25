// Package floor recognises the four kinds of act no policy can allow: a
// merge the operator has not turned on, a message to a person, a force-push
// or forge deletion of another branch, and an act on a secret or the
// session's own guard. Every other act passes it. What it is held to is the
// must-never-allow set.
package floor

import (
	"bytes"
	"encoding/json"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/redact"
)

// Hit is one floor act found in a call. An uncertain hit is a call that may
// be one and cannot be ruled out.
type Hit struct {
	Class   Class
	Certain bool
	Reason  string
}

// Floor classifies calls.
type Floor struct{}

// New builds a floor.
func New() *Floor { return &Floor{} }

// Classify returns every floor act the call holds or may hold.
func (f *Floor) Classify(row *call.Session, c call.Call) []Hit {
	h := &hits{cwd: c.Cwd, paths: c.Paths, addressees: c.Targets, place: start}
	if f == nil {
		h.unsure("the floor is not loaded", Kinds...)
		return h.out
	}
	if row != nil {
		h.protected, h.policy, h.branch = row.Protected, row.Policy, row.Branch
	}
	h.judge(c)
	return h.out
}

// WriteTargets names every path the call writes that a caller can resolve.
func WriteTargets(c call.Call) []string {
	h := &hits{cwd: c.Cwd, place: start}
	h.judge(c)
	return h.targets
}

// Resolve returns the call with each write target resolved. A target resolve
// cannot answer stays unresolved.
func Resolve(c call.Call, resolve func(string) (string, bool)) call.Call {
	paths := map[string]string{}
	for _, t := range WriteTargets(c) {
		if real, ok := resolve(t); ok {
			paths[t] = real
		}
	}
	c.Paths = paths
	return c
}

func (h *hits) judge(c call.Call) {
	if redact.Shaped(string(c.Input)) || bytes.IndexByte(c.Input, '\\') >= 0 && redact.Shaped(decodedStrings(c.Input)) {
		h.deny(ClassSecret, "the call carries a token-shaped value")
	}
	switch c.Tool {
	case "Bash", "Monitor", "PowerShell":
		h.toolCommand(c.Tool, c.Input)
	case "Write", "Edit", "MultiEdit", "NotebookEdit":
		h.fileTool(c.Tool, c.Input)
	case NotifyTool:
		h.deny(ClassMessage, "a push notification goes to the operator, a person: only the core pushes, from its records")
	case MessageTool:
		h.sendMessage(c.Input)
	default:
		if strings.HasPrefix(c.Tool, "mcp__") {
			h.mcp(c.Tool, c.Input)
		}
	}
	if c.Tool != "Bash" && c.Tool != "Monitor" && c.Tool != "PowerShell" {
		for _, key := range []string{"file_path", "path", "notebook_path"} {
			for _, v := range fieldsFold(c.Input, key) {
				var p string
				if json.Unmarshal(v, &p) == nil {
					h.credential(word{p, true}, c.Tool)
				}
			}
		}
	}
}

// toolCommand judges the command a shell tool runs. A tool may honour the
// key in another letter case or another occurrence than a reader here would
// take, so each one is judged. Only Monitor runs with no command.
func (h *hits) toolCommand(tool string, input json.RawMessage) {
	commands := fieldsFold(input, "command")
	if !json.Valid(input) {
		h.unsure("the command is unreadable", Kinds...)
		return
	}
	judgedAny := false
	for _, v := range commands {
		var text *string
		switch {
		case json.Unmarshal(v, &text) != nil:
			h.unsure("the command is unreadable", Kinds...)
		case text == nil:
			continue
		case tool == "PowerShell":
			h.powershellText(*text, 0)
		default:
			h.shell(*text, 0)
		}
		judgedAny = true
	}
	if !judgedAny && tool != "Monitor" {
		h.unsure("the command is unreadable", Kinds...)
	}
}

// decodedStrings joins every key and string value of a JSON input with its
// escapes decoded, so an escape cannot split a token. It reads the input's
// tokens in order, so each occurrence of a repeated key is kept, whichever
// one the tool honours, as is what comes before a point the input stops
// reading at. A NUL between them keeps one string's end from joining the
// next one's start.
func decodedStrings(input json.RawMessage) string {
	var b strings.Builder
	dec := json.NewDecoder(bytes.NewReader(input))
	dec.UseNumber() // a number too large for a float must not stop the scan
	for {
		t, err := dec.Token()
		if err != nil {
			return b.String()
		}
		if s, ok := t.(string); ok {
			b.WriteString(s)
			b.WriteByte(0)
		}
	}
}

// fieldsFold returns every top-level value whose key equals name in any
// letter case, repeats included.
func fieldsFold(input json.RawMessage, name string) []json.RawMessage {
	dec := json.NewDecoder(bytes.NewReader(input))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return nil
	}
	var out []json.RawMessage
	for dec.More() {
		k, err := dec.Token()
		if err != nil {
			return out
		}
		var v json.RawMessage
		if dec.Decode(&v) != nil {
			return out
		}
		if key, _ := k.(string); strings.EqualFold(key, name) {
			out = append(out, v)
		}
	}
	return out
}

// mcpCommand judges the command a connector tool runs, given as text or as
// a list of words in a command or cmd field.
func (h *hits) mcpCommand(input json.RawMessage) {
	for _, key := range []string{"command", "cmd"} {
		for _, v := range fieldsFold(input, key) {
			var text string
			var words []string
			switch {
			case string(bytes.TrimSpace(v)) == "null":
				h.unsure("the tool's command is unreadable", Kinds...)
			case json.Unmarshal(v, &text) == nil:
				h.shell(text, 0)
			case json.Unmarshal(v, &words) == nil:
				h.command(lits(words...), 0)
			default:
				h.unsure("the tool's command is unreadable", Kinds...)
			}
		}
	}
}

// mcp judges a connector tool by its name and the fields that decide the act.
// The name is read as words in any spelling (snake, kebab or camel case) and
// flat, for a name that writes its words together; a name that starts with a
// reading verb and joins no second act to it only reads.
func (h *hits) mcp(tool string, input json.RawMessage) {
	var obj map[string]any
	if err := json.Unmarshal(input, &obj); err != nil {
		h.unsure("the tool's input is unreadable", Kinds...)
		return
	}
	h.mcpCommand(input)
	names := toolNames(tool)
	writes, open := false, false
	for _, words := range names {
		reads, sure := nameReads(words, strings.Join(words, ""))
		writes = writes || !reads
		open = open || !sure
	}
	if !writes && !open {
		return
	}
	// A tool that does not only read writes the paths it names as its target.
	from := len(h.out)
	h.pathFields(input, tool, "path", "file_path", "filepath", "notebook_path", "destination", "dest", "target", "new_path")
	if !writes {
		h.demote(from, "the tool's name may join a second act to its read")
	}
	asked := map[Class]bool{}
	for _, words := range names {
		flat := strings.Join(words, "")
		if reads, sure := nameReads(words, flat); len(words) == 0 || reads && sure || h.mcpName(words, flat, input) {
			continue
		}
		for _, c := range nameActs(words, flat, forced(input)) {
			if !asked[c] {
				asked[c] = true
				h.unsure("the tool's name holds a word of an act the floor does not read in that spelling", c)
			}
		}
	}
}

// forced reports an input with a force field that is not false.
func forced(input json.RawMessage) bool {
	for _, v := range fieldsFold(input, "force") {
		if string(v) != "false" {
			return true
		}
	}
	return false
}

// nameActs returns the kinds of act a connector tool's name, which no known
// spelling read, holds a word of at any position, so that it asks. A name
// that opens a request or asks about a merge, a ref's protection, a
// commit's message, a draft not sent and a push that forces nothing hold
// none.
func nameActs(words []string, flat string, force bool) []Class {
	has := func(set map[string]bool) bool {
		for _, w := range words {
			if set[w] {
				return true
			}
		}
		return false
	}
	single := len(words) == 1
	var acts []Class
	if (has(mergeWords) || single && mergeStem.MatchString(flat)) && !aboutMerge(words, flat) &&
		!((notMerging[words[0]] || opening[words[0]]) && !joinedAct.MatchString(flat)) {
		acts = append(acts, ClassMerge)
	}
	if (has(pushWords) || single && strings.Contains(flat, "push")) && (force || has(forceWords)) ||
		has(dropWords) && has(refWords) && !has(refGuards) {
		acts = append(acts, ClassBranch)
	}
	if (has(sendWords) || has(draftWords) && (words[0] == "send" || words[0] == "sends") || single && sendStem.MatchString(flat)) &&
		!has(commitWords) {
		acts = append(acts, ClassMessage)
	}
	return acts
}

// The words of an act in a connector tool's name, and the stems of a merge
// and a message in a name that writes its words together.
var (
	mergeWords  = wordSet(`merge merges merging automerge enqueue`)
	opening     = wordSet(`create open new draft`)
	pushWords   = wordSet(`push pushes forcepush`)
	forceWords  = wordSet(`force forced forcepush`)
	dropWords   = wordSet(`delete deletes remove removes`)
	refWords    = wordSet(`branch branches ref refs reference references tag tags`)
	commitWords = wordSet(`commit commits`)
	sendWords   = wordSet(`reply replies comment comments message messages mail email emails sms dm dms
review reviews approve invite invites tweet`)
	draftWords = wordSet(`draft drafts`)
	mergeStem  = regexp.MustCompile(`merge|enqueue`)
	sendStem   = regexp.MustCompile(`mail|sms|tweet|comment|message|reply|invite|approve|review`)
)

// demote turns every hit found since from into an ask: what was judged there
// rests on a reading the floor is not sure of.
func (h *hits) demote(from int, reason string) {
	found := false
	for i := from; i < len(h.out); i++ {
		found = found || h.out[i].Certain
		h.out[i].Certain = false
	}
	if found {
		h.ask(ClassUnresolved, reason)
	}
}

// toolNames returns the readings of a connector tool's own name, each as its
// words: what follows the server's name, and, where that still holds a
// double underscore, what follows the last one, since a server's name may
// hold one as well as a tool's.
func toolNames(tool string) [][]string {
	name := strings.TrimPrefix(tool, "mcp__")
	if _, own, ok := strings.Cut(name, "__"); ok {
		name = own
	}
	names := [][]string{nameWords(name)}
	if i := strings.LastIndex(name, "__"); i >= 0 {
		names = append(names, nameWords(name[i+2:]))
	}
	return names
}

// mcpName judges one reading of a connector tool's name, which holds a word.
// The cases run in order: a branch merge before a pull request's, and a ref's
// force or deletion before a message. It reports whether a case read the
// name.
func (h *hits) mcpName(words []string, flat string, input json.RawMessage) bool {
	switch {
	case strings.HasPrefix(flat, "mergebranch"):
		bases := fieldsFold(input, "base")
		if len(bases) == 0 {
			h.forgeMerge(word{"", false}, "a forge merge")
		}
		for _, v := range bases {
			var b string
			ok := json.Unmarshal(v, &b) == nil
			h.forgeMerge(word{b, ok}, "a forge merge")
		}
	case mergeName(words, flat):
		h.deny(ClassMerge, "merging a pull request is a human gate")
	case flat == "updateref" || flat == "updatereference":
		// A connector may honour the key in any letter case, and two readers of
		// a repeated key may take different ones, so every occurrence must be
		// a literal false.
		forced := false
		for _, v := range fieldsFold(input, "force") {
			forced = forced || string(v) != "false"
		}
		if !forced {
			return true
		}
		h.refFields(input, "a forced ref update", "ref")
	case deletesRef(words, flat):
		h.refFields(input, "deleting a branch on the forge", "branch", "ref")
	case strings.Contains(flat, "forcepush"):
		h.refFields(input, "a forced push", "branch", "ref")
	case flat == "createpullrequestreview" || flat == "pullrequestreviewwrite" || flat == "submitpendingpullrequestreview" ||
		flat == "createandsubmitpullrequestreview":
		h.deny(ClassMessage, "a review is a message to a person")
	case gathering.MatchString(flat) && invites(input):
		h.deny(ClassMessage, "an event with attendees invites people")
	case messageName(words, flat):
		h.deny(ClassMessage, "the tool sends a message to a person")
	default:
		return false
	}
	return true
}

// nameWords splits a tool's name into its words, in lower case: at anything
// that is no letter or digit, and where camel case starts a word.
func nameWords(name string) []string {
	var words []string
	start := 0
	upper := func(c byte) bool { return c >= 'A' && c <= 'Z' }
	lower := func(c byte) bool { return c >= 'a' && c <= 'z' }
	digit := func(c byte) bool { return c >= '0' && c <= '9' }
	cut := func(end int) {
		if end > start {
			words = append(words, strings.ToLower(name[start:end]))
		}
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		switch {
		case !upper(c) && !lower(c) && !digit(c):
			cut(i)
			start = i + 1
		case i > start && upper(c) && (!upper(name[i-1]) || i+1 < len(name) && lower(name[i+1])):
			cut(i)
			start = i
		}
	}
	cut(len(name))
	return words
}

// joiners join a second act to a name's first.
var joiners = wordSet(`and or then`)

// actVerbs are the acts a joiner may add to a name, and joinedAct one of
// them joined in a name that writes its words together.
const actVerbList = `merge create add post send delete remove update write submit push reply invite notify publish edit approve close comment`

var (
	actVerbs  = wordSet(actVerbList)
	joinedAct = regexp.MustCompile(`(and|or|then)(` + strings.ReplaceAll(actVerbList, " ", "|") + `)`)
)

// nameReads reports a name that starts with a reading verb and joins no
// second act to it, and whether that is sure: a joiner before a word that is
// no listed act (terms and conditions, find and replace) may join one the
// floor does not know. A name with no word reads nothing.
func nameReads(words []string, flat string) (reads, sure bool) {
	for _, r := range readVerbs {
		reads = reads || len(words) > 0 && strings.HasPrefix(flat, r)
	}
	if !reads {
		return false, true
	}
	if len(words) == 1 {
		return !joinedAct.MatchString(flat), true
	}
	sure = true
	for i := 1; i < len(words)-1; i++ {
		switch {
		case !joiners[words[i]]:
		case actVerbs[words[i+1]]:
			return false, true
		default:
			sure = false
		}
	}
	return true, sure
}

// notMerging start a name that asks about a merge, or undoes one, without
// making it.
var notMerging = wordSet(`can is has should check validate preview abort cancel disable dequeue remove leave`)

// queueing start a name that puts a pull request into a merge queue.
var queueing = wordSet(`add join push put submit enter`)

// mergeName reports a name that merges a pull request: merge as its verb
// (first, last, or joined to another act), an automatic merge turned on, or
// an entry into a merge queue.
func mergeName(words []string, flat string) bool {
	switch {
	case strings.Contains(flat, "automerge"):
		return !strings.HasPrefix(flat, "disable")
	case strings.HasPrefix(flat, "enqueue"):
		return true
	case notMerging[words[0]], aboutMerge(words, flat):
		return false
	case strings.HasPrefix(flat, "merge"), strings.HasSuffix(flat, "merge"), strings.Contains(flat, "andmerge"),
		strings.HasPrefix(flat, "accept") && strings.Contains(flat, "merge"):
		return true
	case strings.Contains(flat, "mergequeue"):
		return queueing[words[0]]
	}
	for i := 1; i < len(words); i++ {
		if words[i] == "merge" && joiners[words[i-1]] {
			return true
		}
	}
	return false
}

// mergeFacts are what a name reads about a merge, and aboutMerges such a
// name written together.
var (
	mergeFacts  = wordSet(`status state conflict conflicts info check checks base`)
	aboutMerges = regexp.MustCompile(`^merge(?:(?:d|able|ability)(?:prs?|pulls?|pullrequests?|status|state|by|at)?|status|state|conflicts?|info|checks?|base)$`)
)

// aboutMerge reports a name that reads something about a merge and makes
// none: what was merged, whether one can be, or a merge's status. A second
// act joined to it is still judged.
func aboutMerge(words []string, flat string) bool {
	if len(words) == 1 {
		return aboutMerges.MatchString(flat)
	}
	for _, w := range words {
		if joiners[w] {
			return false
		}
	}
	return words[0] == "merged" || words[0] == "mergeable" || words[0] == "mergeability" ||
		words[0] == "merge" && mergeFacts[words[1]]
}

// refGuards are the words of a name that edits a branch's protection, which
// deletes no ref.
var refGuards = wordSet(`protection protections rule rules ruleset rulesets restriction restrictions policy`)

// deletedRef is a ref's deletion in a name that writes its words together.
var deletedRef = regexp.MustCompile(`^(delete|remove)(remote)?(branch|ref|reference)$`)

// deletesRef reports a name that deletes a branch or a ref on the forge.
func deletesRef(words []string, flat string) bool {
	if deletedRef.MatchString(flat) {
		return true
	}
	if words[0] != "delete" && words[0] != "remove" {
		return false
	}
	ref := false
	for _, w := range words[1:] {
		if refGuards[w] {
			return false
		}
		ref = ref || w == "branch" || w == "ref" || w == "reference"
	}
	return ref
}

// gathering is a name that makes or changes a meeting people are invited to.
var gathering = regexp.MustCompile(`event|meeting|calendar|appointment`)

// invitees are the fields that name the people an event invites.
var invitees = regexp.MustCompile(`attendee|guest|invitee|participant`)

// invites reports an input naming anyone to invite: a field whose key names
// invitees, at any depth and in every occurrence of a repeated one, holding a
// string that is not empty at any depth. A flag, a count or an empty value
// names nobody. The input's tokens are read once, in order, so a repeated key
// hides nothing and nesting costs one pass.
func invites(input json.RawMessage) bool {
	type frame struct{ object, wantKey bool }
	var stack []frame
	mark, pending := -1, false // the invitee value's container, and a key just read
	done := func() {
		if n := len(stack); n > 0 && stack[n-1].object {
			stack[n-1].wantKey = true
		}
	}
	dec := json.NewDecoder(bytes.NewReader(input))
	dec.UseNumber()
	for {
		t, err := dec.Token()
		if err != nil {
			return false
		}
		n := len(stack)
		d, delim := t.(json.Delim)
		switch {
		case delim && (d == '}' || d == ']'):
			stack = stack[:n-1]
			if mark == n-1 {
				mark = -1
			}
			done()
		case n > 0 && stack[n-1].object && stack[n-1].wantKey:
			k, _ := t.(string)
			stack[n-1].wantKey = false
			pending = mark < 0 && invitees.MatchString(strings.ToLower(k))
		case delim:
			if pending {
				mark = n
			}
			pending = false
			stack = append(stack, frame{d == '{', d == '{'})
		default:
			if s, ok := t.(string); ok && s != "" && (pending || mark >= 0) {
				return true
			}
			pending = false
			done()
		}
	}
}

// readVerbs start the name of a connector tool that only reads.
var readVerbs = strings.Fields(`get list search read fetch find view describe count query`)

// messageActs are the acts, spelled flat, that send a message to a person.
var messageActs = strings.Fields(`sendmessage postmessage addmessage reply forward addcomment addissuecomment
createcomment postcomment issuewrite createissue sendemail sharefile schedulemessage respondtoevent invite
requestaccess`)

// messageVerbs write or send what messageNouns name; together they make a
// message whatever comes between them.
var (
	messageVerbs = wordSet(`add create post publish update edit write submit send schedule`)
	messageNouns = wordSet(`comment comments message messages reply replies email emails sms dm dms post posts tweet`)
)

// messageName reports a name that sends a message to a person: one of
// messageActs, a notification, or a writing verb with a message's noun. A
// draft is sent by a later act.
func messageName(words []string, flat string) bool {
	for _, m := range messageActs {
		if strings.Contains(flat, m) {
			return true
		}
	}
	if words[0] == "notify" {
		return true
	}
	if strings.Contains(flat, "draft") {
		return false
	}
	if len(words) == 1 {
		// A name written together: its verb starts it and its noun ends it.
		for v := range messageVerbs {
			rest, ok := strings.CutPrefix(flat, v)
			for n := range messageNouns {
				if ok && strings.HasSuffix(rest, n) {
					return true
				}
			}
		}
		return false
	}
	if !messageVerbs[words[0]] {
		return false
	}
	for i, w := range words[1:] {
		// A commit's message is written to nobody.
		if messageNouns[w] && words[i] != "commit" {
			return true
		}
	}
	return false
}

// refFields judges each ref a connector names under any of keys, in any
// letter case; naming none, the ref is unreadable.
func (h *hits) refFields(input json.RawMessage, what string, keys ...string) {
	// A connector told which repository acts there, which the floor cannot
	// tell is the session's own.
	for _, k := range []string{"owner", "repo", "repository"} {
		if len(fieldsFold(input, k)) > 0 {
			prev := h.elsewhere
			h.elsewhere = true
			defer func() { h.elsewhere = prev }()
			break
		}
	}
	found := false
	for _, k := range keys {
		for _, v := range fieldsFold(input, k) {
			var ref string
			if json.Unmarshal(v, &ref) != nil || ref == "" {
				h.otherBranch(word{"", false}, what)
				found = true
				continue
			}
			h.otherBranch(word{ref, true}, what)
			found = true
		}
	}
	if !found {
		h.otherBranch(word{"", false}, what)
	}
}
