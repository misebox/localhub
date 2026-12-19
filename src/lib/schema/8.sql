-- What the command is for, in a line; '' for none.
ALTER TABLE commands ADD COLUMN description TEXT NOT NULL DEFAULT '';
