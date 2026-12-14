// Package profilefloor holds every shipped settings profile to the floor.
package profilefloor

import "github.com/inkatze/planwright/core/internal/floor"

// Rule is one permission rule a profile carries for a kind of floor act.
type Rule struct {
	Kind floor.Class
	Rule string
}

// Parse reads a rule list.
func Parse(string) ([]Rule, error) { return nil, nil }

// Required returns the committed rules.
func Required() []Rule { return nil }

// Check holds one profile's settings to the rules.
func Check(string, []byte, []Rule) []string { return nil }

// CheckDir checks every shipped profile.
func CheckDir(string, []Rule) ([]string, error) { return nil, nil }
