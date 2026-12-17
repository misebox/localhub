CREATE TABLE commands (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (name <> ''),
  line TEXT NOT NULL CHECK (line <> ''),
  -- From the root of the worktree; '' is the root.
  dir TEXT NOT NULL DEFAULT '',
  is_shortcut INTEGER NOT NULL DEFAULT 0 CHECK (is_shortcut IN (0, 1)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;

-- From the root of the repository, read in order.
CREATE TABLE command_env_files (
  command_id INTEGER NOT NULL REFERENCES commands (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  path TEXT NOT NULL CHECK (path <> ''),
  PRIMARY KEY (command_id, position)
) STRICT;

CREATE TABLE command_env_vars (
  command_id INTEGER NOT NULL REFERENCES commands (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  name TEXT NOT NULL CHECK (name <> ''),
  value TEXT NOT NULL,
  PRIMARY KEY (command_id, position)
) STRICT;

CREATE TABLE proposal_check_commands (
  position INTEGER PRIMARY KEY,
  command_id INTEGER NOT NULL UNIQUE REFERENCES commands (id) ON DELETE RESTRICT
) STRICT;

CREATE TABLE proposal_check_settings (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  is_required INTEGER NOT NULL CHECK (is_required IN (0, 1))
) STRICT;
INSERT INTO proposal_check_settings (id, is_required) VALUES (1, 0);

CREATE TABLE after_merge_commands (
  position INTEGER PRIMARY KEY,
  command_id INTEGER NOT NULL UNIQUE REFERENCES commands (id) ON DELETE RESTRICT
) STRICT;

-- One start of commands, run in order by one process.
CREATE TABLE jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  origin TEXT NOT NULL CHECK (origin IN ('cli', 'shortcut', 'branch', 'proposal_check', 'after_merge')),
  -- The command of a job that runs one.
  command_id INTEGER REFERENCES commands (id) ON DELETE CASCADE,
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
  CHECK ((origin IN ('proposal_check', 'after_merge')) = (proposal_id IS NOT NULL))
) STRICT;
CREATE INDEX jobs_proposal_id ON jobs (proposal_id);
CREATE INDEX jobs_command_id ON jobs (command_id);
CREATE INDEX jobs_state ON jobs (state);

CREATE TABLE runs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_id INTEGER NOT NULL REFERENCES jobs (id) ON DELETE CASCADE,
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
CREATE INDEX runs_command_id ON runs (command_id);
