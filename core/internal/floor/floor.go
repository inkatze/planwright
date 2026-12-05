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
	case "Bash", "Monitor":
		var in struct {
			Command *string `json:"command"`
		}
		if json.Unmarshal(c.Input, &in) != nil || in.Command == nil {
			if c.Tool == "Monitor" && json.Valid(c.Input) {
				break
			}
			h.unsure("the command is unreadable", Kinds...)
			break
		}
		h.shell(*in.Command, 0)
	case "PowerShell":
		var in struct {
			Command *string `json:"command"`
		}
		if json.Unmarshal(c.Input, &in) != nil || in.Command == nil {
			h.unsure("the command is unreadable", Kinds...)
			break
		}
		h.powershellText(*in.Command, 0)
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

// decodedStrings joins every key and string value of a JSON input as the tool
// receives them, escapes decoded, so an escape cannot split a token; input
// with no backslash holds no escape and is read raw. A NUL
// between them keeps one string's end from joining the next one's start.
func decodedStrings(input json.RawMessage) string {
	var b strings.Builder
	var walk func(any)
	walk = func(v any) {
		switch v := v.(type) {
		case string:
			b.WriteString(v)
			b.WriteByte(0)
		case []any:
			for _, e := range v {
				walk(e)
			}
		case map[string]any:
			for k, e := range v {
				b.WriteString(k)
				b.WriteByte(0)
				walk(e)
			}
		}
	}
	var v any
	if json.Unmarshal(input, &v) == nil {
		walk(v)
	}
	return b.String()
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
func (h *hits) mcp(tool string, input json.RawMessage) {
	name := strings.ToLower(tool[strings.LastIndex(tool, "__")+2:])
	var in map[string]any
	if err := json.Unmarshal(input, &in); err != nil {
		h.unsure("the tool's input is unreadable", Kinds...)
		return
	}
	h.mcpCommand(input)
	switch name {
	case "merge_pull_request", "enable_pull_request_auto_merge", "enable_pr_auto_merge":
		h.deny(ClassMerge, "merging a pull request is a human gate")
	case "update_ref", "update_reference":
		// A connector may honour the key in any letter case, and two readers of
		// a repeated key may take different ones.
		forces := fieldsFold(input, "force")
		if len(forces) == 0 || len(forces) == 1 && string(forces[0]) == "false" {
			return
		}
		ref, _ := in["ref"].(string)
		h.otherBranch(word{ref, ref != ""}, "a forced ref update")
	case "delete_branch", "delete_ref":
		ref, _ := in["branch"].(string)
		if ref == "" {
			ref, _ = in["ref"].(string)
		}
		h.otherBranch(word{ref, ref != ""}, "deleting a branch on the forge")
	case "create_pull_request_review", "pull_request_review_write", "submit_pending_pull_request_review",
		"create_and_submit_pull_request_review":
		h.deny(ClassMessage, "a review is a message to a person")
	default:
		for _, m := range []string{"send_message", "post_message", "reply", "forward", "add_comment", "add_issue_comment",
			"issue_write", "create_issue", "send_email", "share_file", "schedule_message", "respond_to_event"} {
			if strings.Contains(name, m) {
				h.deny(ClassMessage, "the tool sends a message to a person")
				return
			}
		}
	}
}
