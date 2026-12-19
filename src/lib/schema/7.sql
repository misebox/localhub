-- The state of an item is open or closed. A blocked issue and a draft proposal
-- are open, a merged proposal is closed; these marks are columns of their own.
-- Foreign keys are off while this runs, so dropping a table deletes no rows.
CREATE TABLE issues_new (
  item_id INTEGER PRIMARY KEY REFERENCES items (id) ON DELETE CASCADE,
  state TEXT NOT NULL CHECK (state IN ('open', 'closed')),
  -- Set while it is blocked, which only an open issue can be.
  blocked_reason TEXT,
  slug TEXT NOT NULL,
  closed_at TEXT,
  issue_type TEXT CHECK (issue_type IN (
    'bug', 'feature', 'refactor', 'docs', 'design', 'test', 'chore', 'research'
  )),
  CHECK (blocked_reason IS NULL OR state = 'open'),
  CHECK ((state = 'closed') = (closed_at IS NOT NULL))
) STRICT;
INSERT INTO issues_new (item_id, state, blocked_reason, slug, closed_at, issue_type)
SELECT item_id, CASE status WHEN 'closed' THEN 'closed' ELSE 'open' END, blocked_reason, slug, closed_at, issue_type
FROM issues;
DROP TABLE issues;
ALTER TABLE issues_new RENAME TO issues;

CREATE TABLE proposals_new (
  item_id INTEGER PRIMARY KEY REFERENCES items (id) ON DELETE CASCADE,
  state TEXT NOT NULL CHECK (state IN ('open', 'closed')),
  is_draft INTEGER NOT NULL DEFAULT 0 CHECK (is_draft IN (0, 1)),
  branch TEXT,
  base_branch TEXT NOT NULL,
  base_commit TEXT,
  head_commit TEXT,
  -- Set when it was merged.
  merge_commit TEXT,
  finished_at TEXT,
  CHECK (is_draft = 0 OR state = 'open'),
  CHECK (merge_commit IS NULL OR state = 'closed'),
  CHECK ((state = 'closed') = (finished_at IS NOT NULL)),
  CHECK (state = 'closed' OR is_draft = 1 OR branch IS NOT NULL)
) STRICT;
INSERT INTO proposals_new (item_id, state, is_draft, branch, base_branch, base_commit, head_commit, merge_commit, finished_at)
SELECT item_id, CASE WHEN state IN ('merged', 'closed') THEN 'closed' ELSE 'open' END, state = 'draft',
  branch, base_branch, base_commit, head_commit, merge_commit, finished_at
FROM proposals;
DROP TABLE proposals;
ALTER TABLE proposals_new RENAME TO proposals;
CREATE UNIQUE INDEX proposals_open_branch ON proposals (branch) WHERE state = 'open';
