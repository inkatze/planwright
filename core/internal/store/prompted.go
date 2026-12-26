package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
)

// RecordsSlice names the live switch of the answer and approval records, which
// goes on everywhere at once.
const RecordsSlice = "approval-records"

// selectorTool is the harness tool a session asks the operator through.
const selectorTool = "AskUserQuestion"

// prompted is the part of a worker's permission prompt that holds a
// selector's call.
type prompted struct {
	Request struct {
		Tool  string          `json:"tool_name"`
		Input json.RawMessage `json:"input"`
	} `json:"request"`
}

// openPromptAsks opens an ask for each question of a selector a worker's
// prompt is for, so the operator's answer to them answers the prompt. A prompt
// whose questions cannot each be told apart, or hold a credential the store
// masks, opens none: its owner answers it as any other. So does one raised
// while the records' switch is off, or under the id of a pruned prompt whose
// questions were stored.
func (s *Store) openPromptAsks(ctx context.Context, tx *sql.Tx, it Item, body string) error {
	var records, reused bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM live_switches WHERE slice=? AND state=?),
		EXISTS (SELECT 1 FROM asks WHERE prompt=?)`, RecordsSlice, SwitchOn, it.ID).Scan(&records, &reused); err != nil || !records || reused {
		return err
	}
	var p prompted
	var in struct {
		Questions []json.RawMessage `json:"questions"`
	}
	if json.Unmarshal([]byte(body), &p) != nil || p.Request.Tool != selectorTool || json.Unmarshal(p.Request.Input, &in) != nil {
		return nil //nolint:nilerr // a body that is no selector call opens no ask
	}
	// The worker matches each answer to its own question, and is answered from
	// the stored prompt, so the two must hold the same questions.
	var kept prompted
	var stored struct {
		Questions []json.RawMessage `json:"questions"`
	}
	if json.Unmarshal([]byte(it.Body), &kept) != nil || json.Unmarshal(kept.Request.Input, &stored) != nil || len(stored.Questions) != len(in.Questions) {
		return nil //nolint:nilerr // a prompt masking left unreadable is its owner's to answer
	}
	type question struct{ text, shape string }
	read, seen := make([]question, 0, len(in.Questions)), map[string]bool{}
	for i, raw := range in.Questions {
		text, _, shape, err := asked(raw)
		if err != nil || seen[text] {
			return nil //nolint:nilerr // an unreadable question leaves the whole prompt to its owner
		}
		if _, _, masked, err := asked(stored.Questions[i]); err != nil || masked != shape {
			return nil //nolint:nilerr // a masked question does too
		}
		seen[text] = true
		read = append(read, question{text, shape})
	}
	for i, raw := range in.Questions {
		id := fmt.Sprintf("%s:%d", it.ID, i+1)
		if err := s.insertAsk(ctx, tx, Ask{ID: id, Session: it.Source, Question: raw}, originPrompt, read[i].text, read[i].shape); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE asks SET prompt=?, position=? WHERE id=?", it.ID, i, id); err != nil {
			return err
		}
	}
	return nil
}

// answerPrompt answers a worker's prompt with the operator's answers once
// each of its questions has one: the selector's own input with the answers
// beside it, as the harness gives a session its selector's result.
func (s *Store) answerPrompt(ctx context.Context, tx *sql.Tx, prompt string) error {
	it, err := itemOf(ctx, tx, prompt)
	if err != nil {
		return err
	}
	if it == nil || it.State == "answered" {
		return fmt.Errorf("%w: %s", ErrAnswered, prompt)
	}
	var p prompted
	in := map[string]json.RawMessage{}
	var questions []struct {
		Question string `json:"question"`
	}
	if err := json.Unmarshal([]byte(it.Body), &p); err != nil {
		return fmt.Errorf("store: the prompt %s: %w", prompt, err)
	}
	if err := json.Unmarshal(p.Request.Input, &in); err != nil {
		return fmt.Errorf("store: the prompt %s: %w", prompt, err)
	}
	if err := json.Unmarshal(in["questions"], &questions); err != nil {
		return fmt.Errorf("store: the prompt %s: %w", prompt, err)
	}
	words, err := texts(ctx, tx, `SELECT w.words FROM asks a JOIN answers w ON w.ask=a.id WHERE a.prompt=? ORDER BY a.position`, prompt)
	if err != nil || len(words) < len(questions) {
		return err
	}
	answers := map[string]string{}
	for i, q := range questions {
		answers[q.Question] = words[i]
	}
	if in["answers"], err = json.Marshal(answers); err != nil {
		return err
	}
	b, err := json.Marshal(map[string]any{"behavior": "allow", "updatedInput": in})
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET state='answered', answer=?, done=? WHERE id=?", string(b), s.clock.Now().Unix(), prompt)
	return err
}
