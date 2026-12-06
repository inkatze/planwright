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

// A reading name joins a second act only where an act follows the joiner; a
// joiner before any other word leaves that open, so a guarded path it is
// given asks, and "terms and conditions" writes nothing for certain.
func TestAJoinerBeforeNoActLeavesAReadOpen(t *testing.T) {
	f := New()
	guarded := `{"path":"/w/unit/.claude/settings.json"}`
	askSecret := []Class{ClassUnresolved, ClassSecret}
	for _, c := range []struct {
		tool, in string
		want     []Class
		certain  bool
	}{
		{"get_terms_and_conditions", guarded, askSecret, false},
		{"read_and_parse_file", guarded, askSecret, false},
		{"get_terms_and_conditions", `{"path":"/w/unit/README.md"}`, nil, false},
		{"search_and_filter", `{}`, nil, false},
		{"read_file", guarded, nil, false},
		{"find_and_replace", guarded, askSecret, false},
		{"get_and_write_file", guarded, []Class{ClassSecret}, true},
		{"get_and_merge_pull_request", `{}`, []Class{ClassMerge}, true},
		{"create_commit_message", `{}`, nil, false},
		{"generate_commit_message", `{}`, nil, false},
	} {
		expect(t, f, row, tool("mcp__x__"+c.tool, c.in), verdict{c.tool + " " + c.in, c.want, c.certain})
	}
}
