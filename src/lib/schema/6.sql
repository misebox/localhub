-- Triggers: commands that run in order when an event of a proposal matches the
-- patterns of its branch and of the changed files.
CREATE TABLE triggers (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (name <> ''),
  -- A proposal is merged only when it succeeded at the newest commit; only a
  -- trigger on proposal can be.
  is_required INTEGER NOT NULL DEFAULT 0 CHECK (is_required IN (0, 1)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;

-- The events a trigger runs on: one or more.
CREATE TABLE trigger_events (
  trigger_id INTEGER NOT NULL REFERENCES triggers (id) ON DELETE CASCADE,
  event TEXT NOT NULL CHECK (event IN ('proposal', 'approved', 'merged', 'closed')),
  PRIMARY KEY (trigger_id, event)
) STRICT;
CREATE INDEX trigger_events_event ON trigger_events (event);

-- One line each; read in order, the last that matches decides.
CREATE TABLE trigger_patterns (
  trigger_id INTEGER NOT NULL REFERENCES triggers (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('branch', 'path')),
  position INTEGER NOT NULL,
  pattern TEXT NOT NULL CHECK (pattern <> ''),
  PRIMARY KEY (trigger_id, kind, position)
) STRICT;

CREATE TABLE trigger_commands (
  trigger_id INTEGER NOT NULL REFERENCES triggers (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  command_id INTEGER NOT NULL REFERENCES commands (id) ON DELETE RESTRICT,
  PRIMARY KEY (trigger_id, position),
  UNIQUE (trigger_id, command_id)
) STRICT;
CREATE INDEX trigger_commands_command_id ON trigger_commands (command_id);

-- The head of each local branch when lh serve last looked.
CREATE TABLE branch_heads (
  name TEXT PRIMARY KEY,
  commit_hash TEXT NOT NULL
) STRICT;

-- Proposal Check and After Merge become triggers, unless they have no commands.
INSERT INTO triggers (name, is_required, created_at, updated_at)
SELECT 'proposal-check', (SELECT is_required FROM proposal_check_settings WHERE id = 1),
  strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
WHERE EXISTS (SELECT 1 FROM proposal_check_commands);
INSERT INTO trigger_events (trigger_id, event) SELECT id, 'proposal' FROM triggers WHERE name = 'proposal-check';
INSERT INTO trigger_commands (trigger_id, position, command_id)
SELECT (SELECT id FROM triggers WHERE name = 'proposal-check'), position, command_id FROM proposal_check_commands;
INSERT INTO triggers (name, created_at, updated_at)
SELECT 'after-merge', strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
WHERE EXISTS (SELECT 1 FROM after_merge_commands);
INSERT INTO trigger_events (trigger_id, event) SELECT id, 'merged' FROM triggers WHERE name = 'after-merge';
INSERT INTO trigger_commands (trigger_id, position, command_id)
SELECT (SELECT id FROM triggers WHERE name = 'after-merge'), position, command_id FROM after_merge_commands;

-- jobs again, with the trigger and the event of a job of a trigger, and runs
-- again to point to it: dropping a table that runs point to would delete them.
CREATE TABLE jobs_new (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  origin TEXT NOT NULL CHECK (origin IN ('cli', 'shortcut', 'branch', 'trigger')),
  -- The command of a job that runs one.
  command_id INTEGER REFERENCES commands (id) ON DELETE CASCADE,
  -- The trigger of a job of one; null once it is deleted.
  trigger_id INTEGER REFERENCES triggers (id) ON DELETE SET NULL,
  -- The name of the trigger when it started, and the event it ran on.
  trigger_name TEXT,
  event TEXT CHECK (event IN ('proposal', 'approved', 'merged', 'closed')),
  proposal_id INTEGER REFERENCES items (id) ON DELETE CASCADE,
  branch TEXT,
  -- What a worktree of lh checks out; null when it runs in a worktree as it is.
  commit_hash TEXT,
  -- The directory it runs in.
  worktree TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('waiting', 'running', 'succeeded', 'failed', 'cancelled', 'interrupted')),
  -- Why it stopped before its commands, such as a worktree that could not be made.
  note TEXT,
  -- The process that runs it.
  pid INTEGER,
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL,
  finished_at TEXT,
  CHECK ((origin = 'trigger') = (event IS NOT NULL)),
  CHECK ((origin = 'trigger') = (trigger_name IS NOT NULL)),
  CHECK ((event IS NOT NULL) = (proposal_id IS NOT NULL))
) STRICT;
INSERT INTO jobs_new (id, origin, command_id, trigger_id, trigger_name, event, proposal_id, branch, commit_hash, worktree,
  state, note, pid, author_kind, author, created_at, finished_at)
SELECT j.id,
  CASE WHEN j.origin IN ('proposal_check', 'after_merge') THEN 'trigger' ELSE j.origin END,
  j.command_id,
  CASE j.origin
    WHEN 'proposal_check' THEN (SELECT id FROM triggers WHERE name = 'proposal-check')
    WHEN 'after_merge' THEN (SELECT id FROM triggers WHERE name = 'after-merge')
  END,
  CASE j.origin WHEN 'proposal_check' THEN 'proposal-check' WHEN 'after_merge' THEN 'after-merge' END,
  CASE j.origin WHEN 'proposal_check' THEN 'proposal' WHEN 'after_merge' THEN 'merged' END,
  j.proposal_id,
  CASE WHEN j.origin = 'after_merge' THEN coalesce((SELECT branch FROM proposals WHERE item_id = j.proposal_id), j.branch) ELSE j.branch END,
  j.commit_hash, j.worktree, j.state, j.note, j.pid, j.author_kind, j.author, j.created_at, j.finished_at
FROM jobs j;
CREATE TABLE runs_new (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_id INTEGER NOT NULL REFERENCES jobs_new (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  command_id INTEGER REFERENCES commands (id) ON DELETE SET NULL,
  -- The name and the line when it ran.
  name TEXT NOT NULL,
  line TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('running', 'succeeded', 'failed', 'cancelled', 'interrupted')),
  exit_code INTEGER,
  -- The process of the command; it leads its process group unless it runs in a terminal.
  pid INTEGER,
  started_at TEXT NOT NULL,
  finished_at TEXT,
  UNIQUE (job_id, position)
) STRICT;
INSERT INTO runs_new SELECT * FROM runs;
DROP TABLE runs;
DROP TABLE jobs;
ALTER TABLE jobs_new RENAME TO jobs;
ALTER TABLE runs_new RENAME TO runs;
CREATE INDEX runs_command_id ON runs (command_id);
CREATE INDEX jobs_proposal_id ON jobs (proposal_id);
CREATE INDEX jobs_command_id ON jobs (command_id);
CREATE INDEX jobs_trigger_id ON jobs (trigger_id);
CREATE INDEX jobs_state ON jobs (state);

-- The commands a job of a trigger runs, in order, as the trigger had them.
CREATE TABLE job_commands (
  job_id INTEGER NOT NULL REFERENCES jobs (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  command_id INTEGER NOT NULL REFERENCES commands (id) ON DELETE CASCADE,
  PRIMARY KEY (job_id, position)
) STRICT;
CREATE INDEX job_commands_command_id ON job_commands (command_id);
INSERT INTO job_commands (job_id, position, command_id)
SELECT j.id, t.position, t.command_id FROM jobs j JOIN proposal_check_commands t
WHERE j.event = 'proposal' AND j.state IN ('waiting', 'running');
INSERT INTO job_commands (job_id, position, command_id)
SELECT j.id, t.position, t.command_id FROM jobs j JOIN after_merge_commands t
WHERE j.event = 'merged' AND j.state IN ('waiting', 'running');

DROP TABLE proposal_check_commands;
DROP TABLE proposal_check_settings;
DROP TABLE after_merge_commands;
