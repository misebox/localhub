-- issues again, with the type 'appearance': only how it looks changes, not what it does.
-- Foreign keys are off while this runs, so dropping a table deletes no rows.
CREATE TABLE issues_new (
  item_id INTEGER PRIMARY KEY REFERENCES items (id) ON DELETE CASCADE,
  state TEXT NOT NULL CHECK (state IN ('open', 'closed')),
  -- Set while it is blocked, which only an open issue can be.
  blocked_reason TEXT,
  slug TEXT NOT NULL,
  closed_at TEXT,
  issue_type TEXT CHECK (issue_type IN (
    'bug', 'feature', 'refactor', 'docs', 'design', 'test', 'chore', 'research', 'appearance'
  )),
  -- The larger issue that an issue is part of; NULL for none.
  parent_id INTEGER REFERENCES issues (item_id),
  CHECK (blocked_reason IS NULL OR state = 'open'),
  CHECK ((state = 'closed') = (closed_at IS NOT NULL))
) STRICT;
INSERT INTO issues_new (item_id, state, blocked_reason, slug, closed_at, issue_type, parent_id)
SELECT item_id, state, blocked_reason, slug, closed_at, issue_type, parent_id
FROM issues;
DROP TABLE issues;
ALTER TABLE issues_new RENAME TO issues;
CREATE INDEX issues_parent_id ON issues (parent_id);
