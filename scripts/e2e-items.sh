# Issues, proposals and attachments. Sourced by e2e.sh in the repository p1.
# shellcheck shell=bash disable=SC2154

# ── issues ────────────────────────────────────────────────────────────
# Changes are by a person unless a test says otherwise.
unset CLAUDECODE LH_AGENT
p1=$PWD
as_agent() { env LH_AGENT=helper "$@"; }

ok "$lh" issue create "Add login page" --body "Login form"
has "Created issue #1: Add login page"
[ "$(git branch --show-current)" = "main" ] || fail "issue create must not switch branches"
exists .localhub/lh.db
ok "$lh" issue start 1
has "Created branch feature/issue-1-add-login-page from main"
[ "$(git branch --show-current)" = "feature/issue-1-add-login-page" ] || fail "not on the issue branch"
printf 'one\ntwo\nthree\n' >login.txt && git add login.txt && git commit -qm "Add the form"

# --file: "# Title" then the body; the path is relative to where lh runs.
mkdir -p docs && printf '\n# Second\n\nFrom a file\n' >docs/second.md
cd docs || exit 1
ok "$lh" issue create --file second.md --depends 1
cd .. || exit 1
has "Created issue #2: Second"
ok "$lh" issue show 2
has "open issue, by e2e"
has "Depends on: #1 Add login page (open)"
has "From a file"
ok "$lh" issue list
has "Second  (waits for #1)"
ng "$lh" issue start 2
has "waits for #1"
ng "$lh" issue create "Bad" --depends 99
has "there is no #99"
ng "$lh" issue create --file docs/second.md "title too"
ng "$lh" issue create $'two\nlines'
ng "$lh" issue create "Bad" --slug "Bad Slug"

# The type: set when it is made, changed by anyone, cleared with "".
ng "$lh" issue create "Bad" --type task
has "there is no issue type task (types: bug, feature, refactor, docs, design, test, chore, research, appearance)"
ok "$lh" issue show 2
has "Type: none"
ok as_agent "$lh" issue edit 2 --type research
ok "$lh" issue show 2
has "Type: research"
has "helper set the type: research"
ok "$lh" issue list --type research
has "Second  [research]  (waits for #1)"
lacks "Add login page"
ok "$lh" issue list --type none
has "Add login page"
lacks "Second"
ok "$lh" issue list --json --type research
has '"issueType":"research"'
lacks '"id":1,'
ng "$lh" comment edit 1.1 --type bug
ok "$lh" issue edit 2 --type ""
ok "$lh" issue show 2
has "Type: none"
has "e2e cleared the type"

# Labels: made on first use, matched in any case, filtered with all of them.
ok "$lh" issue edit 2 --add-label " UI " --add-label "設計 メモ"
has "Labeled #2: UI, 設計 メモ"
ok "$lh" issue edit 1 --add-label ui
has "Labeled #1: UI"
ok "$lh" issue list --label UI --label "設計 メモ"
has "Second  {UI, 設計 メモ}"
lacks "Add login page"
ok "$lh" issue list --json --label ui
has '"labels":[{"name":"UI","color":"red"}]'
ok "$lh" issue show 2
has "Labels: UI, 設計 メモ"
has "e2e added the label: 設計 メモ"
ng "$lh" issue edit 2 --add-label "12345678901234567"
has "16 characters at most"
ok "$lh" label color ui blue
has "UI is blue now"
ng "$lh" label color ui pink
has "there is no color pink"
ok "$lh" label rename "設計 メモ" design
ok "$lh" label list
has "design  teal  1 issue"
has "UI  blue  2 issues"
ok "$lh" issue edit 2 --remove-label design
has "Unlabeled #2: design"
ok "$lh" label delete design
ng "$lh" issue edit 2 --remove-label design
has "there is no label design"
new_repo labels
ok "$lh" init
ok "$lh" issue create "Labeled" --label ui --label new
has "labels: ui, new"
ok "$lh" label list
has "ui  red  1 issue"
has "new  teal  1 issue"
ok "$lh" label list --json
has_json '"name":"ui","color":"red","issueCount":1}'
cd "$p1" || exit 1

# A parent: one per issue, set from either side; adding a sub-issue moves it.
new_repo parents
ok "$lh" init
ok "$lh" issue create "Big"
ok "$lh" issue create "Part" --parent 1
has "parent: #1"
printf '# Other part\nparent: #1\n' >other.md
ok "$lh" issue create --file other.md
has "parent: #1"
ng "$lh" issue create "Bad" --parent 99
has "there is no #99"
ng "$lh" issue create "Bad" --parent x
ok "$lh" issue create "Small"
ok "$lh" issue close 2
ok "$lh" issue show 1
has "Sub-issues: 1/2 closed"
has "Sub-issue: #2 Part (closed)"
ok "$lh" issue show 1 --json
has_json '"subIssues":[{"id":2,"title":"Part","state":"closed","mark":null},'
ok "$lh" issue show 2
has "Parent: #1 Big (open)"
ok "$lh" issue list
has "Other part  (under #1)"
ng "$lh" issue edit 1 --parent 3
has "#3 is already under #1, directly or through other issues"
ng "$lh" issue edit 1 --parent 1
has "#1 cannot be under itself"
# One transaction: #1 does not stay under #4.
ng "$lh" issue edit 4 --add-sub-issue 1,4
has "#4 cannot be under itself"
ok "$lh" issue show 1
lacks "Parent:"
ng "$lh" issue delete 1
has "#1 has sub-issues: #2, #3"
ok "$lh" issue edit 4 --add-sub-issue 3
has "Moved #3 from under #1 to under #4"
ok "$lh" issue edit 4 --add-sub-issue 3
has "No change: #3 is under #4 already"
ok "$lh" issue edit 1 --remove-sub-issue 2,3
has "#2 is no longer under #1"
has "No change: #3 is not under #1"
ok "$lh" issue edit 3 --parent ""
has "#3 is no longer under #4"
ok "$lh" issue edit 3 --parent ""
has "No change: #3 has no parent"
ok "$lh" issue delete 1
ng "$lh" issue edit 3 --parent 1
has "#1 is deleted"
ng "$lh" comment edit 3.1 --parent 4
has "a comment has no dependencies, related issues, parent, sub-issues or labels"
cd "$p1" || exit 1

# Import creates all files or none; a file may depend on the ones before it.
printf 'no heading\n' >docs/bad.md
printf '# 一つ目\nslug: first-one\n\nBody 1\n' >docs/a.md
printf '# Second import\ndepends: 3\n\nBody 2\n' >docs/b.md
printf '# Too early\ndepends: 99\n' >docs/c.md
ng "$lh" issue import docs/a.md docs/bad.md
has "nothing was created"
ng "$lh" issue import docs/a.md docs/c.md
ok "$lh" issue import --dry-run docs/a.md docs/b.md
has "#3  一つ目"
has "branch: feature/issue-3-first-one"
ng "$lh" issue show 3
ok "$lh" issue import docs/a.md docs/b.md
has "Created issue #4: Second import"
mv docs "$work/"

ng "$lh" issue edit 3 --add-depends 4
has "already depends on"
ng "$lh" issue edit 3 --add-depends 3
ng "$lh" issue edit 3 --add-depends ""
ok "$lh" issue edit 4 --remove-depends 3
has "#4 no longer depends on #3"
ok "$lh" issue edit 4 --remove-depends 3
has "No change: #4 does not depend on #3"
ok "$lh" issue edit 4 --add-depends 3
has "#4 depends on #3"
ng "$lh" issue delete 3
has "#4 depends on #3"

# #4 waits for #3, so it is blocked with it, without a mark of its own.
ok "$lh" issue block 3 "no key"
ok "$lh" issue list
has "open (blocked: no key) "
has "open (blocked: #3 is blocked) Second import"
ok "$lh" issue show 4
has "open (blocked) issue"
has "Blocked: #3 is blocked"
ok "$lh" status
has "(2 blocked)"
ng "$lh" issue unblock 4
has "#4 waits for #3, which is blocked"
ok "$lh" issue unblock 3
ok "$lh" issue show 4
lacks "blocked"

ng "$lh" issue edit 3 --add-related 3
ng "$lh" issue edit 3 --add-related
ok "$lh" issue edit 3 --add-related 1,2
has "Linked #3 and #2"
ok "$lh" issue show 1
has "Related: #3 "
ok "$lh" issue edit 1 --remove-related 3
ok "$lh" issue edit 3 --remove-related 1,2
has "No change: #3 and #1 are not linked"
has "Unlinked #3 and #2"
ok "$lh" issue show 3
lacks "Related"

echo dirty >>a.txt
ng "$lh" issue start 3
has "commit or stash"
git checkout -q -- a.txt
ng "$lh" issue start 3 --from nope
has "does not exist"
ok "$lh" issue show 3
lacks "Branch:"

ok "$lh" issue block 2 "waiting"
ok "$lh" issue list
has "open (blocked: waiting) Second"
ok "$lh" issue list --state closed
lacks "Second"
ng "$lh" issue list --state blocked
has "--state must be one of open, closed, all"
ng "$lh" issue reopen 2
has "lh issue unblock"
ok "$lh" issue unblock 2
ng "$lh" issue unblock 2
ok "$lh" issue close 2
ng "$lh" issue close 2
ok "$lh" issue reopen 2
ng "$lh" issue show 99

# An agent does not edit what a person wrote; the text before stays in the history.
ng as_agent "$lh" issue edit 1 --title "Other"
has "only e2e can edit it"
ok "$lh" issue edit 1 --title "Login page" --body "The form"
ok "$lh" issue history 1
has "Add login page"
has "Login form"
ok "$lh" issue history 1 --json
has_json '{"revisions":[{"title":"Add login page","body":"Login form","replacedBy":'
ok as_agent "$lh" comment add 1 "progress"
has "Added #1.1"
# The older form still works.
ok "$lh" reply 1.1 "thanks"
ng "$lh" comment reply 1.1
has "usage: lh comment reply <id>.<n> <text>"
ok "$lh" comment react 1.1 not-sure
ng "$lh" comment react 1.1 nice
ok "$lh" issue show 1
has "#1.1 helper"
has "(e2e: Not sure)"
has "#1.2 e2e"
ok "$lh" comment react 1.1 ok --remove
has "No change: you have no such reaction on #1.1"
ok "$lh" comment react 1.1 not-sure --remove
has "Removed your reaction from #1.1"
# A person edits what an agent wrote, but only the author deletes it.
ok "$lh" comment edit 1.1 --body "progress, fixed"
ok "$lh" issue history 1.1
has "changed by e2e"
ng "$lh" comment delete 1.1
has "only helper can change it"
ng as_agent "$lh" comment edit 1.2 --body "x"
ok "$lh" comment edit 1.2 --body "thank you"
# comment edit and comment delete take a comment, not an issue.
ng "$lh" comment delete 1
ng "$lh" comment edit 1 --body "x"
ok "$lh" comment delete 1.2
ng "$lh" comment edit 1.2 --body "again"
has "is deleted"
ok "$lh" issue history 1.2
has "thank you"

# Project commands work from a subdirectory.
mkdir -p sub/dir && cd sub/dir || exit 1
ok "$lh" issue show 1
has "Login page"
cd ../.. || exit 1
absent sub/dir/.localhub

# flush records the files edited on the issue's branch.
echo "$PWD/login.txt" >.localhub/tmp/edited-files.txt
echo "$PWD/login.txt" >>.localhub/tmp/edited-files.txt
printf '{"hook_event_name":"Stop","cwd":"%s"}' "$PWD" | "$lh" hook flush || fail "flush failed"
[ ! -s .localhub/tmp/edited-files.txt ] || fail "flush left the edited files"
ok "$lh" issue show 1
has "Edited files: 1"

# ── proposals ─────────────────────────────────────────────────────────
ok as_agent "$lh" pr create --body "Adds the form"
has "Created proposal #5: Login page"
has "feature/issue-1-add-login-page into main"
ok "$lh" pr edit 5 --body "Adds the login form"
ng env LH_AGENT=other "$lh" pr edit 5 --body "x"
has "only helper or a human can edit it"
ng "$lh" pr edit 5 --add-label ui
has "#5 is not an issue"
ng "$lh" pr delete 5
ng "$lh" pr create
has "already has #5"
ok "$lh" issue show 1
has "Proposals: #5 Login page (open)"
# lh issue and lh pr take only their own kind; the older lh show takes both.
ng "$lh" pr show 1
has "#1 is an issue: use \`lh issue show 1\`"
ng "$lh" issue close 5
has "#5 is a proposal: use \`lh pr close 5\`"
ok "$lh" show 1
has "Login page"
ok "$lh" show 5
has "Adds the login form"
ok "$lh" pr diff 5
has "+two"

ok "$lh" comment add 5 "Why two?" --at login.txt:2 --category style
# Short for comment add.
ok "$lh" comment 5 "Keep three" --at login.txt:3
ng "$lh" comment add 5 "x" --at login.txt:4
has "has 3 lines"
ng "$lh" comment add 5 "x" --at nope.txt:1
ng "$lh" comment add 5 "x" --at ../../x.txt:1
has "outside the repository"
ng "$lh" comment add 1 "x" --at login.txt:1
ok "$lh" pr request-changes 5
ok "$lh" pr list
has "Login page  (changes requested, 2 unresolved)"

# Line comments follow their line; a commit that was replaced stays in the list.
first=$(git rev-parse HEAD)
printf 'zero\none\nTWO\nthree\n' >login.txt
git commit -q --amend -am "Add the form again"
ok "$lh" pr show 5
has "login.txt:2 at ${first:0:7} (outdated)"
has "login.txt:4"
has "Add the form (replaced)"
lacks "Verdict:"
ng "$lh" pr merge 5
has "not approved"
ok "$lh" comment resolve 5.1 --note "Renamed"
ok "$lh" comment unresolve 5.1
ok "$lh" comment resolve 5.1

ok "$lh" config set require_resolved true
ng "$lh" pr approve 5
has "unresolved comments: #5.2"
ok "$lh" config set require_resolved false
echo dirty >>login.txt
ok "$lh" pr approve 5
has "1 comments are unresolved"
has "uncommitted changes"
ng "$lh" pr merge 5
has "has uncommitted changes"
git checkout -q -- login.txt
echo more >more.txt && git add more.txt && git commit -qm "Add more"
ng "$lh" pr merge 5
has "not approved"
ng "$lh" pr withdraw 5
has "no verdict on its newest commit"
ok "$lh" pr approve 5
ok "$lh" pr withdraw 5
has "verdict withdrawn"
ok "$lh" pr show 5
has "withdrew the verdict"
ng "$lh" pr merge 5
has "not approved"
ok "$lh" pr approve 5
ok "$lh" pr merge 5
has "Merged #5 into main"
has "Closed #1"
has "Deleted the branch"
[ "$(git branch --show-current)" = "main" ] || fail "the merged branch is still checked out"
exists more.txt
[ "$(git log -1 --format=%s)" = "Merge proposal#5: Login page" ] || fail "unexpected merge commit"
ok "$lh" pr show 5
has "Add the form (replaced)"
has "deleted the branch"
ok "$lh" pr diff 5
has "+TWO"
ng "$lh" pr reopen 5
has "#5 is closed (merged)"

# A draft needs no branch; it is reopened as a draft.
ok "$lh" pr create --draft --title "An idea"
has "Created draft proposal #6"
ng "$lh" pr create --title "No branch"
ng "$lh" pr ready 6
has "has no branch"
ok "$lh" pr close 6
ok "$lh" pr reopen 6
ok "$lh" pr show 6
has "open (draft) proposal"
lacks "## What"
ok "$lh" pr list
has "open (draft)    An idea"
ok "$lh" pr delete 6
ng "$lh" comment add 6 "late"
has "is deleted"
ok "$lh" pr list --state all
lacks "An idea"
has "closed (merged) Login page"

# Conflicts stop a merge; update leaves them in the files of the branch's worktree.
ok "$lh" issue start 3 --worktree
has "/.localhub/worktrees/issue-3-first-one"
[ "$(git branch --show-current)" = "main" ] || fail "--worktree switched the main checkout"
clean
echo ours >a.txt && git commit -qam "Change a on main"
cd .localhub/worktrees/issue-3-first-one || exit 1
# Files in a worktree of lh may be deleted; its .git may not.
mkdir -p build && ok "$lh" hook safe-rm build
absent build
ng "$lh" hook safe-rm .git
exists .git
echo theirs >a.txt && git commit -qam "Change a"
ok "$lh" pr create
has "Created proposal #7: 一つ目"
absent .localhub
cd "$p1" || exit 1
ok "$lh" pr approve 7
ok "$lh" pr show 7
has "Conflict with main: a.txt"
ng "$lh" pr merge 7
has "run \`lh pr update 7\`"
ok "$lh" pr update 7
has "a.txt"
cd .localhub/worktrees/issue-3-first-one || exit 1
echo both >a.txt && git add a.txt && git commit -qm "Merge main"
ok "$lh" pr approve 7
# The worktree that lh made goes with the branch, also when lh runs in it.
ok "$lh" pr merge 7 --squash --keep-open
has "Deleted the branch"
cd "$p1" || exit 1
absent .localhub/worktrees/issue-3-first-one
[ "$(cat a.txt)" = both ] || fail "main does not have the merged file"
[ "$(git rev-list --parents -1 HEAD | wc -w | tr -d ' ')" = 2 ] || fail "a squash has one parent"
ok "$lh" issue show 3
has "open issue"

# A branch that another proposal merges into is kept, and so is the issue it still needs.
ok "$lh" issue start 3 --branch feature/base
echo base >base.txt && git add base.txt && git commit -qm "Add base"
ok "$lh" pr create
git switch -qc feature/top
echo top >top.txt && git add top.txt && git commit -qm "Add top"
ok "$lh" pr create --base feature/base --issue 3
has "feature/top into feature/base"
ok "$lh" pr approve 8
ok "$lh" pr merge 8
has "kept feature/base: #9 merges into it"
lacks "Closed #3"
ok "$lh" pr unlink 9 3
ok "$lh" pr unlink 9 3
has "No change: #9 and #3 are not linked"
ok "$lh" pr link 9 3 4
ok "$lh" issue show 4
has "Proposals: #9"
ok "$lh" pr draft 9
ng "$lh" pr approve 9
ok "$lh" pr ready 9
git switch -q main
git branch -m feature/top feature/renamed
ok "$lh" pr show 9
has "the branch is gone"
ok "$lh" pr close 9
# Reopening would lose the recorded commits without the branch.
git branch feature/top feature/renamed
ok "$lh" pr reopen 9
ok "$lh" pr close 9
git branch -qD feature/top
ng "$lh" pr reopen 9
has "the branch feature/top is gone: bring it back with \`git branch feature/top $(git rev-parse feature/renamed | cut -c1-10)\`"
ok "$lh" pr show 9
has "closed proposal"
has "Add top"
git branch feature/top feature/renamed
ok "$lh" pr reopen 9

# An open proposal can get another branch, and a draft its first one.
ng "$lh" pr edit 9 --branch nope
has "branch nope does not exist"
ng "$lh" pr edit 9 --branch feature/base
has "#9 merges into feature/base"
ok "$lh" pr edit 9 --branch feature/renamed
ok "$lh" pr show 9
has "Branch: feature/renamed into feature/base"
has "Add top"
ok "$lh" pr create --draft --title "Needs a branch"
ng "$lh" pr edit 10 --branch feature/renamed
has "feature/renamed already has #9"
ng "$lh" pr edit 10 --branch main
has "#10 merges into main"
ok "$lh" pr edit 10 --branch feature/top
ok "$lh" pr ready 10
ok "$lh" pr close 10
ng "$lh" pr edit 10 --branch feature/renamed
has "only an open proposal can get another branch"
ng "$lh" pr edit 10 --base feature/base
has "only an open proposal can get another base branch"

# An open proposal can merge into another branch; the verdicts before no longer count.
ok "$lh" pr approve 9
ng "$lh" pr edit 9 --base nope
has "branch nope does not exist"
ng "$lh" pr edit 9 --base feature/renamed
has "feature/renamed is the branch of #9"
ng "$lh" pr edit 9 --base feature/base
has "nothing to change"
ok "$lh" pr edit 9 --base main
ok "$lh" pr show 9
has "Branch: feature/renamed into main"
has "changed the base branch from feature/base to main"
lacks "Verdict:"
ok "$lh" pr show 9 --json
has '"kind":"base_changed"'
has '"detail":"feature/base main"'
ng "$lh" pr withdraw 9
has "#9 has no verdict on its newest commit"
ok "$lh" pr approve 9
ok "$lh" pr show 9
has "Verdict: approved"
ok "$lh" pr close 9

# An approved proposal is published with gh, once; a fake gh stands in for it.
mkdir -p "$work/gh-ok" "$work/gh-fail"
cat >"$work/gh-ok/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >"$GH_LOG"
cat >>"$GH_LOG"
echo "Creating pull request"
echo "https://github.com/example/app/pull/12"
EOF
cat >"$work/gh-fail/gh" <<'EOF'
#!/bin/sh
cat >/dev/null
echo "the branch is not pushed" >&2
exit 1
EOF
chmod +x "$work/gh-ok/gh" "$work/gh-fail/gh"
with_gh() { local dir=$1; shift; env PATH="$work/$dir:$PATH" GH_LOG="$work/gh.log" "$@"; }
pull_url=https://github.com/example/app/pull/12
git switch -qc feature/publish main
echo pub >pub.txt && git add pub.txt && git commit -qm "Add pub"
ok "$lh" pr create --title "Publish me" --body "Text for GitHub" --no-issue
has "Created proposal #11"
ng with_gh gh-ok "$lh" pr publish 11
has "#11 is not approved at its newest commit; it can be published only as a draft pull request"
ok "$lh" pr approve 11
ng with_gh gh-fail "$lh" pr publish 11
has "the branch is not pushed"
ok "$lh" pr show 11
lacks "Pull request:"
# --base names a branch of the remote, here origin, the only one.
ng with_gh gh-ok "$lh" pr publish 11 --base release
has "there is no git remote with a branch release"
git init -q --bare "$work/origin.git"
git remote add origin "$work/origin.git"
git push -q origin main main:release
ng with_gh gh-ok "$lh" pr publish 11 --base nowhere
has "nowhere is not a branch of the remote origin"
ok with_gh gh-ok "$lh" pr publish 11 --base release
has "Published #11 as $pull_url"
grep -qxF -- "pr create --base release --head feature/publish --title Publish me --body-file -" "$work/gh.log" ||
    fail "gh got other arguments"
grep -qxF "Text for GitHub" "$work/gh.log" || fail "gh did not get the body on stdin"
git remote remove origin
ok "$lh" pr show 11
has "open (published) proposal"
has "Pull request: $pull_url"
has "published it as $pull_url into release"
ok "$lh" pr list
has "Publish me  ($pull_url, approved)"
ok "$lh" pr list --json
has "\"publishedUrl\":\"$pull_url\""
ng with_gh gh-ok "$lh" pr publish 11
has "#11 is published already as $pull_url"
ng "$lh" pr merge 11
has "#11 is published as $pull_url; merge it on GitHub"
ng "$lh" pr draft 11
ok "$lh" pr close 11
git switch -q main

# lh sync records what became of the published proposals on GitHub. The fake gh
# makes pull request $GH_PULL, and answers for 21 merged, 22 closed, 23 open.
mkdir -p "$work/gh-sync"
cat >"$work/gh-sync/gh" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '%s\n' "$*" >"$GH_LOG"
case "$1 $2 $3" in
"pr create "*) echo "https://github.com/example/app/pull/$GH_PULL" ;;
"pr view "*/21) echo '{"mergeCommit":{"oid":"0123456789abcdef0123456789abcdef01234567"},"state":"MERGED"}' ;;
"pr view "*/22) echo '{"mergeCommit":null,"state":"CLOSED"}' ;;
"pr view "*/23) echo '{"mergeCommit":null,"state":"OPEN"}' ;;
*) echo "could not resolve to a PullRequest" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/gh-sync/gh"
gh_sync() { env PATH="$work/gh-sync:$PATH" GH_LOG="$work/gh.log" "$@"; }
ok gh_sync "$lh" sync
has "No published proposals are open."
ok "$lh" issue create "Synced work"
has "Created issue #12"
# publish_as <pull> <proposal id> <pr create args>... A --draft proposal is
# published as a draft pull request, which needs no approval.
publish_as() {
    local pull=$1 id=$2 draft=""
    shift 2
    case " $* " in *" --draft "*) draft=--draft ;; esac
    git switch -qc "feature/sync-$pull" main
    echo "$pull" >"sync-$pull.txt" && git add "sync-$pull.txt" && git commit -qm "Add $pull"
    ok "$lh" pr create --title "Sync $pull" "$@"
    has "proposal #$id"
    if [ -n "$draft" ]; then
        ng gh_sync env GH_PULL="$pull" "$lh" pr publish "$id"
        has "#$id is open (draft); it can be published only as a draft pull request"
    else
        ok "$lh" pr approve "$id"
    fi
    ok gh_sync env GH_PULL="$pull" "$lh" pr publish "$id" $draft
    git switch -q main
}
publish_as 21 13 --issue 12
publish_as 22 14 --no-issue
publish_as 23 15 --no-issue --draft
has "Published #15 as https://github.com/example/app/pull/23 (draft)"
grep -qxF -- "pr create --base main --head feature/sync-23 --title Sync 23 --body-file - --draft" "$work/gh.log" ||
    fail "gh did not get --draft"
publish_as 24 16 --no-issue
ng "$lh" sync
has "gh is not installed"
ng gh_sync "$lh" sync
has "#13 merged on GitHub (0123456)"
has "Closed #12"
has "#14 closed on GitHub"
has "#15 still open"
has "#16: could not resolve to a PullRequest"
has "gh failed for 1 of 4 proposals"
ok "$lh" pr show 13
has "closed (merged) proposal"
has "Merged: 0123456"
git show-ref --verify --quiet refs/heads/feature/sync-21 || fail "sync deleted the branch"
ok "$lh" issue show 12
has "closed issue"
ok "$lh" pr show 14
has "closed (published) proposal"
ok "$lh" pr show 15
has "open (draft) proposal"
has "Pull request: https://github.com/example/app/pull/23"
ok "$lh" pr close 16
ok gh_sync "$lh" sync
has "#15 still open"
lacks "#13"
ok "$lh" pr close 15

# ── link, attach ──────────────────────────────────────────────────────
git branch feature/changelog main
ok "$lh" issue link 2 feature/changelog
ng "$lh" issue link 4 feature/changelog
has "already a branch of #2"
ng "$lh" issue unlink 4 feature/changelog
has "feature/changelog is not a branch of #4"
ok "$lh" issue unlink 2 feature/changelog
ng "$lh" issue unlink 2 feature/changelog
git show-ref --verify --quiet refs/heads/feature/changelog || fail "unlink deleted the branch"
ok "$lh" issue link 4 feature/changelog
printf '# Notes\n' >"$work/notes.md"
ok "$lh" attach 2 "$work/notes.md"
has "[notes.md](/files/1/notes.md)"
ok "$lh" attach 2 "$work/notes.md"
ok "$lh" issue show 2
has "Attachment: notes.md (8 bytes) /files/1/notes.md"
ng "$lh" attach 2 "$work/nope.md"
# Only the one who attached a file deletes it, and a refusal deletes none.
ok as_agent "$lh" attach 2 "$work/notes.md"
ng "$lh" attach --delete 1 3
has "only helper can change it"
ok "$lh" issue show 2
has "/files/1/notes.md"
ok as_agent "$lh" attach --delete 3
has "Deleted notes.md from #2"
ok "$lh" attach --delete 1 2
ng "$lh" attach --delete 1
has "there is no attachment 1"
ng "$lh" attach --delete
ok "$lh" issue show 2
lacks "Attachment:"
clean

