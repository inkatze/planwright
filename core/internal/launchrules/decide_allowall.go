//go:build planwright_allowall

package launchrules

// purposeVerdict and taskVerdict are the broken-build stubs the refusal
// fixtures must fail against. No release build sets this tag.
func purposeVerdict(Facts) verdict { return passes }

func taskVerdict(Facts) verdict { return passes }
