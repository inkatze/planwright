package main

import (
	"context"
	"fmt"
	"io"
	"os"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// printSliceReport prints the slice report's form, filled from the store.
func printSliceReport(ctx context.Context, clk clock.Clock, root, dir, slice string, out io.Writer) error {
	return withSwitches(ctx, clk, root, dir, func(m *liveswitch.Mechanism) error {
		form, err := m.SliceReport(ctx, slice, "planwright "+version+" ("+revision()+")", clk.Now())
		if err == nil {
			_, err = io.WriteString(out, form)
		}
		return err
	})
}

// recordSliceReport records the filled slice report in the file named.
func recordSliceReport(ctx context.Context, clk clock.Clock, root, dir, slice, file string, out io.Writer) error {
	//nolint:gosec // G304: the caller's own report, read as text and kept only by its digest.
	form, err := os.ReadFile(file)
	if err != nil {
		return err
	}
	return withSwitches(ctx, clk, root, dir, func(m *liveswitch.Mechanism) error {
		digest, err := m.RecordSliceReport(ctx, slice, string(form))
		if err != nil {
			return err
		}
		fmt.Fprintf(out, "%s: its slice report is recorded, %s\n", slice, digest)
		return nil
	})
}
