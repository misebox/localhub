# lh guide

lh keeps issues, reviews and notes for one git repository in `.localhub/`,
for you and Claude Code. Nothing it writes is committed, and it never
merges, pushes or deletes branches.

Each section below is one task. Show a single one with `lh guide <topic>`.
For every option of a command, see `lh <command> --help`. Project commands
work from any subdirectory of the repository.

## setup: start using lh in a repository

At the repository root, switch to the branch new work should start from
(usually main), then:

    lh init --dry-run     # see every file init would write
    lh init

init refuses to run outside the root of a git repository, on a detached
HEAD, or where `.localhub/` already exists (here or in a parent directory).
It does not commit, create branches, or change `.gitignore` or `CLAUDE.md`.

It creates `.localhub/`, Claude Code hooks and slash commands (`/lh-issue`,
`/lh-review`, `/lh-status`, `/lh-work`), and a `## localhub` section in
`CLAUDE.local.md` that tells Claude to use lh. Start a new Claude Code
session to pick them up.

The hooks run `lh` from your PATH. If lh is not found there, the hook that
checks Bash commands denies every command Claude runs, so install lh before
you start Claude Code in the repository.

After upgrading lh, refresh those files with `lh update`. Files you edited
are kept, and the new version is written next to them as `.lh-new`; compare
the two and merge by hand.

## plan: write down the work as issues

    lh issue create "Add login page" --body "Email and password form"
    lh issue create "Add logout" --depends 1

Creating an issue does not touch your branches. Issues are numbered from 1
(shown as #001); commands accept `1` or `001`.

`--depends 1` means the issue waits for #001: `lh issue list` shows
"(waits for #001)" until #001 is closed, and `lh issue start` refuses it
until then. Dependencies can only be given when the issue is created.

To write issues in an editor, put each in a Markdown file whose first line
is `# Title` and the rest is the body, then:

    lh issue create --file docs/login.md --depends 1
    lh issue import docs/issues/*.md     # one issue per file, in this order

import reads every file first; if one has no `# Title` line, it creates
none. It takes no `--depends`.

The branch name is made from the title's ASCII letters and digits. A title
without any, such as one in Japanese, gives `feature/issue-001-untitled`;
add a few English words to the title if you want a readable branch name.

There is no command to edit or delete an issue. Add details with
`lh issue comment`, and close an issue you will not do.

See what is there with `lh issue list` (open issues), `--all` or
`--blocked`, and `lh issue show <id>`.

## work: work on an issue

    lh issue start 1

This creates the branch `feature/issue-001-add-login-page` from the base
branch (see `settings`) and switches to it. It stops if tracked files have
uncommitted changes; commit or stash them first. Untracked files stay where
they are and come along. Running it again later switches back to the same
branch. Only open issues can be started.

While working:

    lh issue comment 1 "Form done, validation next"
    lh issue block 1 "Waiting for the API spec"     # set aside
    lh issue unblock 1                              # back to open

Blocked issues are not shown by `lh issue list`; use `--blocked`. When
Claude Code finishes a reply on an issue branch, the Stop hook adds the list
of files it changed with its Edit and Write tools to that issue.

When the work is done and reviewed:

    lh issue close 1

close only marks the issue closed. Merging the branch into the base branch
and deleting it are up to you. Issues that depend on it can now be started.

To let Claude pick issues and work through them, use `/lh-work` in Claude
Code.

## review: review the changes

On the issue branch:

    lh review start --issue 1

This saves the diff from where the branch left its base to the working tree:
commits and uncommitted changes to tracked files. New files are not in it;
review start lists them, and `git add` puts them in the next review.
Without `--issue`, the diff is against `base_branch`.

Then record findings, under any perspective name you like (letters, digits,
`-`, `_`; `summary` is reserved), and a verdict:

    lh review add 1 security "Password is logged in debug mode"
    lh review verdict 1 request-changes     # or approve

approve finishes the review. After request-changes the review stays open
for more findings; once the fixes are in, run `lh review start` again for a
fresh diff. A verdict does not close the issue.

`lh review show 1` shows the findings, `lh review diff 1` the saved diff,
`lh review list` all reviews. `/lh-review` in Claude Code reviews the
changes from several perspectives and records the result.

## parallel: several agents at once

Run each agent in its own git worktree inside the repository directory.
lh finds `.localhub/` by looking upward from the current directory, so a
worktree elsewhere gets "not a localhub project".

All worktrees share `.localhub/`: issue numbers and reviews are common, and
two agents cannot get the same id. `lh issue start` and `lh review start`
use the branch and the changes of the worktree they run in. A branch can be
checked out in only one worktree, so two agents cannot start the same
issue. Use `--depends` so no agent starts an issue before the work it needs
is closed.

## settings: change settings

    lh config get
    lh config set base_branch develop

`base_branch` is where `lh issue start` creates new branches; `lh init`
sets it to the branch you were on. `lh issue start <id> --from <branch>`
overrides it once. Setting it to "" uses main, or master if there is no
main. Branches already started keep the base they were created from.

Use `lh config set` rather than editing `.localhub/config`.
`lh config --help` lists every key.

## remember: keep what you learned

    lh memory add "Run zig fmt before committing" --context zig
    lh memory search zig

search matches any part of a pattern or its context, ignoring case.
`lh memory list` shows patterns, `lh memory forget <id>` deletes one.
Claude records and searches patterns as told by `CLAUDE.local.md`.

## safety: commands Claude may not run

A hook checks every Bash command Claude runs and denies destructive ones:
`git reset --hard`, `git rebase`, `git push --force`, `git branch -D`,
`git commit --amend`, `git clean -f`, commands that discard changes such as
`git checkout .` or `git restore`, `rm -r`, `sudo`, and piping into a
shell. The README lists them all.

Instead of `rm -r`, Claude uses `lh safe-rm <path>`. It deletes only
inside the current directory or /tmp, and never `.git`, `.localhub`, the
current directory or one of its parents.

These rules stop accidents, not someone determined to get around them. You
can still run any of these commands yourself.

## data: where things are kept

Everything is in `.localhub/` at the repository root:

    issues/open/ blocked/ closed/   one Markdown file per issue
    reviews/active/ done/           one directory per review, with diff.patch
    memory/patterns.jsonl           remembered patterns
    config                          settings (see `settings`)

It is excluded from git, so it stays on this machine and in this clone. To
keep it, back up the directory. A new clone starts empty.

## remove: stop using lh

    lh uninstall --dry-run
    lh uninstall              # keeps .localhub/ (issues, reviews, memory)
    lh uninstall --purge      # deletes .localhub/ too

Hooks, slash commands and the `CLAUDE.local.md` section are removed, unless
you edited them; edited ones are kept. Your other Claude Code settings are
kept.
