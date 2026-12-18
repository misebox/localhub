-- Labels: names the user gives to group issues, with one of 16 colors.
CREATE TABLE labels (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (name <> ''),
  color TEXT NOT NULL CHECK (color IN (
    'red', 'orange', 'amber', 'yellow', 'lime', 'green', 'emerald', 'teal',
    'cyan', 'sky', 'blue', 'indigo', 'violet', 'purple', 'magenta', 'rose'
  )),
  created_at TEXT NOT NULL
) STRICT;

CREATE TABLE issue_labels (
  id INTEGER PRIMARY KEY,
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  label_id INTEGER NOT NULL REFERENCES labels (id) ON DELETE CASCADE,
  UNIQUE (issue_id, label_id)
) STRICT;
CREATE INDEX issue_labels_label_id ON issue_labels (label_id);

-- events again, with 'labeled' and 'unlabeled': a label (detail) was added to an
-- issue or taken off it.
CREATE TABLE events_new (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN (
    'approved', 'changes_requested', 'resolved', 'unresolved',
    'blocked', 'unblocked', 'closed', 'reopened', 'readied', 'drafted',
    'merged', 'branch_started', 'branch_deleted', 'deleted',
    'asked', 'ask_cancelled', 'seen', 'typed', 'labeled', 'unlabeled'
  )),
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  commit_hash TEXT,
  detail TEXT,
  author_kind TEXT NOT NULL CHECK (author_kind IN ('human', 'agent')),
  author TEXT NOT NULL,
  created_at TEXT NOT NULL,
  CHECK (kind = 'deleted' OR (kind IN ('resolved', 'unresolved')) = (comment_id IS NOT NULL)),
  CHECK (kind NOT IN ('approved', 'changes_requested') OR commit_hash IS NOT NULL),
  CHECK (kind NOT IN ('labeled', 'unlabeled') OR detail IS NOT NULL)
) STRICT;
INSERT INTO events_new SELECT * FROM events;
DROP TABLE events;
ALTER TABLE events_new RENAME TO events;
CREATE INDEX events_item_id ON events (item_id);
CREATE INDEX events_comment_id ON events (comment_id);
