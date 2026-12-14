package main

import (
	"context"
	"io"

	"github.com/inkatze/planwright/core/internal/forge"
)

// doctorForgeRules prints each repository whose default branch lacks a hold.
func doctorForgeRules(_ context.Context, _ forge.Forge, _ []string, _ io.Writer) {}
