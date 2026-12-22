-- The larger issue that an issue is part of; NULL for none.
ALTER TABLE issues ADD COLUMN parent_id INTEGER REFERENCES issues (item_id);
CREATE INDEX issues_parent_id ON issues (parent_id);
-- The URL of the pull request that a proposal was published as.
ALTER TABLE proposals ADD COLUMN published_url TEXT;
-- events again, with 'published': the proposal was published as a pull request.
CREATE TABLE events_new (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN (
    'approved', 'changes_requested', 'verdict_withdrawn', 'resolved', 'unresolved',
    'blocked', 'unblocked', 'closed', 'reopened', 'readied', 'drafted',
    'merged', 'published', 'branch_started', 'branch_deleted', 'deleted',
    'asked', 'ask_cancelled', 'seen', 'typed', 'labeled', 'unlabeled'
  )),
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  commit_hash TEXT,
  detail TEXT,
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL,
  CHECK (kind = 'deleted' OR (kind IN ('resolved', 'unresolved')) = (comment_id IS NOT NULL)),
  CHECK (kind NOT IN ('approved', 'changes_requested', 'verdict_withdrawn') OR commit_hash IS NOT NULL),
  CHECK (kind NOT IN ('labeled', 'unlabeled') OR detail IS NOT NULL)
) STRICT;
INSERT INTO events_new SELECT * FROM events;
DROP TABLE events;
ALTER TABLE events_new RENAME TO events;
CREATE INDEX events_item_id ON events (item_id);
CREATE INDEX events_comment_id ON events (comment_id);
