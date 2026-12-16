CREATE TABLE items (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL CHECK (kind IN ('issue', 'proposal')),
  title TEXT NOT NULL CHECK (title <> ''),
  body TEXT NOT NULL DEFAULT '',
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  next_comment_number INTEGER NOT NULL DEFAULT 1,
  is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;
CREATE INDEX items_kind_updated_at ON items (kind, updated_at);

CREATE TABLE issues (
  item_id INTEGER PRIMARY KEY REFERENCES items (id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('open', 'blocked', 'closed')),
  blocked_reason TEXT,
  slug TEXT NOT NULL,
  closed_at TEXT,
  CHECK ((status = 'blocked') = (blocked_reason IS NOT NULL)),
  CHECK ((status = 'closed') = (closed_at IS NOT NULL))
) STRICT;

CREATE TABLE issue_branches (
  id INTEGER PRIMARY KEY,
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  branch TEXT NOT NULL UNIQUE,
  base_branch TEXT NOT NULL,
  created_at TEXT NOT NULL
) STRICT;
CREATE INDEX issue_branches_issue_id ON issue_branches (issue_id);

CREATE TABLE issue_dependencies (
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  depends_on_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE RESTRICT,
  PRIMARY KEY (issue_id, depends_on_id),
  CHECK (issue_id <> depends_on_id)
) STRICT;
CREATE INDEX issue_dependencies_depends_on_id ON issue_dependencies (depends_on_id);

CREATE TABLE edited_files (
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  path TEXT NOT NULL,
  edit_count INTEGER NOT NULL,
  last_edited_at TEXT NOT NULL,
  PRIMARY KEY (issue_id, path)
) STRICT;

CREATE TABLE proposals (
  item_id INTEGER PRIMARY KEY REFERENCES items (id) ON DELETE CASCADE,
  state TEXT NOT NULL CHECK (state IN ('draft', 'open', 'merged', 'closed')),
  branch TEXT,
  base_branch TEXT NOT NULL,
  base_commit TEXT,
  head_commit TEXT,
  merge_commit TEXT,
  finished_at TEXT,
  CHECK (state IN ('draft', 'closed') OR branch IS NOT NULL),
  CHECK ((state = 'merged') = (merge_commit IS NOT NULL)),
  CHECK ((state IN ('merged', 'closed')) = (finished_at IS NOT NULL))
) STRICT;
CREATE UNIQUE INDEX proposals_active_branch ON proposals (branch) WHERE state IN ('draft', 'open');

CREATE TABLE proposal_issues (
  proposal_id INTEGER NOT NULL REFERENCES proposals (item_id) ON DELETE CASCADE,
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  PRIMARY KEY (proposal_id, issue_id)
) STRICT;
CREATE INDEX proposal_issues_issue_id ON proposal_issues (issue_id);

CREATE TABLE comments (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  parent_id INTEGER REFERENCES comments (id) ON DELETE NO ACTION,
  category TEXT,
  body TEXT NOT NULL CHECK (body <> ''),
  commit_hash TEXT,
  path TEXT,
  line INTEGER CHECK (line > 0),
  is_resolved INTEGER NOT NULL DEFAULT 0 CHECK (is_resolved IN (0, 1)),
  is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL,
  UNIQUE (item_id, number),
  CHECK (line IS NULL OR path IS NOT NULL),
  CHECK (path IS NULL OR commit_hash IS NOT NULL),
  CHECK (parent_id IS NULL OR (is_resolved = 0 AND path IS NULL AND category IS NULL))
) STRICT;
CREATE INDEX comments_parent_id ON comments (parent_id);

CREATE TABLE revisions (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  title TEXT,
  body TEXT NOT NULL,
  replaced_at TEXT NOT NULL,
  CHECK ((comment_id IS NULL) = (title IS NOT NULL))
) STRICT;
CREATE INDEX revisions_item_id ON revisions (item_id);
CREATE INDEX revisions_comment_id ON revisions (comment_id);

CREATE TABLE events (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN (
    'approved', 'changes_requested', 'resolved', 'unresolved',
    'blocked', 'unblocked', 'closed', 'reopened', 'readied', 'drafted',
    'merged', 'branch_started', 'branch_deleted', 'deleted',
    'asked', 'ask_cancelled', 'seen'
  )),
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  commit_hash TEXT,
  detail TEXT,
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL,
  CHECK (kind = 'deleted' OR (kind IN ('resolved', 'unresolved')) = (comment_id IS NOT NULL)),
  CHECK (kind NOT IN ('approved', 'changes_requested') OR commit_hash IS NOT NULL)
) STRICT;
CREATE INDEX events_item_id ON events (item_id);
CREATE INDEX events_comment_id ON events (comment_id);

CREATE TABLE visits (
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  agent TEXT NOT NULL,
  visited_at TEXT NOT NULL,
  PRIMARY KEY (item_id, agent)
) STRICT;

CREATE TABLE reactions (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('ok', 'not_sure', 'explain', 'what', 'done')),
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL
) STRICT;
CREATE UNIQUE INDEX reactions_item ON reactions (item_id, author_kind, author) WHERE comment_id IS NULL;
CREATE UNIQUE INDEX reactions_comment ON reactions (comment_id, author_kind, author) WHERE comment_id IS NOT NULL;
CREATE INDEX reactions_item_id ON reactions (item_id);

CREATE TABLE files (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sha256 TEXT NOT NULL UNIQUE,
  size INTEGER NOT NULL
) STRICT;

-- The content of a file in parts of 1 MB (the last may be shorter), numbered from 0.
CREATE TABLE file_parts (
  file_id INTEGER NOT NULL REFERENCES files (id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY (file_id, number)
) STRICT;

CREATE TABLE attachments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  file_id INTEGER NOT NULL REFERENCES files (id) ON DELETE RESTRICT,
  name TEXT NOT NULL,
  media_type TEXT NOT NULL,
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL
) STRICT;
CREATE INDEX attachments_item_id ON attachments (item_id);
CREATE INDEX attachments_file_id ON attachments (file_id);

CREATE TABLE legacy_reviews (
  review_id INTEGER PRIMARY KEY,
  proposal_id INTEGER NOT NULL REFERENCES proposals (item_id) ON DELETE CASCADE
) STRICT;
CREATE INDEX legacy_reviews_proposal_id ON legacy_reviews (proposal_id);
