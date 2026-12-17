-- Each pair is one row, with the smaller id first.
CREATE TABLE issue_relations (
  issue_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  related_id INTEGER NOT NULL REFERENCES issues (item_id) ON DELETE CASCADE,
  PRIMARY KEY (issue_id, related_id),
  CHECK (issue_id < related_id)
) STRICT;
CREATE INDEX issue_relations_related_id ON issue_relations (related_id);
