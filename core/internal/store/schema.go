package store

// migrations run forward only; the store's schema version is how many have
// been applied. A shipped entry is never edited: a change is a new entry.
var migrations = []string{`
CREATE TABLE sessions (
  id TEXT PRIMARY KEY, type TEXT NOT NULL, program TEXT, owner TEXT, unit TEXT, branch TEXT,
  pr TEXT, worktree TEXT, protected TEXT NOT NULL DEFAULT '[]', state TEXT NOT NULL DEFAULT 'live',
  created INTEGER NOT NULL, updated INTEGER NOT NULL
) STRICT;
CREATE TABLE leases (
  name TEXT PRIMARY KEY, session TEXT NOT NULL REFERENCES sessions(id), taken INTEGER NOT NULL,
  expires INTEGER NOT NULL
) STRICT;
CREATE TABLE events (
  id INTEGER PRIMARY KEY, session TEXT, kind TEXT NOT NULL, body TEXT NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE INDEX events_at ON events(at);
CREATE TABLE prompts (
  id TEXT PRIMARY KEY, session TEXT NOT NULL, envelope TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','answered','undeliverable')),
  answer TEXT CHECK (answer IN ('allow','deny')), at INTEGER NOT NULL, answered INTEGER
) STRICT;
CREATE INDEX prompts_at ON prompts(at);
CREATE TABLE inbox (
  id INTEGER PRIMARY KEY, owner TEXT NOT NULL, prompt TEXT NOT NULL REFERENCES prompts(id),
  state TEXT NOT NULL DEFAULT 'queued' CHECK (state IN ('queued','delivered','read','answered','escalated')),
  attempts INTEGER NOT NULL DEFAULT 0, at INTEGER NOT NULL, UNIQUE (owner, prompt)
) STRICT;
CREATE TABLE approvals (
  id TEXT PRIMARY KEY, act TEXT NOT NULL, target TEXT NOT NULL, commit_sha TEXT NOT NULL,
  words TEXT NOT NULL, source TEXT NOT NULL, scope TEXT, expires INTEGER, used INTEGER,
  at INTEGER NOT NULL, CHECK (scope IS NULL OR expires IS NOT NULL)
) STRICT;
CREATE TABLE rules (
  id TEXT PRIMARY KEY, text TEXT NOT NULL, program TEXT, at INTEGER NOT NULL
) STRICT;
CREATE TABLE duties (
  id TEXT PRIMARY KEY, program TEXT, text TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'open',
  due INTEGER, at INTEGER NOT NULL
) STRICT;
CREATE TABLE step_records (
  run TEXT NOT NULL, point TEXT NOT NULL, seq INTEGER NOT NULL, step TEXT NOT NULL,
  outcome TEXT NOT NULL, start_head TEXT NOT NULL, end_head TEXT, started INTEGER NOT NULL,
  ended INTEGER, PRIMARY KEY (run, point, seq)
) STRICT;
CREATE TABLE decisions (
  id INTEGER PRIMARY KEY, session TEXT, outcome TEXT NOT NULL, tier TEXT NOT NULL, class TEXT,
  digest TEXT NOT NULL, log_offset INTEGER NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE INDEX decisions_at ON decisions(at);
CREATE INDEX decisions_digest ON decisions(digest);
CREATE TABLE capabilities (
  name TEXT PRIMARY KEY, enabled INTEGER NOT NULL, words TEXT NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE TABLE prunings (
  id INTEGER PRIMARY KEY, subject TEXT NOT NULL, rows INTEGER NOT NULL, rule TEXT NOT NULL,
  at INTEGER NOT NULL
) STRICT;
`, `
ALTER TABLE sessions ADD COLUMN policy TEXT NOT NULL DEFAULT '{}';
`, `
CREATE TABLE live_switches (
  slice TEXT PRIMARY KEY, state TEXT NOT NULL CHECK (state IN ('off','program','on')),
  held INTEGER NOT NULL DEFAULT 0, reported INTEGER NOT NULL DEFAULT 0, at INTEGER NOT NULL
) STRICT;
CREATE TABLE shadow_windows (
  id INTEGER PRIMARY KEY, slice TEXT NOT NULL, opened INTEGER NOT NULL, ended INTEGER, raised INTEGER
) STRICT;
CREATE UNIQUE INDEX shadow_windows_open ON shadow_windows(slice) WHERE ended IS NULL;
CREATE TABLE shadow_tallies (
  window INTEGER NOT NULL REFERENCES shadow_windows(id), session_type TEXT NOT NULL,
  differs TEXT NOT NULL, seen INTEGER NOT NULL, PRIMARY KEY (window, session_type, differs)
) STRICT;
`, `
ALTER TABLE sessions ADD COLUMN repo TEXT;
ALTER TABLE sessions ADD COLUMN release TEXT;
ALTER TABLE approvals ADD COLUMN text_sha TEXT;
`, `
ALTER TABLE live_switches ADD COLUMN version TEXT;
`, `
DROP TABLE step_records;
CREATE TABLE step_caches (worktree TEXT PRIMARY KEY, adopted INTEGER NOT NULL) STRICT;
CREATE TABLE step_units (
  id INTEGER PRIMARY KEY, worktree TEXT NOT NULL, branch TEXT NOT NULL, kind TEXT NOT NULL,
  opened INTEGER NOT NULL, UNIQUE (worktree, branch)
) STRICT;
CREATE TABLE step_runs (
  id INTEGER PRIMARY KEY, unit INTEGER REFERENCES step_units(id), worktree TEXT NOT NULL,
  run TEXT NOT NULL, origin TEXT NOT NULL CHECK (origin IN ('off','live','adopted')),
  opened INTEGER NOT NULL, UNIQUE (worktree, run)
) STRICT;
CREATE TABLE step_points (
  run INTEGER NOT NULL REFERENCES step_runs(id), point TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('resolved','completed','halted')),
  resolved INTEGER NOT NULL, ended INTEGER, PRIMARY KEY (run, point)
) STRICT;
CREATE TABLE step_states (
  run INTEGER NOT NULL, point TEXT NOT NULL, position INTEGER NOT NULL, step TEXT NOT NULL,
  kind TEXT NOT NULL, posture TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('resolved','begun','ended','skipped')),
  started INTEGER, start_head TEXT, PRIMARY KEY (run, point, step),
  FOREIGN KEY (run, point) REFERENCES step_points(run, point)
) STRICT;
CREATE TABLE step_records (
  run INTEGER NOT NULL REFERENCES step_runs(id), seq INTEGER NOT NULL, name TEXT NOT NULL,
  point TEXT NOT NULL, step TEXT NOT NULL, outcome TEXT NOT NULL, body BLOB NOT NULL,
  verified INTEGER NOT NULL CHECK (verified IN (0,1)), at INTEGER NOT NULL, PRIMARY KEY (run, seq)
) STRICT;
CREATE TABLE step_begins (
  worktree TEXT NOT NULL, run TEXT NOT NULL, point TEXT NOT NULL, step TEXT NOT NULL,
  at INTEGER NOT NULL, head TEXT NOT NULL, PRIMARY KEY (worktree, run, point, step)
) STRICT;
`, `
CREATE TABLE review_loops (
  id INTEGER PRIMARY KEY, worktree TEXT NOT NULL, body TEXT NOT NULL, at INTEGER NOT NULL
) STRICT;
`, `
ALTER TABLE sessions ADD COLUMN launcher TEXT;
ALTER TABLE sessions ADD COLUMN attended INTEGER NOT NULL DEFAULT 0;
ALTER TABLE sessions ADD COLUMN holds TEXT;
ALTER TABLE sessions ADD COLUMN owner_role TEXT;
ALTER TABLE sessions ADD COLUMN scratch TEXT;
CREATE UNIQUE INDEX sessions_holds ON sessions(holds) WHERE holds IS NOT NULL AND state='live';
CREATE TABLE inbox_items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('prompt','result','message','question','answer','escalation','failure','readiness')),
  program TEXT, source TEXT NOT NULL, owner TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'queued' CHECK (state IN ('queued','delivered','undeliverable','read','answered')),
  attempts INTEGER NOT NULL DEFAULT 0, delivered_to TEXT, at INTEGER NOT NULL, delivered INTEGER,
  done INTEGER, sent INTEGER, raised_to TEXT, raised INTEGER, pushed INTEGER, refers TEXT,
  answer TEXT, body TEXT NOT NULL
) STRICT;
CREATE INDEX inbox_items_open ON inbox_items(state, owner);
CREATE INDEX inbox_items_source ON inbox_items(source);
CREATE INDEX inbox_items_program ON inbox_items(program);
CREATE INDEX inbox_items_at ON inbox_items(at, id);
CREATE TABLE verb_failures (
  program TEXT NOT NULL, kind TEXT NOT NULL, verb TEXT NOT NULL, first INTEGER NOT NULL,
  refusals INTEGER NOT NULL, PRIMARY KEY (program, kind, verb)
) STRICT;
CREATE TABLE policies (
  id INTEGER PRIMARY KEY, digest TEXT NOT NULL UNIQUE, body TEXT NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE TABLE kill_switch (
  id INTEGER PRIMARY KEY CHECK (id = 1), thrown INTEGER NOT NULL, approval TEXT NOT NULL,
  at INTEGER NOT NULL
) STRICT;
`, `
ALTER TABLE sessions ADD COLUMN root TEXT;
CREATE TABLE inbox_notices (
  item TEXT PRIMARY KEY REFERENCES inbox_items(id) ON DELETE CASCADE, tried INTEGER NOT NULL,
  at INTEGER
) STRICT;
`, `
ALTER TABLE sessions ADD COLUMN scope TEXT;
ALTER TABLE sessions ADD COLUMN backend TEXT;
ALTER TABLE sessions ADD COLUMN state_dir TEXT;
ALTER TABLE sessions ADD COLUMN death TEXT;
ALTER TABLE sessions ADD COLUMN name TEXT;
ALTER TABLE sessions ADD COLUMN inbox TEXT;
ALTER TABLE sessions ADD COLUMN registered INTEGER;
ALTER TABLE sessions ADD COLUMN completed INTEGER;
CREATE TABLE processes (
  id INTEGER PRIMARY KEY, session TEXT, program TEXT, kind TEXT NOT NULL, name TEXT NOT NULL DEFAULT '',
  root TEXT NOT NULL, pid INTEGER NOT NULL CHECK (pid > 1), start TEXT NOT NULL, pgid INTEGER NOT NULL CHECK (pgid > 1),
  state TEXT NOT NULL DEFAULT 'running' CHECK (state IN ('running','ended','stuck')),
  at INTEGER NOT NULL, seen INTEGER NOT NULL, UNIQUE (pid, start)
) STRICT;
CREATE INDEX processes_session ON processes(session);
CREATE INDEX processes_program ON processes(program, state);
DROP TABLE leases;
CREATE TABLE leases (
  name TEXT PRIMARY KEY, token TEXT NOT NULL, holder TEXT NOT NULL, pid INTEGER CHECK (pid > 1), start TEXT,
  taken INTEGER NOT NULL
) STRICT;
ALTER TABLE events ADD COLUMN subject TEXT;
ALTER TABLE events ADD COLUMN version TEXT;
ALTER TABLE events ADD COLUMN seq INTEGER;
ALTER TABLE events ADD COLUMN class TEXT;
ALTER TABLE events ADD COLUMN woke INTEGER;
CREATE INDEX events_session ON events(session, at);
CREATE INDEX events_waiting ON events(session, at) WHERE subject IS NOT NULL AND woke IS NULL;
CREATE TABLE event_subjects (
  kind TEXT NOT NULL, subject TEXT NOT NULL, version TEXT NOT NULL, seq INTEGER NOT NULL, at INTEGER NOT NULL,
  PRIMARY KEY (kind, subject)
) STRICT;
CREATE TABLE event_requests (
  event INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE, request TEXT NOT NULL, PRIMARY KEY (event, request)
) STRICT;
CREATE TABLE event_drops (
  id INTEGER PRIMARY KEY, reason TEXT NOT NULL, class TEXT NOT NULL, kind TEXT NOT NULL, subject TEXT NOT NULL,
  version TEXT NOT NULL, seq INTEGER NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE INDEX event_drops_at ON event_drops(at);
CREATE TABLE event_wakes (session TEXT PRIMARY KEY, at INTEGER NOT NULL) STRICT;
CREATE TABLE work_products (
  kind TEXT NOT NULL CHECK (kind IN ('follow-up','request')), id TEXT NOT NULL, program TEXT, text TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','closed')), evidence TEXT, at INTEGER NOT NULL,
  PRIMARY KEY (kind, id), CHECK (state='open' OR evidence IS NOT NULL)
) STRICT;
CREATE TABLE exports_due (name TEXT PRIMARY KEY, at INTEGER NOT NULL DEFAULT 0) STRICT;
CREATE TRIGGER rules_added AFTER INSERT ON rules BEGIN
  INSERT INTO exports_due (name) SELECT 'rules' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='rules'); END;
CREATE TRIGGER rules_changed AFTER UPDATE ON rules BEGIN
  INSERT INTO exports_due (name) SELECT 'rules' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='rules'); END;
CREATE TRIGGER rules_removed AFTER DELETE ON rules BEGIN
  INSERT INTO exports_due (name) SELECT 'rules' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='rules'); END;
CREATE TRIGGER approvals_added AFTER INSERT ON approvals BEGIN
  INSERT INTO exports_due (name) SELECT 'approvals' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='approvals'); END;
CREATE TRIGGER approvals_changed AFTER UPDATE ON approvals BEGIN
  INSERT INTO exports_due (name) SELECT 'approvals' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='approvals'); END;
CREATE TRIGGER approvals_removed AFTER DELETE ON approvals BEGIN
  INSERT INTO exports_due (name) SELECT 'approvals' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='approvals'); END;
CREATE TRIGGER capabilities_added AFTER INSERT ON capabilities BEGIN
  INSERT INTO exports_due (name) SELECT 'capabilities' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='capabilities'); END;
CREATE TRIGGER capabilities_changed AFTER UPDATE ON capabilities BEGIN
  INSERT INTO exports_due (name) SELECT 'capabilities' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='capabilities'); END;
CREATE TRIGGER capabilities_removed AFTER DELETE ON capabilities BEGIN
  INSERT INTO exports_due (name) SELECT 'capabilities' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name='capabilities'); END;
CREATE TRIGGER work_products_added AFTER INSERT ON work_products BEGIN
  INSERT INTO exports_due (name) SELECT new.kind||'s' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name=new.kind||'s'); END;
CREATE TRIGGER work_products_changed AFTER UPDATE ON work_products BEGIN
  INSERT INTO exports_due (name) SELECT new.kind||'s' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name=new.kind||'s'); END;
CREATE TRIGGER work_products_removed AFTER DELETE ON work_products BEGIN
  INSERT INTO exports_due (name) SELECT old.kind||'s' WHERE NOT EXISTS (SELECT 1 FROM exports_due WHERE name=old.kind||'s'); END;
INSERT OR IGNORE INTO exports_due (name) SELECT 'rules' WHERE EXISTS (SELECT 1 FROM rules);
INSERT OR IGNORE INTO exports_due (name) SELECT 'approvals' WHERE EXISTS (SELECT 1 FROM approvals);
INSERT OR IGNORE INTO exports_due (name) SELECT 'capabilities' WHERE EXISTS (SELECT 1 FROM capabilities);
CREATE TABLE registry_exports_due (session TEXT PRIMARY KEY) STRICT;
CREATE TABLE passes (name TEXT PRIMARY KEY, at INTEGER NOT NULL) STRICT;
CREATE TABLE collection_candidates (
  session TEXT PRIMARY KEY, reason TEXT NOT NULL, intervals INTEGER NOT NULL, first INTEGER NOT NULL
) STRICT;
CREATE TABLE collections (
  id INTEGER PRIMARY KEY, session TEXT NOT NULL, outcome TEXT NOT NULL CHECK (outcome IN ('collected','left','would-collect')),
  reason TEXT NOT NULL, at INTEGER NOT NULL
) STRICT;
CREATE INDEX collections_at ON collections(at);
`, `
ALTER TABLE live_switches ADD COLUMN judging TEXT;
ALTER TABLE live_switches ADD COLUMN on_window INTEGER;
ALTER TABLE shadow_windows ADD COLUMN version TEXT;
ALTER TABLE shadow_windows ADD COLUMN judging TEXT;
ALTER TABLE shadow_windows ADD COLUMN host TEXT;
ALTER TABLE shadow_windows ADD COLUMN drawn INTEGER;
ALTER TABLE shadow_windows ADD COLUMN reviewed INTEGER;
ALTER TABLE shadow_windows ADD COLUMN reviewer TEXT;
UPDATE shadow_windows SET version=(SELECT version FROM live_switches s WHERE s.slice=shadow_windows.slice)
  WHERE ended IS NULL AND EXISTS (SELECT 1 FROM live_switches s WHERE s.slice=shadow_windows.slice AND s.at<=shadow_windows.opened);
CREATE TABLE shadow_counts (
  window INTEGER NOT NULL REFERENCES shadow_windows(id), session_type TEXT NOT NULL, what TEXT NOT NULL,
  seen INTEGER NOT NULL, PRIMARY KEY (window, session_type, what)
) STRICT;
CREATE TABLE shadow_calls (
  id TEXT PRIMARY KEY, window INTEGER NOT NULL REFERENCES shadow_windows(id), mark TEXT NOT NULL,
  session_type TEXT NOT NULL, session TEXT NOT NULL, tool_use TEXT NOT NULL, text TEXT, at INTEGER NOT NULL,
  drawn INTEGER NOT NULL DEFAULT 0 CHECK (drawn IN (0,1)), verdict TEXT, reader TEXT, shown INTEGER,
  ruling TEXT, ruled_by TEXT
) STRICT;
CREATE INDEX shadow_calls_window ON shadow_calls(window, drawn);
CREATE TABLE shadow_turns (
  window INTEGER NOT NULL REFERENCES shadow_windows(id), session TEXT NOT NULL, PRIMARY KEY (window, session)
) STRICT;
CREATE TABLE sandbox_proofs (
  host TEXT NOT NULL, slice TEXT NOT NULL, version TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY (host, slice, version)
) STRICT;
`, `
CREATE TABLE asks (
  id TEXT PRIMARY KEY, session TEXT NOT NULL, question TEXT NOT NULL, body TEXT NOT NULL, text_sha TEXT NOT NULL,
  shape TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','answered','withdrawn')),
  origin TEXT NOT NULL CHECK (origin IN ('asked','prompt','shown')),
  prompt TEXT, position INTEGER, act TEXT, target TEXT, commit_sha TEXT, sends_sha TEXT, yes TEXT, scope TEXT, expires INTEGER, at INTEGER NOT NULL,
  CHECK (scope IS NULL OR expires IS NOT NULL)
) STRICT;
CREATE INDEX asks_open ON asks(shape) WHERE state='open' AND origin<>'shown';
CREATE INDEX asks_prompt ON asks(prompt) WHERE prompt IS NOT NULL;
CREATE TABLE asks_shown (
  session TEXT NOT NULL, tool_use TEXT NOT NULL, text_sha TEXT NOT NULL, ask TEXT NOT NULL REFERENCES asks(id),
  at INTEGER NOT NULL, PRIMARY KEY (session, tool_use, text_sha)
) STRICT;
CREATE TABLE answers (
  id TEXT PRIMARY KEY, ask TEXT NOT NULL UNIQUE, session TEXT NOT NULL, given_in TEXT NOT NULL, words TEXT NOT NULL,
  text_sha TEXT NOT NULL, delivered INTEGER, at INTEGER NOT NULL
) STRICT;
CREATE INDEX answers_pending ON answers(session) WHERE delivered IS NULL;
ALTER TABLE approvals ADD COLUMN ask TEXT;
ALTER TABLE decisions ADD COLUMN call TEXT;
CREATE INDEX decisions_call ON decisions(call) WHERE call IS NOT NULL;
`, `
ALTER TABLE registry_exports_due ADD COLUMN line INTEGER;
ALTER TABLE registry_exports_due ADD COLUMN written INTEGER NOT NULL DEFAULT 0 CHECK (written IN (0,1));
`}

// prunable are the tables retention may trim. Work products and approval
// records are never among them.
var prunable = map[string]bool{"events": true, "prompts": true, "decisions": true, "inbox_items": true,
	"event_drops": true, "collections": true}
