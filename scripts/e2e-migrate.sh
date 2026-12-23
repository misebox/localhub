# lh update on issues and reviews kept in files. Sourced by e2e.sh.
# shellcheck shell=bash disable=SC2154

# old_review <active|done> <id> <info lines> <verdict>
old_review() {
    local dir=.localhub/reviews/$1/$2
    mkdir -p "$dir"
    printf -- '---\n%screated: 2026-01-02\n---\n' "$3" >"$dir/info"
    printf -- '---\ndate: 2026-01-02\nverdict: %s\n---\n' "$4" >"$dir/summary.md"
    printf 'diff of %s\n' "$2" >"$dir/diff.patch"
}

# old_finding <review dir> <perspective> <place> <text>
old_finding() {
    printf -- '---\nperspective: %s\ndate: 2026-01-02\n---\n\n# %s Review\n\n## Findings\n\n### %s\n\n%s\n' \
        "$2" "$2" "$3" "$4" >".localhub/reviews/$1/$2.md"
}

# ── migration ─────────────────────────────────────────────────────────
new_repo old
ok "$lh" init
git switch -qc feature/issue-001-login
printf 'one\ntwo\n' >login.txt && git add login.txt && git commit -qm "Add the form"
first=$(git rev-parse HEAD)
echo three >>login.txt && git commit -qam "Add a line"
second=$(git rev-parse HEAD)
git switch -q main
git merge -q --no-ff -m "Merge review#2" feature/issue-001-login
merged=$(git rev-parse HEAD)

mkdir -p .localhub/issues/open .localhub/issues/blocked .localhub/issues/closed .localhub/issues/log
cat >.localhub/issues/closed/001-login.md <<'EOF'
---
id: 001
title: Add login
status: closed
created: 2026-01-01
depends:
branch: feature/issue-001-login
base: main
---

# Add login

## Description

A form

### Notes
more text

### 2026-01-02 10:00:00

Half done

### auto

Edited 1 file:
- login.txt
EOF
cat >.localhub/issues/blocked/003-mail.md <<'EOF'
---
id: 003
title: Mail
status: blocked
created: 2026-01-01
depends: 001, 002
branch:
base:
---

# Mail

## Description

(describe the issue here)
EOF
printf '2026-01-01T10:00:00\tcreated\t\n2026-01-01T11:00:00\tblocked\tNo server yet\n' >.localhub/issues/log/003.log
printf 'next_issue_id = 6\nnext_review_id = 4\n' >>.localhub/config
info=$'issue: 001\nbranch: feature/issue-001-login\nbase: main\n'
old_review active 001 "${info}head: $first"$'\n' request-changes
old_review done 002 "${info}head: $second"$'\n'"merged: $merged"$'\n' approve
old_review done 003 $'issue: 003\n' approve
old_finding active/001 security login.txt:2 "Check this"
old_finding active/001 human "(general)" "Why a form?"
old_finding done/003 style login.txt:1 "Old finding"
printf '### security.1 2026-01-02 12:00:00\n\nChecked\n' >.localhub/reviews/active/001/replies
printf 'security.1\t2026-01-03\t002\n' >.localhub/reviews/active/001/resolved
cp -R .localhub "$work/old-files"

ng "$lh" issue list
has "run \`lh update\` first"
ok "$lh" update --dry-run
has "2 issues, 3 reviews as 2 proposals"
diff -r .localhub "$work/old-files" >"$out" 2>&1 || fail "update --dry-run changed .localhub"
[ -z "$(git for-each-ref refs/lh)" ] || fail "update --dry-run kept commits"

# Two files with one number: nothing changes.
cp .localhub/issues/closed/001-login.md .localhub/issues/open/001-again.md
ng "$lh" update
has "two files have the issue number 1"
absent .localhub/lh.db
exists .localhub/issues/open/001-again.md
mv .localhub/issues/open/001-again.md "$work/"

# An empty lh.db is not a database with other data.
: >.localhub/lh.db
ok "$lh" update
has "2 issues, 3 reviews as 2 proposals"
absent .localhub/issues
absent .localhub/reviews
absent .localhub/lh.db.new
exists .localhub/backup/issues/closed/001-login.md
exists .localhub/backup/reviews/done/002/info
if grep -q next_ .localhub/config; then fail "the old numbers are still in the config"; fi

ok "$lh" issue show 1
has "closed issue, by e2e"
has "more text"
has "Half done"
has "Edited files: 1"
has "Branch: feature/issue-001-login (from main)"
ok "$lh" issue show 3
has "Blocked: No server yet"
has "Depends on: #1 Add login (closed)"
lacks "describe the issue here"
ok "$lh" pr show 6
has "closed (merged) proposal, by claude-code"
has "Issue: #1 Add login (closed)"
has "claude-code [security] login.txt:2 (resolved)"
has "Checked"
has "e2e [human]"
has "requested changes at ${first:0:7}"
has "approved at ${second:0:7}"
has "Attachment: review-1.patch"
has "Attachment: review-2.patch"
ok "$lh" pr show 7
has "closed proposal"
has "\`login.txt:1\`"
has "Verdict: approve"
[ "$(git for-each-ref refs/lh/6 | wc -l | tr -d ' ')" = 2 ] || fail "the commits of the reviews were not kept"
ok "$lh" issue create "Next"
has "Created issue #8: Next"
ok "$lh" update
lacks "lh.db"

# An update that stopped before it moved the files goes on.
cp -R .localhub/backup/issues .localhub/issues
ok "$lh" update
absent .localhub/issues
exists .localhub/backup/issues-2/closed/001-login.md

# Files with other data than the database stay.
mkdir -p .localhub/issues/open
printf -- '---\nid: 001\ntitle: Other\nstatus: open\ncreated: 2026-01-05\n---\n\n# Other\n' >.localhub/issues/open/001-other.md
ng "$lh" update
has "nothing was changed"
exists .localhub/issues/open/001-other.md
ng "$lh" issue show 1
mv .localhub/issues "$work/other-issues"
ok "$lh" issue show 1
has "Add login"
clean

# ── a database before triggers ────────────────────────────────────────
# Version 5, written by sqlite3 from the schema files: Proposal Check and
# After Merge become triggers.
if command -v sqlite3 >/dev/null; then
    new_repo old-triggers
    ok "$lh" init
    git branch feature/old
    [ ! -e .localhub/lh.db ] || mv .localhub/lh.db "$work/discarded.db"
    for version in 1 2 3 4 5; do cat "$root/src/lib/schema/$version.sql"; done | sqlite3 .localhub/lh.db
    sqlite3 .localhub/lh.db <<'EOF'
PRAGMA user_version = 5;
INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES ('proposal', 'Old', 'human', 'user', '', '');
INSERT INTO proposals (item_id, state, branch, base_branch) VALUES (1, 'open', 'feature/old', 'main');
INSERT INTO commands (name, line, created_at, updated_at) VALUES ('test', 'true', '', ''), ('lint', 'true', '', ''), ('build', 'true', '', '');
INSERT INTO proposal_check_commands (position, command_id) VALUES (0, 1), (1, 2);
UPDATE proposal_check_settings SET is_required = 1;
INSERT INTO after_merge_commands (position, command_id) VALUES (0, 3);
INSERT INTO jobs (origin, proposal_id, branch, commit_hash, worktree, state, author_kind, author, created_at, finished_at)
  VALUES ('proposal_check', 1, 'feature/old', 'c1', 'w', 'failed', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:01:00Z');
INSERT INTO runs (job_id, position, command_id, name, line, state, exit_code, started_at, finished_at)
  VALUES (1, 0, 1, 'test', 'true', 'failed', 1, '2026-01-01T00:00:00Z', '2026-01-01T00:01:00Z');
EOF
    ok "$lh" trigger list
    has "proposal-check  on proposal: test, lint (required)"
    has "after-merge     on merged: build"
    ok "$lh" run list
    has "trigger proposal-check of #1 at c1"
    ok "$lh" pr show 1
    has "Trigger proposal-check on proposal (required): failed at c1"
    ok "$lh" command show test
    has "command:   true"
    lacks "about:"
    ok sqlite3 .localhub/lh.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
    [ "$(cat "$out")" = ok ] || fail "the upgraded database is not sound"
    ok sqlite3 .localhub/lh.db "PRAGMA user_version"
    has "13"
    clean
else
    echo "skipped the upgrade of a database before triggers: no sqlite3"
fi

# ── a database before marks ───────────────────────────────────────────
# Version 6, where draft, merged and blocked were states: a draft becomes open
# with the draft mark, a merged proposal closed with its merge commit, and a
# blocked issue open with its reason.
if command -v sqlite3 >/dev/null; then
    new_repo old-states
    ok "$lh" init
    git branch feature/old
    [ ! -e .localhub/lh.db ] || mv .localhub/lh.db "$work/discarded-states.db"
    for version in 1 2 3 4 5 6; do cat "$root/src/lib/schema/$version.sql"; done | sqlite3 .localhub/lh.db
    sqlite3 .localhub/lh.db <<'EOF'
PRAGMA user_version = 6;
INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
  ('issue', 'Waits', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
  ('proposal', 'Idea', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
  ('proposal', 'Done', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
  ('proposal', 'Dropped', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
INSERT INTO issues (item_id, status, blocked_reason, slug) VALUES (1, 'blocked', 'No server yet', 'waits');
INSERT INTO issue_branches (issue_id, branch, base_branch, created_at) VALUES (1, 'feature/old', 'main', '2026-01-01T00:00:00Z');
INSERT INTO proposals (item_id, state, branch, base_branch, merge_commit, finished_at) VALUES
  (2, 'draft', 'feature/old', 'main', NULL, NULL),
  (3, 'merged', 'feature/old', 'main', 'abc123', '2026-01-02T00:00:00Z'),
  (4, 'closed', 'feature/old', 'main', NULL, '2026-01-02T00:00:00Z');
INSERT INTO proposal_issues (proposal_id, issue_id) VALUES (2, 1), (3, 1);
INSERT INTO events (item_id, kind, detail, author_kind, author, created_at) VALUES
  (4, 'closed', 'draft', 'human', 'user', '2026-01-02T00:00:00Z');
EOF
    ok "$lh" status
    has "Issues: 1 open (1 blocked), 0 closed"
    has "Proposals: 1 open (1 draft), 2 closed (1 merged)"
    ok "$lh" issue list
    has "open (blocked: No server yet) Waits"
    ok "$lh" pr list --state all
    has "open (draft)    Idea"
    has "closed (merged) Done"
    has "closed          Dropped"
    ok "$lh" issue show 1
    has "Branch: feature/old (from main)"
    has "Proposals: #2 Idea (open (draft))"
    ok "$lh" pr show 3 --json
    has '"mergeCommit":"abc123"'
    has '"isMerged":true'
    ng "$lh" pr reopen 4
    has "feature/old already has #2"
    ok "$lh" pr close 2
    ok "$lh" pr reopen 4
    ok "$lh" pr show 4
    has "open (draft) proposal"
    ok sqlite3 .localhub/lh.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
    [ "$(cat "$out")" = ok ] || fail "the upgraded database is not sound"
    ok sqlite3 .localhub/lh.db "PRAGMA user_version"
    has "13"
    clean
else
    echo "skipped the upgrade of a database before marks: no sqlite3"
fi

# ── a database before parents ─────────────────────────────────────────
# Version 10: issues have no parent yet, and the events stay.
if command -v sqlite3 >/dev/null; then
    new_repo old-parents
    ok "$lh" init
    [ ! -e .localhub/lh.db ] || mv .localhub/lh.db "$work/discarded-parents.db"
    for version in 1 2 3 4 5 6 7 8 9 10; do cat "$root/src/lib/schema/$version.sql"; done | sqlite3 .localhub/lh.db
    sqlite3 .localhub/lh.db <<'EOF'
PRAGMA user_version = 10;
INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
  ('issue', 'Big', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
  ('issue', 'Part', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
INSERT INTO issues (item_id, state, slug, issue_type) VALUES (1, 'open', 'big', 'bug'), (2, 'open', 'part', NULL);
INSERT INTO events (item_id, kind, detail, author_kind, author, created_at) VALUES
  (1, 'typed', 'bug', 'human', 'user', '2026-01-01T00:00:00Z');
EOF
    ok "$lh" issue show 1
    has "user set the type: bug"
    lacks "Parent:"
    ok "$lh" issue edit 2 --parent 1
    has "#2 is under #1"
    ok "$lh" issue show 1
    has "Sub-issue: #2 Part (open)"
    ok sqlite3 .localhub/lh.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
    [ "$(cat "$out")" = ok ] || fail "the upgraded database is not sound"
    ok sqlite3 .localhub/lh.db "PRAGMA user_version"
    has "13"
    clean
else
    echo "skipped the upgrade of a database before parents: no sqlite3"
fi

# ── a database before appearance ──────────────────────────────────────
# Version 11: the issues are made again with the type appearance, and keep
# their types and parents.
if command -v sqlite3 >/dev/null; then
    new_repo old-appearance
    ok "$lh" init
    [ ! -e .localhub/lh.db ] || mv .localhub/lh.db "$work/discarded-appearance.db"
    for version in 1 2 3 4 5 6 7 8 9 10 11; do cat "$root/src/lib/schema/$version.sql"; done | sqlite3 .localhub/lh.db
    sqlite3 .localhub/lh.db <<'EOF'
PRAGMA user_version = 11;
INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
  ('issue', 'Big', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
  ('issue', 'Part', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
INSERT INTO issues (item_id, state, slug, issue_type, parent_id) VALUES (1, 'open', 'big', 'bug', NULL), (2, 'open', 'part', 'feature', 1);
EOF
    ok "$lh" issue show 1
    has "Type: bug"
    has "Sub-issue: #2 Part (open)"
    ok "$lh" issue show 2
    has "Type: feature"
    ok "$lh" issue edit 2 --type appearance
    ok "$lh" issue show 2
    has "Type: appearance"
    ok sqlite3 .localhub/lh.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
    [ "$(cat "$out")" = ok ] || fail "the upgraded database is not sound"
    ok sqlite3 .localhub/lh.db "PRAGMA user_version"
    has "13"
    ok sqlite3 .localhub/lh.db "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'issues'"
    has "issues_parent_id"
    clean
else
    echo "skipped the upgrade of a database before appearance: no sqlite3"
fi

# ── a database before base_changed ────────────────────────────────────
# Version 12: the events are made again with base_changed, and are kept.
if command -v sqlite3 >/dev/null; then
    new_repo old-base-changed
    ok "$lh" init
    [ ! -e .localhub/lh.db ] || mv .localhub/lh.db "$work/discarded-base-changed.db"
    for version in 1 2 3 4 5 6 7 8 9 10 11 12; do cat "$root/src/lib/schema/$version.sql"; done | sqlite3 .localhub/lh.db
    sqlite3 .localhub/lh.db <<'EOF'
PRAGMA user_version = 12;
INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
  ('issue', 'Old', 'human', 'user', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
INSERT INTO issues (item_id, state, slug) VALUES (1, 'open', 'old');
INSERT INTO events (item_id, kind, detail, author_kind, author, created_at) VALUES
  (1, 'typed', 'bug', 'human', 'user', '2026-01-01T00:00:00Z');
EOF
    ok "$lh" issue show 1
    has "user set the type: bug"
    ok sqlite3 .localhub/lh.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
    [ "$(cat "$out")" = ok ] || fail "the upgraded database is not sound"
    ok sqlite3 .localhub/lh.db "PRAGMA user_version"
    has "13"
    ok sqlite3 .localhub/lh.db "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'events'"
    has "events_item_id"
    has "events_comment_id"
    clean
else
    echo "skipped the upgrade of a database before base_changed: no sqlite3"
fi
cd "$p1" || exit 1
