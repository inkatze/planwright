package ledger

import (
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// estate is a store with one of each record a handover brief lists.
func estate(t *testing.T) (bench, *Briefs) {
	t.Helper()
	b := keeper(t, true)
	s, ctx := b.Store, t.Context()
	if err := errors.Join(
		b.prompt("mc", "Rename the page, as r-2 says."),
		s.Commit(ctx, store.Commitment{ID: "commitment-1", Program: "alpha", Text: "A summary each Friday."}),
		s.OpenProduct(ctx, store.WorkProduct{Kind: store.FollowUp, ID: "f-1", Program: "alpha", Text: "Check r-2 and beta's r-1 again, and req-1.", Day: epoch.Add(time.Hour)}),
		s.LaunchSession(ctx, store.Session{ID: "u", Type: "headless-worker", Program: "alpha", Unit: "demo/3", Branch: "b3", PR: "12"}, store.Launch{Launcher: "mc"}),
		s.PutRules(ctx, "alpha", []store.Rule{
			{ID: "r-1", Text: "Tests first.", Day: "2026-01-01", Standing: true, Declares: store.ReplacesNothing},
			{ID: "r-2", Text: "No pushes on Friday.", Day: "2026-01-02"},
			{ID: "r-3", Day: "2026-02-03", Supersedes: "r-2", Withdrawn: true},
			{ID: "r-4", Text: "Two reviews.", Day: "2026-01-04", Review: "2026-01-05", Declares: store.ReplacesNothing},
			{ID: "r-5", Text: "Small commits.", Day: "2026-01-05"},
		}),
		s.PutRules(ctx, "beta", []store.Rule{
			{ID: "r-1", Text: "A secret of beta.", Day: "2026-01-01"},
			{ID: "r-2", Day: "2026-03-04", Supersedes: "r-1", Withdrawn: true, Text: "Beta says why."},
		})); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Raise(ctx, b.set.Routing, "result-1", store.KindResult, "w", "The branch is up."); err != nil {
		t.Fatal(err)
	}
	return b, &Briefs{Store: s, Clock: b.clk}
}

// REQ-C1.10, control-plane REQ-J1.7: a brief lists every rule in force with
// its marks, open unit, request with its words, commitment, follow-up, duty,
// live session with its owner and unread result, each under its heading.
func TestABriefHoldsEachRecordOfTheStore(t *testing.T) {
	_, bs := estate(t)
	text, err := bs.Program(t.Context(), Succession{Program: "alpha", Predecessor: "mc", Successor: "next"})
	if err != nil {
		t.Fatal(err)
	}
	in := map[string]string{}
	for _, part := range strings.Split(text, "\n## ")[1:] {
		head, rest, _ := strings.Cut(part, "\n")
		in[head] = rest
	}
	for head, wants := range map[string][]string{
		"Rules in force": {"r-1 (standing): Tests first.", "r-4 (past its review date, 2026-01-05): Two reviews.",
			"r-5 (undeclared: its mark, what it replaces): Small commits."},
		"Open units":       {"demo/3: branch b3, pull request 12, session u"},
		"Open requests":    {"req-1, from the operator", "work: none", "> Rename the page, as r-2 says."},
		"Open commitments": {"commitment-1: A summary each Friday."},
		"Open follow-ups":  {"f-1, on 2026-", "Check r-2 and beta's r-1 again"},
		"Open duties":      {"none"},
		"Live sessions":    {"mc, mission-control", "w, headless-worker, owned by the mission control of alpha", "u, headless-worker"},
		"Unread inbox":     {"result-1, a result from w", "> The branch is up."},
	} {
		for _, want := range wants {
			if !strings.Contains(in[head], want) {
				t.Errorf("%s lacks %q:\n%s", head, want, in[head])
			}
		}
	}
	if !strings.Contains(text, "next") || !strings.Contains(text, "handover ack") {
		t.Errorf("the successor is not told how to take over:\n%s", text)
	}
}

// REQ-C1.10: a withdrawn rule is never printed as in force. Where a carried
// record names one, of this program or of another it names, the withdrawing
// rule's id and date stand beside it and nothing else of the other program.
func TestAWithdrawnRuleIsShownAsWithdrawn(t *testing.T) {
	_, bs := estate(t)
	text, err := bs.Program(t.Context(), Succession{Program: "alpha"})
	if err != nil {
		t.Fatal(err)
	}
	rules, _, _ := strings.Cut(text, "\n## Open units")
	if strings.Contains(rules, "r-2") || strings.Contains(text, "No pushes on Friday") {
		t.Errorf("a withdrawn rule is among those in force:\n%s", rules)
	}
	var follow, request string
	for line := range strings.SplitSeq(text, "\n") {
		if strings.Contains(line, "f-1,") {
			follow = line
		}
		if strings.Contains(line, "req-1, from") {
			request = line
		}
	}
	for _, want := range []string{"[r-2 was withdrawn by r-3 on 2026-02-03]", "[beta r-1 was withdrawn by r-2 on 2026-03-04]"} {
		if !strings.Contains(follow, want) {
			t.Errorf("the follow-up lacks %q: %s", want, follow)
		}
	}
	if !strings.Contains(request, "[r-2 was withdrawn by r-3 on 2026-02-03]") || strings.Contains(request, "beta") {
		t.Errorf("the request: %s", request)
	}
	if strings.Contains(text, "secret of beta") || strings.Contains(text, "Beta says why") {
		t.Error("another program's rule text is in the brief")
	}
}

// REQ-C1.10: a brief is compared with the one before it.
func TestABriefIsComparedWithTheLast(t *testing.T) {
	b, bs := estate(t)
	first, err := bs.Program(t.Context(), Succession{Program: "alpha"})
	if err != nil {
		t.Fatal(err)
	}
	b.clk.Advance(time.Minute)
	if err := errors.Join(b.Store.CloseCommitment(t.Context(), "alpha", "commitment-1", "pull:acme/widgets#7"),
		b.Store.OpenProduct(t.Context(), store.WorkProduct{Kind: store.FollowUp, ID: "f-2", Program: "alpha", Text: "New one."})); err != nil {
		t.Fatal(err)
	}
	second, err := bs.Program(t.Context(), Succession{Program: "alpha"})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"## Open commitments", "- - commitment-1: A summary each Friday.", "+ none", "## Open follow-ups", "+ - f-2, no trigger: New one."}
	if got := strings.Split(strings.TrimSpace(Diff(first, second)), "\n"); !slices.Equal(got, want) {
		t.Errorf("the difference:\n%s", strings.Join(got, "\n"))
	}
	if got := Diff(second, second); got != "" {
		t.Errorf("the same brief differs: %s", got)
	}
}

// REQ-G1.7: the worker launched after a wait is briefed from the store: what
// it was on, what it waited for, its requests with their words, and the items
// it had not read.
func TestAWaitedWorkerIsBriefedFromTheStore(t *testing.T) {
	b, bs := estate(t)
	if err := b.prompt("u", "Use the new name."); err != nil {
		t.Fatal(err)
	}
	if _, err := b.Store.Send(t.Context(), "note-1", "mc", "u", "The checks run now."); err != nil {
		t.Fatal(err)
	}
	text, given, err := bs.Worker(t.Context(), store.Wait{Session: "u", Reason: "The checks of 12.", Over: "ci pr:12"})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"demo/3", "b3", "The checks of 12.", "ci pr:12", "> Use the new name.", "> The checks run now."} {
		if !strings.Contains(text, want) {
			t.Errorf("the brief lacks %q:\n%s", want, text)
		}
	}
	if !slices.Contains(given, "note-1") || slices.Contains(given, "result-1") {
		t.Errorf("given %v", given)
	}
	if strings.Contains(text, "Rename the page") {
		t.Error("another session's request is in it")
	}
}
