//go:build race

package redact

// raceEnabled reports a build with the race detector, which slows the long
// single-goroutine reads by minutes while finding nothing in them; the
// plain build counts their allocations.
const raceEnabled = true
