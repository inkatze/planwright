package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"

	"github.com/inkatze/planwright/core/internal/act"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

const approvalUsage = "usage: planwright approval ask --act <act> --target <target> [--commit <sha> | --text-file <file>] [--scope <words> --for <duration>] [--store <dir>] [--root <dir>]"

// approvalCmd opens a question for the operator's approval of one act, and
// prints it with the id the record will have if they approve. It takes no
// answer: the record is written from the one the harness delivers.
func approvalCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("approval", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	var w records.Want
	flags.StringVar(&w.Act, "act", "", "the act")
	flags.StringVar(&w.Target, "target", "", "what it is done to")
	flags.StringVar(&w.Commit, "commit", "", "the commit it applies to")
	flags.StringVar(&w.Scope, "scope", "", "what more than one use is for")
	lasts := flags.String("for", "", "how long the scope lasts")
	text := flags.String("text-file", "", "the exact text it sends")
	if len(args) == 0 || args[0] != "ask" || flags.Parse(args[1:]) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, approvalUsage)
		return exitUsage
	}
	err := func() error {
		if *lasts != "" {
			d, err := knobs.ParseDuration(*lasts)
			if err != nil {
				return fmt.Errorf("--for: %w", err)
			}
			w.Expires = clk.Now().Add(d)
		}
		if *text != "" {
			b, err := os.ReadFile(*text)
			if err != nil {
				return err
			}
			w.Text = string(b)
		}
		return askApproval(ctx, clk, *root, *dir, w, out)
	}()
	if err != nil {
		fmt.Fprintln(errw, "planwright: approval:", err)
		return exitFailed
	}
	return exitOK
}

func askApproval(ctx context.Context, clk clock.Clock, root, dir string, w records.Want, out io.Writer) (err error) {
	raw, yes, err := records.Compose(w)
	if err != nil {
		return err
	}
	session := os.Getenv("CLAUDE_CODE_SESSION_ID")
	if session == "" {
		return errors.New("no harness session is asking")
	}
	if dir == "" {
		if dir, err = installedStore(); err != nil {
			return err
		}
	}
	if err := store.Present(dir); err != nil {
		return err
	}
	s, err := openStore(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return err
	}
	current, err := m.Current(ctx, records.Slice.Name, "")
	if err != nil {
		return err
	}
	row, err := s.Session(ctx, session)
	if err != nil {
		return err
	}
	if row == nil {
		return fmt.Errorf("the session %s has no live row", session)
	}
	if !current || !m.Live(ctx, records.Slice.Name, row.Program) {
		return errors.New("the approval records are not on, so no answer would become one")
	}
	id := make([]byte, 8)
	if _, err := rand.Read(id); err != nil {
		return err
	}
	a := store.Ask{ID: "ap-" + hex.EncodeToString(id), Session: session, Question: raw,
		Approves: &store.Approves{Act: w.Act, Target: w.Target, Commit: w.Commit, Yes: yes, Scope: w.Scope, Expires: w.Expires}}
	switch {
	case w.Act == verb.PRReview:
		// The question shows no comments file, so its record answers for a
		// review with none.
		a.Approves.Text = act.ReviewDigest(w.Text, "")
	case w.Text != "":
		a.Approves.Text = act.Digest(w.Text)
	}
	if err := s.OpenAsk(ctx, a); err != nil {
		return err
	}
	return json.NewEncoder(out).Encode(map[string]any{"record": store.ApprovalID(a.ID), "question": raw})
}
