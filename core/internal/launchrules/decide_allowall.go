//go:build planwright_allowall

package launchrules

// purposeVerdict is the broken-build stub the refusal fixtures must fail
// against. No release build sets this tag.
func purposeVerdict(Facts) verdict { return passes }
