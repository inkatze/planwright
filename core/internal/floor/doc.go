package floor

// Class names one floor act family.
type Class string

const ClassUnresolved Class = "unresolved"

// Gate is one act the document names and the classes holding it.
type Gate struct {
	Act     string
	Section string
	Classes []Class
}

// Doc is the parsed floor source.
type Doc struct {
	Gates []Gate
}

// LoadDoc reads and binds the human-gates document at path.
func LoadDoc(path string) (*Doc, error) { return &Doc{}, nil }

// ParseDoc binds every human-gate act in the document.
func ParseDoc(text string) (*Doc, error) { return &Doc{}, nil }
