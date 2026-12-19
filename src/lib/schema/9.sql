-- revisions again, with who replaced the text: a human may edit what an agent
-- wrote. Until now only the author edited, so the old rows get the author.
CREATE TABLE revisions_new (
  id INTEGER PRIMARY KEY,
  item_id INTEGER NOT NULL REFERENCES items (id) ON DELETE CASCADE,
  comment_id INTEGER REFERENCES comments (id) ON DELETE CASCADE,
  title TEXT,
  body TEXT NOT NULL,
  replaced_by_kind TEXT NOT NULL CHECK (replaced_by_kind IN ('human', 'agent')),
  replaced_by TEXT NOT NULL,
  replaced_at TEXT NOT NULL,
  CHECK ((comment_id IS NULL) = (title IS NOT NULL))
) STRICT;
INSERT INTO revisions_new (id, item_id, comment_id, title, body, replaced_by_kind, replaced_by, replaced_at)
SELECT r.id, r.item_id, r.comment_id, r.title, r.body,
  coalesce(c.author_kind, i.author_kind), coalesce(c.author, i.author), r.replaced_at
FROM revisions r JOIN items i ON i.id = r.item_id LEFT JOIN comments c ON c.id = r.comment_id;
DROP TABLE revisions;
ALTER TABLE revisions_new RENAME TO revisions;
CREATE INDEX revisions_item_id ON revisions (item_id);
CREATE INDEX revisions_comment_id ON revisions (comment_id);
