package question

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const (
	noLimit    = "The release starts an hour sooner."
	noLimitEs  = "La entrega empieza una hora antes."
	goodAsk    = "Which job should run first tonight?"
	goodAskEs  = "¿Qué trabajo va primero esta noche?"
	limitLabel = "Run the slow job first"
)

// described asks a conforming question whose second option is described by d.
func described(t *testing.T, d string) Verdict {
	t.Helper()
	return every(t).Check(ask(goodAsk, keep, opt{limitLabel, d}))
}

// printedWords are the words a refusal for a missing limit tells the session.
func printedWords(t *testing.T, v Verdict) []string {
	t.Helper()
	if len(v.Reasons) != 1 {
		t.Fatalf("reasons %q, want one", v.Reasons)
	}
	_, list, ok := strings.Cut(v.Reasons[0], "one of these words: ")
	list, _, ok2 := strings.Cut(list, ", or a contraction in n't")
	if !ok || !ok2 {
		t.Fatalf("the reason %q lists no words", v.Reasons[0])
	}
	return strings.Split(list, ", ")
}

// REQ-E1.11: an option with no stated limit is returned with the option named
// and the words that state one, in both languages.
func TestAMissingLimitNamesTheOptionAndTheWords(t *testing.T) {
	v := described(t, noLimit)
	words := printedWords(t, v)
	if !strings.Contains(v.Reasons[0], OptionConsequence) || !strings.Contains(v.Reasons[0], "no word stating a limit in option 2;") {
		t.Errorf("the reason %q does not name option 2 alone", v.Reasons[0])
	}
	for _, w := range []string{
		"not", "no", "never", "none", "nothing", "only", "unless", "except", "without", "cannot", "but", "until", "still", "limit", "limits", "limited",
		"nunca", "jamás", "nada", "ni", "ningún", "ninguna", "solo", "sólo", "solamente", "únicamente", "sin", "salvo", "excepto", "hasta", "pero",
		"límite", "limita",
	} {
		if !slices.Contains(words, w) {
			t.Errorf("the reason does not list %q", w)
		}
	}
}

// The shadow-hook doc lists the words the check reads.
func TestTheDocListsTheWords(t *testing.T) {
	b, err := os.ReadFile(filepath.Join(repoRoot(t), "docs", "core-rewrite", "shadow-hook.md"))
	if err != nil {
		t.Fatal(err)
	}
	_, list, _ := strings.Cut(string(b), "or a contraction in `n't`: ")
	list, _, ok := strings.Cut(list, ". They count")
	got := strings.Split(strings.ReplaceAll(strings.Join(strings.Fields(list), " "), ";", ","), ", ")
	if !ok || !slices.Equal(got, limitWords) {
		t.Errorf("the doc lists %q, want %q", got, limitWords)
	}
}

// Every option with no limit is named, the words listed once.
func TestEveryOptionWithNoLimitIsNamed(t *testing.T) {
	v := every(t).Check(ask(goodAsk, opt{"Keep", noLimit}, move, opt{"Swap", noLimit}))
	printedWords(t, v)
	if !strings.Contains(v.Reasons[0], "no word stating a limit in option 1, option 3;") {
		t.Errorf("the reason %q does not name options 1 and 3", v.Reasons[0])
	}
}

// decomposed writes the accented letters of the listed words as a letter and
// a combining mark.
var decomposed = strings.NewReplacer("á", "a\u0301", "é", "e\u0301", "í", "i\u0301", "ó", "o\u0301", "ú", "u\u0301")

// Each word the reason lists states a limit wherever it stands in the
// description, its accents composed, decomposed or left out, in any case.
func TestEachListedWordStatesALimit(t *testing.T) {
	words := printedWords(t, described(t, noLimit))
	plain := strings.NewReplacer("á", "a", "é", "e", "í", "i", "ó", "o", "ú", "u")
	for _, w := range append(words, "doesn't", "doesn’t") {
		for _, spelled := range []string{w, decomposed.Replace(w), plain.Replace(w), strings.ToUpper(w)} {
			for _, d := range []string{
				spelled + ", " + noLimitEs, "La entrega, " + spelled + ", empieza antes.", "La entrega empieza antes " + spelled, noLimit + " (" + spelled + ")",
			} {
				if v := described(t, d); v.Refused() {
					t.Errorf("%q was read as stating no limit: %v", d, v.Reasons)
				}
			}
		}
	}
}

// A limit in words the list does not hold is returned once: rewritten with any
// word of the reason, it passes.
func TestASecondAskingPassesWithAWordOfTheReason(t *testing.T) {
	first := "It covers this branch; other branches stay as they are."
	v := described(t, first)
	for _, w := range printedWords(t, v) {
		if again := described(t, "It covers this branch, "+w+" others."); again.Refused() {
			t.Errorf("%q did not pass the second asking: %v", w, again.Reasons)
		}
	}
}

// A listed word inside a longer one states no limit.
func TestAWordInsideAnotherIsNoLimit(t *testing.T) {
	for _, d := range []string{
		"It has run since Monday.", "Un casino nuevo abre antes.", "The button moves.", "A notable gain.", "The début moves.", "The débit is nonetheless paid.",
		"La resolución llega antes.", "Con sinceridad, llega antes.", "Un resultado insólito.", "Se puede nadar.", "Un perol grande.", "La señal llega antes.",
		"El sin\u0303or llega antes.", "The unlimitedness grows.", "Runs with no_wait set.", "The no2 filter runs.", "Runs on x64no.",
		"El equipo salvó la entrega.", "El equipo salvo\u0301 la entrega.",
	} {
		if v := described(t, d); !v.Refused() {
			t.Errorf("%q passed", d)
		} else {
			printedWords(t, v)
		}
	}
}

// The rule on limits holds in every language: a consequence with no listed
// word is returned with the same words.
func TestALimitIsAskedForInEveryLanguage(t *testing.T) {
	want := printedWords(t, described(t, noLimit))
	for _, d := range []string{noLimitEs, "Die Freigabe beginnt eine Stunde früher.", "La publication commence une heure plus tôt.", "リリースが一時間早く始まります。"} {
		if got := printedWords(t, described(t, d)); !slices.Equal(got, want) {
			t.Errorf("%q listed %q, want %q", d, got, want)
		}
	}
}

// A word inside a code span is part of a command and states no limit.
func TestAFlagInACodeSpanIsNoLimit(t *testing.T) {
	if v := described(t, "It runs `git push --no-verify` tonight."); !v.Refused() {
		t.Error("a flag was read as a limit")
	}
	for _, d := range []string{"It runs ``git log `x` --no-merges`` tonight.", "It runs this tonight:\n````\n```\ngit push --no-verify\n````",
		"It runs this tonight:\n   ```\ngit push --no-verify\n   ```", "It runs this tonight:\n```\ngo\n    ```\ngit push --no-verify\n```",
		"It runs this tonight:\n```\ngo\n```sh\ngit push --no-verify\n```", "It runs this tonight:\n```\ngit push --no-verify\n````",
	} {
		if v := described(t, d); !v.Refused() {
			t.Errorf("%q: a flag was read as a limit", d)
		}
	}
	for _, d := range []string{
		"It runs `git push` but checks no other branch.", "It drops the ` sign but keeps the ` key.", "It drops the ` sign, not the word.",
		"It runs this:\n```\ngit push\n```\nIt checks no other branch.", "It runs this:\n```\ngit push\nIt checks no other branch.",
		"A menos\nque falle, corre antes.", "It runs `go`,not`rm`.", "It runs this:\n````\n```\nIt does not stop.\n```",
		"It runs this:\n    ```\nIt checks no other branch.\n    ```", "It runs this:\n``\nIt checks no other branch.\n``",
		"```go``` runs it.\nIt checks no other branch.\n```", "It keeps the `old\nand no other` one.",
	} {
		if v := described(t, d); v.Refused() {
			t.Errorf("%q: a limit outside code was missed: %v", d, v.Reasons)
		}
	}
}

func TestAFenceThatNeverClosesHidesNothing(t *testing.T) {
	text := strings.Repeat("```a\n", 1000)
	if got := masked(text); got != text {
		t.Error("a fence that never closes hid text")
	}
}

// Each run of backticks is paired by looking at it once, so the work grows
// with the text and no faster.
func TestPairingBackticksLooksAtEachRunOnce(t *testing.T) {
	const runs = 1000
	for name, length := range map[string]func(i int) int{
		"no two alike": func(i int) int { return i + 1 },
		"all alike":    func(int) int { return 1 },
		"two lengths":  func(i int) int { return 1 + i%2 },
	} {
		looks := 0
		next := partners(runs, func(i int) int { looks++; return length(i) })
		if looks > runs {
			t.Errorf("%s: %d looks at %d runs", name, looks, runs)
		}
		for i, got := range next {
			want := 0
			for j := i + 1; j < runs; j++ {
				if length(j) == length(i) {
					want = j
					break
				}
			}
			if got != want {
				t.Fatalf("%s: run %d is paired with %d, want %d", name, i, got, want)
			}
		}
	}
}

func TestTheCodeSpansOfALine(t *testing.T) {
	for line, want := range map[string][]string{
		"no code here":              nil,
		"`a` and `b`":               {"a", "b"},
		"``a `b` c`` d":             {"a `b` c"},
		"` a` b`":                   nil,
		"`a ` b":                    nil,
		"a ` sign and a ` key":      nil,
		"```a`` b` c```":            {"a`` b` c"},
		"`a``b`":                    {"a``b"},
		"`` `a`":                    {"a"},
		"an open `run and ``more``": {"more"},
	} {
		var got []string
		for _, s := range spansOf(line) {
			got = append(got, line[s[0]:s[1]])
		}
		if !slices.Equal(got, want) {
			t.Errorf("%q holds the spans %q, want %q", line, got, want)
		}
	}
}

// The words are listed once a call: a later question's reason points at them.
func TestTheWordsAreListedOnceACall(t *testing.T) {
	var qs []any
	for range 2 {
		var in map[string][]any
		if err := json.Unmarshal(ask(goodAsk, keep, opt{limitLabel, noLimit}), &in); err != nil {
			t.Fatal(err)
		}
		qs = append(qs, in["questions"]...)
	}
	call, err := json.Marshal(map[string]any{"questions": qs})
	if err != nil {
		t.Fatal(err)
	}
	v := every(t).Check(call)
	if len(v.Reasons) != 2 {
		t.Fatalf("reasons %q, want one a question", v.Reasons)
	}
	printedWords(t, Verdict{Reasons: v.Reasons[:1]})
	if first := every(t).Check(json.RawMessage(strings.Replace(string(call), "first tonight?", "first? And last?", 1))); len(first.Reasons) != 3 {
		t.Errorf("reasons %q, want three", first.Reasons)
	} else {
		printedWords(t, Verdict{Reasons: first.Reasons[:1]})
	}
	if want := OptionConsequence + ": question 2: no word stating a limit in option 2; say it with one of the words listed above"; v.Reasons[1] != want {
		t.Errorf("the second reason is %q, want %q", v.Reasons[1], want)
	}
}

// REQ-E1.11: the other rules hold in a Spanish question as in an English one.
func TestTheRulesHoldInSpanish(t *testing.T) {
	seguir := opt{"Dejar el orden", "No se mueve nada; la espera sigue igual."}
	antes := opt{"Correrlo primero", "La entrega empieza antes, pero solo si hay una máquina libre."}
	if v := every(t).Check(ask(goodAskEs, seguir, antes)); v.Refused() {
		t.Fatalf("a conforming question was refused: %v", v.Reasons)
	}
	for _, c := range []struct{ q, rule, names string }{
		{"¿Se cumple REQ-E1.11 en esta corrida?", NoIdentifiers, "REQ-E1.11"},
		{"¿Seguimos con la tarea 5.2 esta noche?", NoIdentifiers, "tarea 5.2"},
		{"¿Cierro las tareas 5.1 y 5.2?", NoIdentifiers, "tareas 5.1"},
		{"[Riesgos] ¿Qué trabajo va primero?", NoSectionTags, "[Riesgos]"},
		{"¿Va primero el trabajo lento? ¿O espera a la entrega?", OneAsk, "2 asks"},
	} {
		v := every(t).Check(ask(c.q, seguir, antes))
		if len(v.Reasons) != 1 || !strings.Contains(v.Reasons[0], c.rule) || !strings.Contains(v.Reasons[0], c.names) {
			t.Errorf("%q gave %q, want one reason of %s naming %q", c.q, v.Reasons, c.rule, c.names)
		}
	}
}

// A task's number is an identifier in the plural too; an amount given to a
// task is none.
func TestATasksNumberAndATasksAmount(t *testing.T) {
	for q, refused := range map[string]bool{
		"Are tasks 5.1 and 5.2 both done?":                          true,
		"Are tasks 5 and 6 both done?":                              true,
		"Should tasks 5, 6 and 7 wait?":                             true,
		"Should tasks 5-7 wait?":                                    true,
		"¿Cierro las tareas 5 y 6?":                                 true,
		"Is task 5 done?":                                           true,
		"Is each task 5.2 step done?":                               true,
		"Task 3 times out; should I stop it?":                       true,
		"Is task 5 days behind?":                                    true,
		"Should each task 10 minutes long be split?":                false,
		"Should every task 30 seconds long be dropped?":             false,
		"¿Le doy a cada tarea 10 minutos?":                          false,
		"¿Repito cada tarea 3 veces?":                               false,
		"Should I give the review task 50% of the day?":             false,
		"Should I give the review task 50 % of the day?":            false,
		"Should I run the tasks 2 at a time?":                       false,
		"¿Corro las tareas 2 a la vez?":                             false,
		"Should I give the review task 12.5% of the day?":           false,
		"¿Le doy a la tarea 12,5 % del día?":                        false,
		"¿Le doy a cada tarea 2,5 horas?":                           false,
		"Should I run the tasks 2 or 3 at a time?":                  false,
		"¿Corro las tareas 2 o 3 a la vez?":                         false,
		"Should tasks 10-15 minutes long be split?":                 false,
		"Should tasks 5 or 6 go first?":                             true,
		"Should tasks 5,6 wait?":                                    true,
		"Should tasks 5 & 6 wait?":                                  true,
		"Should tasks 5 through 7 wait?":                            true,
		"Is TASK 5.2 done?":                                         true,
		"Is task  5.2 done?":                                        true,
		"Is task\n5.2 done?":                                        true,
		"Is task\u00a05.2 done?":                                    true,
		"Does every task 5 test run again?":                         true,
		"Does each task 5 step pass?":                               true,
		"¿Corro las tareas 5 y 6 a la vez?":                         true,
		"Are tasks 5 and 6 days behind?":                            true,
		"Are tasks 5.2 days behind?":                                false,
		"Should I retry the tasks 2 or 3 times?":                    false,
		"¿Repito las tareas 2 o 3 veces?":                           false,
		"Should tasks 2-3 weeks long be split?":                     false,
		"Should tasks 1.5 to 2 hours long be split?":                false,
		"Should I give the tasks 12.5% of the day?":                 false,
		"Should I give the tasks 10-20% of the day?":                false,
		"¿Le doy a cada tarea 2.5 horas?":                           false,
		"Should each task 2.5 hours long be split?":                 false,
		"¿Le doy a cada tarea 3 intentos?":                          false,
		"¿Le doy a cada tarea 2 años?":                              false,
		"¿Le doy a cada tarea 500 milisegundos?":                    false,
		"¿Le doy a cada tarea 2 GB?":                                false,
		"Should I give the tasks 10,000 tokens each?":               false,
		"Should I give the tasks 1,000 rows each?":                  false,
		"Should I give the tasks 10,000 or 20,000 rows each?":       false,
		"Should I give the task 1,500 rows?":                        false,
		"¿Doy a las tareas 1.000 filas?":                            false,
		"Should I give the tasks 1.5 hours each?":                   false,
		"Should I make the tasks 1.5 times longer?":                 false,
		"¿Le doy a las tareas 2,5 horas?":                           false,
		"Should I run the tasks 2 or 3 more times?":                 false,
		"Should I give the tasks 5-10 min each?":                    false,
		"Should I give the tasks 10 to 20 percent of the day?":      false,
		"Should I give the review task 50 percent of the day?":      false,
		"¿Repito la tarea 3 veces?":                                 false,
		"¿Le doy a esta tarea 2 horas más?":                         false,
		"¿Le doy a la tarea el 50 por ciento del día?":              false,
		"¿Le doy a la tarea 50 por ciento del día?":                 false,
		"¿Le doy a cada tarea 2 o 3 horas?":                         false,
		"¿Le doy a cada tarea 5 a 10 minutos?":                      false,
		"¿Repito cada tarea 1 vez?":                                 false,
		"Should I retry the task 3 times?":                          true,
		"Should I discard the task 5 attempt?":                      true,
		"Should the task 5.2 retries stop at three?":                true,
		"Should I stop the run when the task 5 times out?":          true,
		"Should I wait for the task 5 week two report?":             true,
		"¿Corro la tarea 5 a la vez?":                               true,
		"¿Corro la tarea 5.2 a la vez que la 5.3?":                  true,
		"Should I cut task 5 to 50% of the budget?":                 true,
		"Should I set task 5 to 50 percent of the budget?":          true,
		"Is task 5 a 10% change?":                                   true,
		"Should I run task 5 or 10% of the suite first?":            true,
		"¿Limito la tarea 5 a 10 minutos?":                          true,
		"¿Bajo la tarea 5 a 3 intentos?":                            true,
		"Is REQ-E1.110 met?":                                        true,
		"Should each task 5 to 10 minutes long be split?":           false,
		"Should the task 5 test run again?":                         true,
		"¿Cierro la tarea 5 hoy?":                                   true,
		"Is task 5 or 6 days behind?":                               true,
		"Should I run tasks 5 to 7 in parallel?":                    true,
		"Are tasks 5–7 done?":                                       true,
		"¿Cierro las tareas 5 a 7?":                                 true,
		"Should tasks 5, and 6 wait?":                               true,
		"Is task #5 done?":                                          true,
		"Are tasks #5 and #6 done?":                                 true,
		"Is each task 5 or 6 done?":                                 true,
		"Should every task 5 attempt be discarded?":                 true,
		"Is every task 5.2 attempt logged?":                         true,
		"Is every task 5-attempt run done?":                         true,
		"Should each task 1 attempt be logged?":                     false,
		"Is every task 5 week two report in?":                       true,
		"Is every task 5 min check done?":                           true,
		"Is every task 5 or 6 week report in?":                      true,
		"Is esta task 5 week report in?":                            true,
		"Should each task 1 hour long be split?":                    false,
		"Should each task 10-minute long be split?":                 false,
		"¿Le doy a cada tarea 5 min?":                               false,
		"¿Le doy a la tarea 1 hora?":                                false,
		"¿Sigue cada tarea 5 semana a semana?":                      true,
		"Is task 5.100 done?":                                       true,
		"Is task 0.100 done?":                                       true,
		"Is task 5.100.2 done?":                                     true,
		"Is each task 5.100 step done?":                             true,
		"¿Doy a la tarea 1.000 filas?":                              false,
		"Is task 5%20 done?":                                        true,
		"Is task 5 %s done?":                                        true,
		"Is task 5 %.2f done?":                                      true,
		"Is task 5 %-encoded?":                                      true,
		"Is task 5 %(name)s done?":                                  true,
		"Is task 5 percent-encoded?":                                true,
		"Is every task 5 days-old report in?":                       true,
		"Which one is blocked: task 5\npercent done so far is 40.":  true,
		"Retry task 5\n% done so far: 40. Go on?":                   true,
		"Drop esta task 5\nDays left: 3?":                           true,
		"Rerun every task 5\nAttempts so far: 3. Go on?":            true,
		"Pick a limit for every task 5\n- 10 minutes\n- 20 minutes": true,
		"Do I give the task 50%\nof the day?":                       false,
		"¿Le doy a cada tarea 10\nminutos?":                         false,
		"Is every task 5-intento done?":                             true,
		"¿Cierro cada task 5-minúscula?":                            true,
		"Is every task 1 mesón done?":                               true,
		"Do I keep the review task (now the task 50%)?":             false,
		"Should the review task 50%-60% of the day stay?":           false,
		"Do I give the review task 50%, as agreed?":                 false,
		"Do I give the review task 50%":                             false,
		"Should I give the tasks 500 to 1,000 rows each?":           false,
		"Should tasks 5 to 1,000 wait?":                             false,
		"¿Doy a las tareas 500 a 1.000 filas?":                      false,
		"¿Cierro las tareas 5.98 a 5.100?":                          true,
		"Is every task 5 to 1,000 done?":                            true,
		"¿Le doy a la tarea 1.5GB?":                                 false,
		"¿Le doy a cada tarea 1.5GB?":                               false,
		"Should I give the tasks 1.5-2.5GB each?":                   false,
		"¿Cierro la tarea 1.5bis?":                                  true,
		"Is every task 5.2ms done?":                                 true,
		"Is task 5.12 done?":                                        true,
		"Is task 5.1234 done?":                                      true,
		"Are tasks 5.2 done?":                                       true,
		"Are TASKS 5 and 6 done?":                                   true,
		"Should tasks 5 - 7 wait?":                                  true,
		"Should tasks 5&6 wait?":                                    true,
		"¿Cierro las tareas 5, y 6?":                                true,
		"Should each task 5 minor check run?":                       true,
		"Is subtask 5 done?":                                        false,
		"Should the GPT-4 run go first?":                            false,
		"Is task 5th in line?":                                      false,
		"Should I give the task 100,000 rows?":                      false,
		"Each task 10 minutes long: split it?":                      false,
		"Is every task 5 days\u2011old report in?":                  true,
		"Is every task 5 days\u2010old report in?":                  true,
		"Is task 5 percent\u2011encoded?":                           true,
		"Are tasks #5.2 done?":                                      true,
		"Do I give the review task 50%?":                            false,
		"The review task 50%. Go on?":                               false,
		"Should the review task 50%–60 % of the day stay?":          false,
		"Should I give the review task 50 PERCENT of the day?":      false,
		"Should each TASK 10 minutes long be split?":                false,
		"Is every TASK 5 WEEK report in?":                           true,
		"Retry TASK 5\n% done so far: 40. Go on?":                   true,
		"Retry task 5\r% done so far: 40. Go on?":                   true,
		"Retry task 5\u2028% done so far: 40. Go on?":               true,
		"Should I give the tasks 1.000 rows each?":                  false,
		"¿Doy a las tareas 10.000 filas?":                           false,
		"¿Doy a las tareas 500 a 1,000 filas?":                      false,
		"¿Cierro la tarea 5.1234?":                                  true,
		"¿Cierro la tarea 1.5mesa?":                                 true,
		"¿Le doy a la tarea 1,25GB?":                                false,
		"La tarea 10 minutos, ¿la parto?":                           false,
		"Are tasks  5 and 6 done?":                                  true,
	} {
		v := every(t).Check(ask(q, keep, move))
		if v.Refused() != refused {
			t.Errorf("%q: reasons %q, want refused %v", q, v.Reasons, refused)
		}
		for _, why := range v.Reasons {
			if !strings.HasPrefix(why, NoIdentifiers) {
				t.Errorf("%q was refused for another rule: %q", q, why)
			}
		}
	}
}

// Every spelling of a unit makes the number before it an amount.
func TestEachUnitMakesAnAmount(t *testing.T) {
	for unit := range strings.FieldsSeq("times veces attempts tries retries intentos kb mb gb tb KB GB ms mins milliseconds seconds minutes hours " +
		"days weeks months years milisegundos segundos minutos horas dias días semanas meses años percent %") {
		for _, q := range []string{"Should each task 2 " + unit + " long be split?", "Should tasks 2 or 3 " + unit + " long be split?"} {
			if v := every(t).Check(ask(q, keep, move)); v.Refused() {
				t.Errorf("%q was refused: %q", q, v.Reasons)
			}
		}
	}
	for _, end := range ";:!]\"'”’»*`—" {
		if q := "Is the review task 50%" + string(end); every(t).Check(ask(q, keep, move)).Refused() {
			t.Errorf("%q was refused", q)
		}
	}
	for unit := range strings.FieldsSeq("time vez attempt try retry intento min millisecond second minute hour day week month year milisegundo segundo minuto hora dia día semana mes año") {
		if q := "Is each task 5 " + unit + " report in?"; !every(t).Check(ask(q, keep, move)).Refused() {
			t.Errorf("%q passed", q)
		}
		if q := "Is each task 1 " + unit + " long?"; every(t).Check(ask(q, keep, move)).Refused() && unit != "time" && unit != "try" && unit != "retry" {
			t.Errorf("%q was refused", q)
		}
	}
}

// Brackets and question marks in code are part of it, and a tag is read in
// any script.
func TestCodeHoldsNoTagAndNoAsk(t *testing.T) {
	r := every(t)
	for _, q := range []string{
		"Should `retries[0]` keep its value?", "Should the commit carry `[skip ci]`?", "Should I delete every file `log.?` matches?",
		"Run this tonight?\n```sh\n[ -f done ] || rm log.? # sure?\n```",
	} {
		if v := r.Check(ask(q, keep, move)); v.Refused() {
			t.Errorf("%q was refused: %v", q, v.Reasons)
		}
	}
	for q, rule := range map[string]string{
		"[Ñ] Which job should run first?":                    NoSectionTags,
		"[リスク] Which job should run first?":                  NoSectionTags,
		"[Risks] Should `list[0]` stay?":                     NoSectionTags,
		"[`Risks`] Which job should run first?":              NoSectionTags,
		"[Risks `list[0]`] Which job should run first?":      NoSectionTags,
		"Drop the ` sign [Risks] or the ` key?":              NoSectionTags,
		"Should `log.?` go? Or should it stay?":              OneAsk,
		"Is `D-33` settled?":                                 NoIdentifiers,
		"Should the branch `fix/T-12` be deleted this week?": NoIdentifiers,
	} {
		if v := r.Check(ask(q, keep, move)); len(v.Reasons) != 1 || !strings.HasPrefix(v.Reasons[0], rule) {
			t.Errorf("%q gave %q, want one reason of %s", q, v.Reasons, rule)
		}
	}
	if v := r.Check(ask("[`Risks`] Which job should run first?", keep, move)); !strings.Contains(strings.Join(v.Reasons, ""), "[`Risks`]") {
		t.Errorf("the reason %q does not quote the tag as written", v.Reasons)
	}
}

// A title quoted with its question mark, and a link's escaped query, are no
// ask of the question's own.
func TestAQuotedTitleIsNoSecondAsk(t *testing.T) {
	r := every(t)
	for _, q := range []string{
		`Should the button say "Delete?" or "Remove for good"?`, "Should the page be titled “Ready to merge?” from now on?", "¿Dejo el título «¿Listo?» en la página?",
		"Should I open https://example.com/list?%71=1 first?", "Should I open https://example.com/list?&page=2 first?",
		"Should I open https://example.com/list?=2 first?", "Should the page 'Ready?' stay?", "Should the page ‘Ready?’ stay?",
		"Should I open https://example.com/list?_page=2 first?", "Should I open https://example.com/list?$top=2 first?",
		"Should I open /list?&page=2 first?", "Should I open /list?=2 first?", "Should I open /list?%71=1 first?",
		"Should I open [the page](https://example.com/list?) first?", "Should I open [the page](/list?-x) first?",
		"Je garde le titre « Prêt ? » ?", "「準備？」という題のままにしますか？", "Behalten wir den Titel »Fertig?« so?",
		`Should the page **"Ready?"** stay?`, `Is it "Delete?", "Keep?" or "Drop"?`, "Should I open /login?https://example.com/a first?",
		"هل نبقي العنوان «جاهز؟»، كما هو؟", "Should the page 'Don't go?' stay?", "Behalten wir „Fertig?“ so?", `Is it ("Ready?") for now?`,
		"Should I open <https://example.com/a?&b=1> first?", "Should I open [`the page`](/list?-x) first?",
		"Should I open /list?&page= first?", `Should the title "5 jobs?" stay?`, `¿Dejo el título "¿Listo?" en la página?`, `Should the button say "Really??" from now on?`,
		"『準備？』という題のままにしますか？", "Behalten wir ‚Fertig?‘ so?", "Zostawiamy „Gotowe?” na stronie?", "Behåller vi ”Klar?” som titel?",
		"Behåller vi »Klar?» som titel?", "Houden we ‚Klaar?’ als titel?", "Behåller vi ’Klar?’ som titel?", "Should the page ‘Don’t go?’ stay?",
		"标题用“准备好了？”，还是别的？", "「準備？」、「完了？」のどちらにしますか？", "هل العنوان «جاهز؟»؟", "今すぐ進めますか？？", "Merge it now???",
	} {
		if v := r.Check(ask(q, keep, move)); v.Refused() {
			t.Errorf("%q was refused: %v", q, v.Reasons)
		}
	}
	for _, q := range []string{`Should the button say "Delete?"? Or should it go?`, "Merge it now?? Or wait?", "Merge it (today?) or wait?",
		`Is the title "Ready?" Should it go?`, "¿Se llama «¿Listo?» ¿Lo cambio?", "¿Se llama «¿Listo?» Último aviso: ¿lo cambio?",
		"هل ندمجه الآن؟ أم ننتظر؟", "Open https://example.com/a? Or wait?", "https://example.com/1を開きますか？それとも待ちますか？",
		`"Should it run first? Or should it wait?"`, `Should it run first? Or should the page say "Ready?"`, `"Should it run first?" "Or should it wait?"`,
		`Should the page say "Ready?". Or should it go?`, `Should the page say "Ready?" (Or should it go?)`,
		"Should [it run first?](https://example.com/1) Or should it wait?", "[Should it run first?](https://example.com/1) [Or should it wait?](/2)",
		"Soll es jetzt laufen? »Später« heißt morgen. Oder warten wir?", "Heißt der Knopf »Fertig«? »Los« ist kürzer. Nehmen wir das?",
		"Soll es jetzt laufen? »später« heißt morgen. Oder warten wir?", "「先に実行しますか？」。それとも待ちますか？", "「先に実行しますか？」\nそれとも待ちますか？",
		"実行しますか？「あとで」は明日です。それとも待ちますか？", `**"Should it run first?"** Or should it wait?`, `"Should it run first?" **Or** should it wait?`,
		"Ship it now??Or hold it??", "Ship it now?& Or hold it?", "Ship it now?% Or hold it?", "Ship it now?= Or hold it?", "Ship it now?=Or hold it?",
		"Merge (https://example.com/a)?**Now**?", `Open https://example.com/a?"Now"?`, "Open https://example.com/a?'Now'?", "Open https://example.com/a?_Now_?",
		"Open https://example.com/a?b=1?'Now'?", "Is a/b?&Or c?", "Drop /?= or keep it?", "Which page?/list?page=2 or /new?", "Ready?./list?page=2 and then go on?", "Ship it now?' or hold it?", `Ship it now?", or hold it?`, `Is the "Ready" page done?" or not?`, `Is the "Ready"page done?" or not?`,
		"Don't ship it now?' or hold it?", "Pick one](ship-it?,hold-it?) now?", "Pick [](ship-it?,hold-it?) now?", "Is it \"ready?\"\n\nor should it wait?",
		"Ship it now?» or hold it?", "Ship it now?” or hold it?", "準備しますか？」と待ちますか？",
		`"Should it run first?" - Or should it wait?`, `Is the title "Ready?"; should it go?`, `Do I drop the " sign now?" or not?`, `Is the 5"x page done?" or not?`,
		`Is it "done."then ready?" or not?`, `Is it "done,"then ready?" or not?`, `Is it "done)"then ready?" or not?`, `Is it "done…"then ready?" or not?`, "« On le lance ? »\u00a0Ou on attend ?"} {
		if v := r.Check(ask(q, keep, move)); len(v.Reasons) != 1 || !strings.HasPrefix(v.Reasons[0], OneAsk) {
			t.Errorf("%q gave %q, want one reason of %s", q, v.Reasons, OneAsk)
		}
	}
}

// The words stand first, before reasons that may be many.
func TestTheWordsStandBeforeTheOtherReasons(t *testing.T) {
	v := every(t).Check(ask("Is D-33 settled? Or D-34?", keep, opt{limitLabel, noLimit}))
	if len(v.Reasons) != 4 {
		t.Fatalf("reasons %q, want four", v.Reasons)
	}
	printedWords(t, Verdict{Reasons: v.Reasons[:1]})
}

// Each judge alone finds its own fault: with its rule out of the block, the
// question it returned passes.
func TestEachJudgeAloneFindsItsFault(t *testing.T) {
	all := []string{NoIdentifiers, NoSectionTags, OneAsk, OptionConsequence}
	for rule, in := range map[string]struct {
		q string
		o opt
	}{
		NoIdentifiers:     {"Is D-33 settled?", move},
		NoSectionTags:     {"[Risks] " + goodAsk, move},
		OneAsk:            {"Should it run first? Or should it wait?", move},
		OptionConsequence: {goodAsk, opt{limitLabel, noLimit}},
	} {
		var others []string
		for _, id := range all {
			if id != rule {
				others = append(others, entry(id, id))
			}
		}
		without, err := FromEntries(strings.Join(others, "\n"))
		if err != nil {
			t.Fatal(err)
		}
		question := ask(in.q, keep, in.o)
		if v := every(t).Check(question); len(v.Reasons) != 1 || !strings.HasPrefix(v.Reasons[0], rule) {
			t.Errorf("%s: reasons %q", rule, v.Reasons)
		}
		if v := without.Check(question); v.Refused() {
			t.Errorf("%s: refused with its rule gone: %v", rule, v.Reasons)
		}
	}
}
