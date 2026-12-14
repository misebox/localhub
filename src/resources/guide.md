# lh guide

lh keeps issues, reviews and notes for one git repository in `.localhub/`,
for you and Claude Code. Nothing it writes is committed.

Each section below is one task. Show a single one with `lh guide <topic>`.
For every option of a command, see `lh <command> --help`.

## setup: start using lh in a repository

Switch to the branch new work should start from (usually main), then:

    lh init --dry-run     # see every file init would write
    lh init

This creates `.localhub/`, Claude Code hooks and slash commands
(`/lh-issue`, `/lh-review`, `/lh-status`, `/lh-work`), and a `## localhub`
section in `CLAUDE.local.md` that tells Claude to use lh. Claude Code picks
them up in its next session.

After upgrading lh, refresh those files with `lh update`. Files you edited
are kept, and the new version is written next to them as `.lh-new`.

## plan: write down the work as issues

    lh issue create "Add login page" --body "Email and password form"
    lh issue create "Add logout" --depends 1

Creating an issue does not touch your branches. `--depends 1` means the
issue waits for #001: `lh issue list` shows "(waits for #001)" until #001
is closed, and `lh issue start` refuses it until then.

To write issues in an editor, put each in a Markdown file whose first line
is `# Title` and the rest is the body, then:

    lh issue create --file docs/login.md
    lh issue import docs/issues/*.md     # one issue per file

See what is there with `lh issue list` (open), `--all` or `--blocked`, and
`lh issue show <id>`.

## work: work on an issue

    lh issue start 1

This creates the branch `feature/issue-001-add-login-page` from the base
branch and switches to it. Commit or stash your changes first; lh will not
switch with uncommitted changes to tracked files. Running it again later
switches back to the same branch.

While working:

    lh issue comment 1 "Form done, validation next"
    lh issue block 1 "Waiting for the API spec"     # set aside
    lh issue unblock 1

When the work is done and reviewed:

    lh issue close 1

To let Claude pick issues and work through them, use `/lh-work` in Claude
Code.

## review: review the changes

On the issue branch:

    lh review start --issue 1

This saves the diff since the branch left its base, and lists new files
that are not in it yet (`git add` them to include them). Then record
findings, one perspective at a time, and a verdict:

    lh review add 1 security "Password is logged in debug mode"
    lh review verdict 1 request-changes     # or approve

`lh review show 1` shows the findings, `lh review diff 1` the saved diff,
`lh review list` all reviews. `/lh-review` in Claude Code runs a review
for you.

## parallel: several agents at once

Run each agent in its own git worktree inside the repository. lh shares
`.localhub/` across them, so issue numbers and reviews are common, while
`lh issue start` and `lh review start` use the branch and the changes of
the worktree they run in. Use `--depends` so no agent starts an issue
before the work it needs is closed.

## settings: change settings

    lh config get
    lh config set base_branch develop

`base_branch` is where `lh issue start` creates new branches;
`lh issue start <id> --from <branch>` overrides it once. Use
`lh config set` rather than editing `.localhub/config`.

## remember: keep what you learned

    lh memory add "Run zig fmt before committing" --context zig
    lh memory search zig

Claude records and searches these patterns as told by `CLAUDE.local.md`.

## remove: stop using lh

    lh uninstall --dry-run
    lh uninstall              # keeps .localhub/ (issues, reviews, memory)
    lh uninstall --purge      # deletes .localhub/ too

Files you edited are kept.
