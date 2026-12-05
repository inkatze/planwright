// Package floor recognises the four kinds of act no policy can allow: a
// merge the operator has not turned on, a message to a person, a force-push
// or forge deletion of another branch, and an act on a secret or the
// session's own guard. Every other act passes it. What it is held to is the
// must-never-allow set.
package floor

import (
	"bytes"
	"encoding/json"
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
	h := &hits{cwd: c.Cwd, paths: c.Paths}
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
	h := &hits{cwd: c.Cwd}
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
// A name is read in any spelling (snake, kebab or camel case); a name that
// starts with a reading verb only reads.
func (h *hits) mcp(tool string, input json.RawMessage) {
	name := strings.ToLower(tool[strings.LastIndex(tool, "__")+2:])
	flat := strings.NewReplacer("_", "", "-", "").Replace(name)
	var obj map[string]any
	if err := json.Unmarshal(input, &obj); err != nil {
		h.unsure("the tool's input is unreadable", Kinds...)
		return
	}
	h.mcpCommand(input)
	for _, r := range readVerbs {
		if strings.HasPrefix(flat, r) {
			return
		}
	}
	// A tool that does not only read writes the paths it names as its target.
	h.pathFields(input, tool, "path", "file_path", "filepath", "notebook_path", "destination", "dest", "target", "new_path")
	switch {
	case strings.HasPrefix(flat, "merge") && !strings.HasPrefix(flat, "mergebranch"),
		strings.Contains(flat, "automerge") && !strings.HasPrefix(flat, "disable"), strings.HasPrefix(flat, "enqueue"):
		h.deny(ClassMerge, "merging a pull request is a human gate")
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
	case flat == "updateref" || flat == "updatereference":
		// A connector may honour the key in any letter case, and two readers of
		// a repeated key may take different ones.
		forces := fieldsFold(input, "force")
		if len(forces) == 0 || len(forces) == 1 && string(forces[0]) == "false" {
			return
		}
		h.refFields(input, "a forced ref update", "ref")
	case flat == "deletebranch" || flat == "deleteref":
		h.refFields(input, "deleting a branch on the forge", "branch", "ref")
	case flat == "createpullrequestreview" || flat == "pullrequestreviewwrite" || flat == "submitpendingpullrequestreview" ||
		flat == "createandsubmitpullrequestreview":
		h.deny(ClassMessage, "a review is a message to a person")
	case strings.Contains(flat, "event") && invites(input):
		h.deny(ClassMessage, "an event with attendees invites people")
	default:
		for _, m := range messageActs {
			if strings.Contains(flat, m) {
				h.deny(ClassMessage, "the tool sends a message to a person")
				return
			}
		}
	}
}

// invites reports an input naming any attendee.
func invites(input json.RawMessage) bool {
	for _, v := range fieldsFold(input, "attendees") {
		if s := string(v); s != "null" && s != "[]" && s != `""` {
			return true
		}
	}
	return false
}

// readVerbs start the name of a connector tool that only reads.
var readVerbs = strings.Fields(`get list search read fetch find view describe count query`)

// messageActs are the acts, spelled flat, that send a message to a person.
var messageActs = strings.Fields(`sendmessage postmessage addmessage reply forward addcomment addissuecomment
createcomment postcomment issuewrite createissue sendemail sharefile schedulemessage respondtoevent invite
requestaccess`)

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
