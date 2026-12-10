// Package gatelist names every human gate of the human-gates list with the
// mechanism that holds it.
package gatelist

// What may hold a gate.
const (
	ByFloor    = "floor"
	ByForge    = "forge"
	ByVerb     = "verb"
	ByApproval = "approval"
	Gap        = "gap"
)

// Row is one gate and what holds it.
type Row struct {
	Act, Holder, Name, Note string
}

// Parse reads a gate list.
func Parse(string) ([]Row, error) { return nil, nil }

// Rows returns the committed gate list.
func Rows() []Row { return nil }

// ApprovalAct reports whether the list holds a gate by an approval record.
func ApprovalAct(string) bool { return false }

// OpenGaps lists the rows nothing holds yet.
func OpenGaps([]Row) []Row { return nil }

// Gates reads the acts the human-gates document lists as human gates.
func Gates(string) []string { return nil }

// Check holds a gate list to the human-gates document.
func Check([]Row, string) []string { return nil }
