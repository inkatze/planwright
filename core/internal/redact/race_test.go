//go:build race

package redact

// raceEnabled reports a build with the race detector, which slows code too
// much for a wall-clock budget to mean anything.
const raceEnabled = true
