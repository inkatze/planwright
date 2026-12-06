package floor

import "testing"

// A server's name may itself hold a double underscore, so a connector tool's
// name is read from both places it may start; a name with no word in it
// still writes the paths it is given.
func TestAConnectorNameIsReadFromEitherStart(t *testing.T) {
	f := New()
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"mcp__github___enterprise__merge_pull_request", `{}`, []Class{ClassMerge}, true},
		{"mcp__my__server__delete_branch", `{"branch":"main"}`, []Class{ClassBranch}, true},
		{"mcp__x__merge__pull", `{}`, []Class{ClassMerge}, true},
		{"mcp__x___", `{"path":"/w/unit/.claude/settings.json"}`, []Class{ClassSecret}, true},
		{"mcp__x__--", `{"path":"/w/unit/.claude/settings.json"}`, []Class{ClassSecret}, true},
		{"mcp__my__server__get_file", `{"path":"/w/unit/README.md"}`, nil, false},
	} {
		expect(t, f, row, tool(c.tool, c.in), verdict{c.tool + " " + c.in, c.want, c.certain})
	}
}
