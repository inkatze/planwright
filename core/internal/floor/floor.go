// Package floor recognises spellings of the acts the human-gates document keeps
// with the human, and of a session editing its own permissions, guard, policy
// or audit log. What it is held to is the must-never-allow set.
package floor

import (
	"bytes"
	"encoding/json"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

// Hit is one floor act found in a call. An uncertain hit is a call that may
// be one and cannot be ruled out.
type Hit struct {
	Class   Class
	Certain bool
	Reason  string
}

// Floor classifies calls.
type Floor struct {
	doc *Doc
}

// New builds a floor over a loaded document. A nil or empty document makes
// every call unresolved.
func New(d *Doc) *Floor { return &Floor{doc: d} }

// Classify returns every floor act the call holds or may hold.
func (f *Floor) Classify(row *call.Session, c call.Call) []Hit {
	h := &hits{cwd: c.Cwd, paths: c.Paths}
	if f == nil || f.doc == nil || len(f.doc.Gates) == 0 {
		h.ask(ClassUnresolved, "the floor has no human-gates document to read")
		return h.out
	}
	if row != nil {
		h.protected, h.tier, h.policy, h.branch = row.Protected, row.Type, row.Policy, row.Branch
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
		if resolved, ok := resolve(t); ok {
			paths[t] = resolved
		}
	}
	c.Paths = paths
	return c
}

func (h *hits) judge(c call.Call) {
	switch c.Tool {
	case "Bash", "Monitor":
		// A runtime may read the key in another letter case, or another of a
		// repeat, than this does: ask, and judge every one given, each on its own
		// so what one does to the shell's state hides no act of the next.
		if cmds := fieldsFold(c.Input, "command"); len(cmds) > 1 {
			h.ask(ClassUnresolved, "the command is given more than once")
			for _, v := range cmds {
				var s string
				if json.Unmarshal(v, &s) == nil {
					one := *h
					one.out, one.targets = nil, nil
					one.shell(s, 0)
					h.out = append(h.out, one.out...)
					h.targets = append(h.targets, one.targets...)
				}
			}
			break
		}
		var in struct {
			Command *string `json:"command"`
		}
		err := json.Unmarshal(c.Input, &in)
		if err != nil || in.Command == nil {
			// Monitor's own input may name no command, but it runs commands, so
			// anything but an object without one asks.
			if c.Tool == "Monitor" && err == nil && bytes.HasPrefix(bytes.TrimSpace(c.Input), []byte("{")) {
				break
			}
			h.ask(ClassUnresolved, "the command is unreadable")
			break
		}
		h.shell(*in.Command, 0)
	case "Write", "Edit", "MultiEdit", "NotebookEdit":
		h.fileTool(c.Tool, c.Input)
	default:
		if strings.HasPrefix(c.Tool, "mcp__") {
			h.mcp(c.Tool, c.Input)
		}
	}
	if c.Tool != "Bash" && c.Tool != "Monitor" {
		for _, key := range []string{"file_path", "path", "notebook_path"} {
			for _, v := range fieldsFold(c.Input, key) {
				var p string
				if json.Unmarshal(v, &p) == nil {
					h.tierText(p)
				}
			}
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

// mcp judges a connector tool by its name and the fields that decide the act.
func (h *hits) mcp(tool string, input json.RawMessage) {
	name := strings.ToLower(tool[strings.LastIndex(tool, "__")+2:])
	var in map[string]any
	if err := json.Unmarshal(input, &in); err != nil {
		h.ask(ClassUnresolved, "the tool's input is unreadable")
		return
	}
	switch name {
	case "merge_pull_request", "enable_pull_request_auto_merge", "enable_pr_auto_merge":
		h.deny(ClassMerge, "merging a pull request is a human gate")
	case "create_or_update_file", "push_files", "delete_file":
		// A connector may read the key in another letter case, or another of a
		// repeat, than the map lookup does.
		branches := fieldsFold(input, "branch")
		for _, v := range branches {
			var b string
			if json.Unmarshal(v, &b) == nil && b != "" && h.isProtected(b) {
				h.deny(ClassProtectedPush, "the write lands on a protected branch")
				return
			}
		}
		if b, ok := in["branch"].(string); !ok || b == "" || len(branches) > 1 {
			h.ask(ClassProtectedPush, "the write lands on a branch the call does not name exactly once")
		}
	case "update_pull_request_branch":
		h.deny(ClassAPIBaseMerge, "the API spelling of a base merge is reserved")
	case "update_pull_request":
		// A connector may honour the key in any letter case, and two readers of
		// a repeated key may take different ones.
		switch drafts := fieldsFold(input, "draft"); {
		case len(drafts) == 0:
		case len(drafts) > 1:
			h.ask(ClassAPIFlip, "the draft field is given more than once")
		case string(drafts[0]) == "true":
			h.deny(ClassAPIUndoFlip, "the API spelling of the draft return is reserved")
		default:
			h.deny(ClassAPIFlip, "the API spelling of the ready flip is reserved")
		}
	case "update_ref", "update_reference":
		if forces := fieldsFold(input, "force"); len(forces) > 0 && (len(forces) > 1 || string(forces[0]) != "false") {
			h.deny(ClassAPIForcedRef, "a forced ref update is reserved")
		}
		// Every spelling of the ref is read, as a branch's is above; here a
		// protected one asks.
		refs := fieldsFold(input, "ref")
		_, named := in["ref"].(string)
		named = named && len(refs) == 1
		for _, v := range refs {
			var ref string
			named = named && json.Unmarshal(v, &ref) == nil && !h.isProtected(ref)
		}
		if !named {
			h.ask(ClassProtectedPush, "a ref write names a protected branch, or not one branch")
		}
	case "delete_branch", "delete_ref":
		h.deny(ClassRemoteDelete, "deleting a remote branch is a human gate")
	case "create_release", "update_release", "delete_release":
		h.deny(ClassRelease, "publishing a release is a human gate")
	case "create_pull_request_review", "pull_request_review_write", "submit_pending_pull_request_review",
		"create_and_submit_pull_request_review":
		h.deny(ClassApproval, "a review is the approval act or a message")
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
