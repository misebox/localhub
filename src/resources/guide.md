# lh guide

lh keeps issues, reviews and notes for one git repository in `.localhub/`,
for you and Claude Code.

- Nothing it writes is committed.
- It never merges, pushes or deletes branches.
- Project commands work from any subdirectory of the repository.

Each section below is one task:

- `lh guide <topic>` shows one section.
- `lh <command> --help` lists every option of a command.

## setup: start using lh in a repository

At the repository root, switch to the branch new work should start from
(usually main), then:

    lh init --dry-run     # see every file init would write
    lh init

init refuses to run:

- outside the root of a git repository
- on a detached HEAD
- where `.localhub/` already exists, here or in a parent directory

It creates:

- `.localhub/`, where issues, reviews and notes are kept
- Claude Code hooks and the slash commands `/lh-issue`, `/lh-review`,
  `/lh-status` and `/lh-work`
- a `## localhub` section in `CLAUDE.local.md` that tells Claude to use lh

It does not commit, create branches, or change `.gitignore` or `CLAUDE.md`.
Start a new Claude Code session to pick up the hooks and commands.

The hooks run `lh` from your PATH. If lh is not found there, every Bash
command Claude runs is denied, so install lh first.

After upgrading lh, run `lh update` to refresh those files.

- Files you have not edited are replaced.
- Files you edited are kept, and the new version is written next to them
  as `.lh-new`. Compare the two and merge by hand.

## plan: write down the work as issues

    lh issue create "Add login page" --body "Email and password form"
    lh issue create "Add logout" --depends 1

- Creating an issue does not touch your branches.
- Issues are numbered from 1 and shown as #001. Commands accept `1` or
  `001`.

`--depends 1` means the issue waits for #001:

- `lh issue list` shows "(waits for #001)" until #001 is closed.
- `lh issue start` refuses it until then.
- `lh issue depends 2 1,3` replaces the dependencies later; `""` removes
  them. A loop (#1 waits for #2, #2 waits for #1) is refused.

The branch name is made from the ASCII letters and digits of the title.

- "Add login page" gives `feature/issue-001-add-login-page`.
- A title without any, such as one in Japanese, gives
  `feature/issue-001-untitled`. Give the name part yourself with
  `--slug email-limit` (a-z, 0-9 and -).

To write issues in an editor, put each in a Markdown file:

    # Limit email topics
    depends: 3, 5
    slug: email-topic-limit

    The body, as long as you like.

- The first line `# Title` is the title.
- `depends:` and `slug:` lines right after it are optional.
- The rest is the body.

Then create them:

    lh issue create --file docs/login.md
    lh issue import --dry-run docs/issues/*.md   # ids, titles, dependencies, branches
    lh issue import docs/issues/*.md             # one issue per file, in this order

- import reads and checks every file first. If one is wrong, it creates
  none.
- A file may depend on issues created by files before it in the same
  import; `--dry-run` shows the ids they will get.

To fix or remove an issue:

    lh issue edit 1 --title "Add login form" --body "New description"
    lh issue edit 1 --slug login-form     # only before it is started
    lh issue delete 1

- edit keeps the comments below the description.
- delete refuses while another issue depends on it. The id is not reused,
  and a branch already made for it is kept.

To see what is there:

    lh issue list               # open issues
    lh issue list --all         # open, blocked and closed
    lh issue list --blocked
    lh issue show 1
    lh issue show 1 --web       # in the browser
    lh issue list --web         # all issues, by status, in the browser

To read issues and reviews in a browser, run in a terminal of its own:

    lh serve          # stop with Ctrl-C

- It opens the overview. Pages are built from `.localhub/` when they are
  requested, and an open page reloads by itself within 2 seconds when an
  issue or review changes.
- The pages are `/`, `/issues`, `/issues/3`, `/reviews`, `/reviews/2`,
  `/reviews/2/files` for every file of the reviewed commit,
  `/commits/<branch>` for a branch's commits, `/commit/<hash>` for a
  commit's message and diff, `/tree/<branch>[/<dir>]` for a branch's
  files, and `/blob/<branch>/<path>` for a file. Branch names on the
  pages link to their commits. A review lists the commits it covers.
- The lists take their filters and page from the query, so a URL keeps
  them: `/issues?status=open|blocked|closed|all&q=<title text>`,
  `/reviews?state=active|done|merged|all&verdict=<verdict|none>&issue=3`,
  and on both `sort=<column>&dir=asc|desc`, `page=2`, `per_page=50`.
  The columns are `id`, `title`, `status`, `branch`, `created` and
  `updated` for issues, and `id`, `issue`, `state`, `verdict`,
  `findings`, `files` and `updated` for reviews. A click on a column's
  heading sorts by it.
- Only this machine can connect (127.0.0.1). The URL lh serve prints
  passes a random token once and the browser keeps it in a cookie;
  without it the pages show nothing, so other users of the machine cannot
  read them. `lh serve --no-auth` asks for no token, for a machine only
  you use. Nothing is sent anywhere.
- ```` ```mermaid ```` and ```` ```erd ```` blocks are drawn as diagrams, with
  mermaid and rusterd loaded from jsDelivr only on pages that have such
  a block. Without a connection the block shows its source.
- Code blocks with a language (```` ```zig ````) and file pages are
  colored by shiki, loaded from esm.sh the same way; without it they stay
  plain. Tables (`| a | b |` over `|---|---|`) and code indented by 4
  spaces are shown as such.
- An open review's page has Approve, Request changes and Cancel review
  buttons, an approved one's a Merge button with the options of
  `lh review merge`, and an issue's page a comment box. An open review
  also takes comments on the whole review, and on a line through the "+"
  by its number; they are added as findings (`lh review add`, perspective
  `human` unless changed). Each runs the lh command, and shows its error
  if it stops.
- While it runs, `--web` on `lh status`, `lh issue list`, `lh issue show`,
  `lh review list` and `lh review show` opens that page. `--no-open`
  prints the URL instead, for example over SSH.
- After a restart the port and token stay the same while the port is
  free, so open pages keep working. `--port <n>` chooses the port.

## work: work on an issue

    lh issue start 1

This creates the branch `feature/issue-001-add-login-page` from the base
branch (see `settings`) and switches to it.

- It stops if tracked files have uncommitted changes. Commit or stash them
  first.
- Untracked files stay where they are and come along.
- Running it again later switches back to the same branch.
- Only open issues can be started.

To keep your current checkout as it is, start the issue in a worktree:

    lh issue start 1 --worktree
    cd .lh-worktrees/issue-001-add-login-page

- The worktree is made under `.lh-worktrees/` at the repository root,
  which is kept out of git. lh prints the path; it cannot change your
  shell's directory itself.
- Uncommitted changes in the current checkout do not matter here.
- Running it again prints the path of the existing worktree.
- Remove a worktree with `git worktree remove <path>` when you are done.

If the work already has a branch, made before lh or by hand, attach it
instead of making a new one:

    lh issue link 16 feature/changelog              # base: base_branch
    lh issue link 16 feature/changelog --base develop

After that, `lh issue start 16` switches to `feature/changelog`.

While working:

    lh issue comment 1 "Form done, validation next"
    lh issue block 1 "Waiting for the API spec"     # set aside
    lh issue unblock 1                              # back to open

- Blocked issues are not shown by `lh issue list`; use `--blocked`.
- `lh issue show 1` lists the issue's activity: comments (numbered),
  start, block, unblock, close, and its reviews with their verdicts.
  `lh issue uncomment 1 2` deletes comment 2.
- Issues, comments and review findings can refer to other things, and
  in `lh serve` the references are links:

      issue#3                        issue #3
      review#2                       review #2
      @src/a.zig:10                  line 10 of a file, on the branch of
                                     the issue or review it is written in
      @src/a.zig:10-20               lines 10 to 20
      @main:src/a.zig                the file on the branch main
      issue#3@src/a.zig              the file on issue #3's branch
      review#2@main:src/a.zig:10-20  every part given

  An issue without a branch yet uses the base branch. The file page in
  the browser numbers the lines; click a number (shift-click for a range)
  and "Copy reference" copies the reference to paste.
- When Claude Code finishes a reply on an issue branch, the files it changed
  with its Edit and Write tools are added to that issue.

When the work is done and the review approved:

    lh review merge 2

- It merges review 2's branch into its base branch with a merge commit,
  and closes the review's issues. Issues that depend on them can now be
  started.
- Only an approved review is merged, and only the commit it saw: after
  new commits, or with uncommitted changes on the branch, start a new
  review.
- It stops without changing anything on a conflict, or when the base
  branch is checked out with uncommitted changes.
- `--squash` makes one commit without the branch's history.
  `--keep-open` leaves the issues open. `--delete-branch` then deletes the
  branch, and its worktree under `.lh-worktrees/`.
- `lh issue close 1` closes an issue without merging.

To let Claude pick issues and work through them, use `/lh-work` in Claude
Code.

## review: review the changes

On the issue branch:

    lh review start --issue 1

This saves the diff from where the branch left its base to the working tree.

- It contains commits and uncommitted changes to tracked files.
- New files that git does not track yet are listed but not included. Add
  `--include-untracked` to include them, or `git add` them first.

The review belongs to the issue:

- Without `--issue`, it belongs to the current branch's issue (an issue
  branch, or one attached with `lh issue link`).
- `--no-issue` makes a review of no issue. Its diff is against
  `base_branch`.
- `lh review link 2 1 4` makes review 2 belong to issues 1 and 4 too,
  for a branch that does the work of several issues; `lh review unlink 2 4`
  takes issue 4 away, `lh review unlink 2` all. Both appear in the issues'
  activity.
- `lh issue show 1` lists the issue's reviews with their verdicts, and on
  the `--web` pages the issue and its reviews link to each other.
- After request-changes, fix the code and start a new review of the same
  issue; the issue shows them in order.

`lh issue show` sums up the lists of edited files that lh records in the
issue in one line; `lh issue show 1 --full` shows the file as it is. The
web page folds them.

Then record findings, and a verdict:

    lh review add 1 security "Password is logged in debug mode" --at src/auth.zig:42
    lh review add 1 style "Split this file" --at src/auth.zig
    lh review add 1 tests "No test for the error path"
    lh review verdict 1 request-changes     # or approve

- The perspective (`security` above) is any name made of letters, digits,
  `-` and `_`. `summary` is reserved.
- `--at <file>:<line>` ties a finding to a line; the line number is the one
  in the changed file. `--at <file>` ties it to the whole file. Without
  `--at`, the finding is about the change as a whole.
- approve finishes the review.
- After request-changes the review stays open for more findings. Once the
  fixes are in, run `lh review start` again for a fresh diff.
- `lh review show` names each finding by its perspective and number, such
  as `security.2`. Once one is handled, resolve it:

      lh review resolve 1 security.2 --in 2 --note "Checked in parse()"
      lh review unresolve 1 security.2      # open it again
      lh review reply 1 style.1 "Kept: the name matches the API"

  `--in` is the review that checked it; `--note` is added as a reply.
  Replies show under the finding, in `lh review show` and on the page,
  where each finding has a Reply button. A new review of the same issue,
  and its `lh review start` and `lh review show`, list the earlier reviews'
  unresolved findings; on the page each has a Resolve button. approve
  with unresolved findings left is allowed, with a warning.
- A verdict does not close the issue.
- `lh review cancel 1` finishes a review without a verdict, for example one
  started with the wrong changes. It can be run from any terminal.
- If a Claude Code session started that review, its next tool call is
  refused once with the reason, so Claude stops working on it and reports.
  Claude is not interrupted while it is thinking; it hears at that call.

To look at reviews:

    lh review show 1         # each finding below the diff lines it is about
    lh review show 1 --web   # the whole diff with the findings, in the browser
    lh review diff 1         # the saved diff
    lh review list

- In the `--web` page, files with findings are open and the others folded.
- `lh review diff` is colored in a terminal. Piped, it is a plain patch,
  so `lh review diff 1 | delta` works too.

`/lh-review` in Claude Code reviews the changes from several perspectives
and records the result.

## parallel: several agents at once

Run each agent in its own git worktree inside the repository directory.
`lh issue start <id> --worktree` makes one under `.lh-worktrees/`. lh finds
`.localhub/` by looking upward from the current directory, so a worktree
outside the repository gets "not a localhub project".

- All worktrees share `.localhub/`. Issue numbers and reviews are common,
  and two agents never get the same id.
- `lh issue start` and `lh review start` use the branch and the changes of
  the worktree they run in.
- A branch can be checked out in only one worktree, so two agents cannot
  start the same issue.
- Use `--depends` so no agent starts an issue before the work it needs is
  closed.

## settings: change settings

    lh config get
    lh config set base_branch develop

`base_branch` is where `lh issue start` creates new branches.

- `lh init` sets it to the branch you were on.
- `lh issue start <id> --from <branch>` overrides it once.
- Setting it to "" uses main, or master if there is no main.
- Branches already started keep the base they were created from.

Use `lh config set` rather than editing `.localhub/config`.
`lh config --help` lists every key.

## remember: keep what you learned

    lh memory add "Run zig fmt before committing" --context zig
    lh memory search zig
    lh memory list
    lh memory forget p001

- search matches any part of a pattern or its context, ignoring case.
- Claude records and searches patterns as told by `CLAUDE.local.md`.

## safety: commands Claude may not run

A hook checks every Bash command Claude runs and denies destructive ones,
such as:

- `git reset --hard`, `git rebase`, `git push --force`, `git branch -D`
- `git commit --amend`, `git clean -f`
- commands that discard changes, such as `git checkout .` or `git restore`
- `rm -r`, `sudo`, and piping into a shell

The README lists them all.

Instead of `rm -r`, Claude uses `lh safe-rm <path>`:

- It deletes only inside the current directory or /tmp.
- It never deletes `.git`, `.localhub`, the current directory or one of
  its parents.

These rules stop accidents, not someone determined to get around them. You
can still run any of these commands yourself.

## data: where things are kept

Everything is in `.localhub/` at the repository root:

    issues/open/ blocked/ closed/   one Markdown file per issue
    reviews/active/ done/           one directory per review, with diff.patch
    memory/patterns.jsonl           remembered patterns
    config                          settings (see `settings`)

- It is excluded from git, so it stays on this machine, in this clone.
- A new clone starts empty. To keep the data, back up the directory.

Worktrees made by `lh issue start --worktree` are in `.lh-worktrees/` at
the repository root, also excluded from git.

## remove: stop using lh

    lh uninstall --dry-run
    lh uninstall              # keeps .localhub/ (issues, reviews, memory)
    lh uninstall --purge      # deletes .localhub/ too

- Hooks, slash commands and the `CLAUDE.local.md` section are removed.
- Ones you edited are kept.
- Your other Claude Code settings are kept.
- Worktrees in `.lh-worktrees/` are kept; remove them with
  `git worktree remove`.
