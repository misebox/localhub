# lh guide

lh keeps issues, proposals and notes for one git repository in `.localhub/`,
for you and Claude Code. A proposal asks to merge a branch, like a pull
request on GitHub.

- Nothing in `.localhub/` is committed, and it never pushes.
- Project commands work from any subdirectory of the repository.

Each section below is one task:

- `lh guide <topic>` shows one section.
- `lh <command> --help` lists every option of a command.

## setup: start using lh in a repository

At the repository root:

    lh init --dry-run     # see every file init would write
    lh init

init refuses to run:

- outside the root of a git repository
- on a detached HEAD
- where `.localhub/` already exists, here or in a parent directory

It creates `.localhub/`, where issues, proposals and notes are kept, and
writes nothing else in the repository. `.localhub/` keeps itself out of git.

It also registers the project in `~/.config/localhub/config.json`, so that
`lh serve` shows it. The project's name there is `repository_name`; if
another project has the same name, give one with `lh init --name <name>`.

It does not commit, create branches, or change `.gitignore`, `CLAUDE.md` or
`.claude/`.

Then give Claude Code the skills `/lh-work`, `/lh-review`, `/lh-issue` and
`/lh-status`, and the hooks that tell each session how to use lh:

    lh claude install            # in this project's .claude/
    lh claude install --global   # in ~/.claude/, for all projects

- The hooks do nothing in projects without `.localhub/`.
- Your other Claude Code settings are kept.
- After a project install, lh prints the commands that keep its files out of
  git. Run them if you need to.
- Start a new Claude Code session to pick up the hooks and skills.
- The hooks run `lh` from your PATH, so install lh first.

After upgrading lh, run `lh update`, and `lh claude install` again.

- Files you have not edited are replaced.
- Files you edited are kept, and the new version is written next to them
  as `.lh-new`. Compare the two and merge by hand.
- `lh update` removes what older versions wrote outside `.localhub/`, and
  moves their worktrees from `.lh-worktrees/` to `.localhub/worktrees/`.
- Issues and reviews kept in files are moved to the database. Issues keep
  their numbers, and the reviews of a branch become one proposal. The files
  go to `.localhub/backup/`.

lh signs what you write with `user_name` in `~/.config/lh/config`, or else
git's `user.name`. What Claude Code writes is signed `claude-code`; set
`LH_AGENT` to name another agent.

## plan: write down the work as issues

    lh issue create "Add login page" --body "Email and password form" --type feature
    lh issue create "Add logout" --depends 1 --type feature

- Creating an issue does not touch your branches.
- Issues and proposals share their numbers: #1, #2, ...

`--type` says what kind of work it is. Without it the issue has none.

- bug: something does not work as it should. Finding its cause is a bug too.
- feature: new or changed behavior, including making it faster.
- refactor: a change of the code that keeps the behavior.
- design: deciding how to do something.
- docs: writing down what was decided.
- test: adding or fixing tests.
- chore: dependencies, CI, build scripts, the environment.
- research: gathering information.
- appearance: only how it looks changes, not what it does: colors, spacing, layout, CSS.

`lh issue edit 2 --type bug` changes it later, and `--type ""` removes it. Anyone
may change it. `lh issue list --type bug` lists one type; `--type none`
lists the issues without one.

Labels are names of your own to group issues; an issue may have several.

- `lh issue create "Add logout" --label UI --label auth` gives them when it
  is made; `lh issue edit 2 --add-label UI` and
  `lh issue edit 2 --remove-label UI` change them.
- A new name makes a label, with a color of its own.
- `lh issue list --label UI --label auth` lists the issues that have both.
- `lh label list|rename|color|delete` and Settings > Labels in the pages
  manage them.

`--depends 1` means the issue waits for #1:

- `lh issue list` shows "(waits for #1)" until #1 is closed.
- `lh issue start` refuses it until then.
- While #1 is blocked, the issue is shown as blocked too, with "#1 is
  blocked", and so are the issues that wait for it. `lh issue unblock 1`
  ends that for all of them.
- `lh issue edit 2 --add-depends 1,3` adds dependencies later, and
  `--remove-depends 1` removes them. A loop (#1 waits for #2, #2 waits for
  #1) is refused.

`lh issue edit 2 --add-related 4` links related issues. Both show the link,
and neither waits for the other. `--remove-related 4` removes it.

A large issue can be split into sub-issues that stay under it:

- `lh issue create "Form" --parent 3` or `lh issue edit 5 --parent 3` puts
  the issue under #3, and `--parent ""` takes it out. An issue has one parent.
- `lh issue edit 3 --add-sub-issue 5,6` does the same from the parent's
  side; an issue under another parent moves. `--remove-sub-issue 5` takes it
  out.
- `lh issue show 3` lists them with how many are closed ("2/5"), and
  `lh issue list` shows "(under #3)". The sub-issue tree in `lh serve`
  puts them under #3.
- Nothing else follows from it: closing all sub-issues does not close the
  parent, and a blocked one does not block the other. A parent with
  sub-issues cannot be deleted. A loop (#3 under its own sub-issue) is
  refused.

The branch name is made from the ASCII letters and digits of the title.

- "Add login page" gives `feature/issue-1-add-login-page`.
- A title without any, such as one in Japanese, gives
  `feature/issue-1-untitled`. Give the name part yourself with
  `--slug email-limit` (a-z, 0-9 and -).

To write issues in an editor, put each in a Markdown file:

    # Limit email topics
    type: feature
    depends: 3, 5
    slug: email-topic-limit

    The body, as long as you like.

- The first line `# Title` is the title.
- `type:`, `depends:`, `parent:` and `slug:` lines right after it are
  optional.
- The rest is the body.

Then create them:

    lh issue create --file docs/login.md
    lh issue import --dry-run docs/issues/*.md   # ids, titles, dependencies, branches
    lh issue import docs/issues/*.md             # one issue per file, in this order

- If one file is wrong, import creates none.
- A file may depend on issues created by files before it in the same
  import; `--dry-run` shows the ids they will get.

To change or remove one:

    lh issue edit 1 --title "Add login form" --body "New description"
    lh issue history 1    # the texts before each edit
    lh issue delete 1

- Only the author can delete an issue, a proposal or a comment. The author
  can edit it, and a human can also edit what an agent wrote. An agent cannot
  edit what others wrote.
- delete refuses while another issue depends on it. The number is not used
  again, its texts stay in the history, and its branches are kept.

To see what is there:

    lh issue list                  # open issues, blocked ones too
    lh issue list --state closed
    lh issue list --state all
    lh issue show 1

An issue is open or closed. An open issue can be marked as blocked, which
the list shows as `open (blocked: <reason>)`.

To attach files:

    lh attach 1 screen.png

It prints the Markdown that shows the file; paste it into a text. To show an
image smaller, write it as `<img src="/files/5/a.webp" width="300">` (also
`alt`, `height`, and `px` or `%`). A PNG or JPEG is stored as WebP if
`cwebp` is installed and makes it smaller (lossless for a PNG). `--original`
keeps it as it is.

`lh attach --delete 5` deletes `/files/5/a.webp` if you attached it. The file
cannot be restored.

To read and write in a browser, run `lh serve` in a terminal of its own. Only
this machine can connect, and nothing is sent anywhere. One `lh serve` shows
every registered project: it opens this project's overview, and `/` lists all
of them. While it runs, `lh issue show 1 --web` opens the page of #1. It prints
a line for each request that changes something or fails (`--quiet` turns this
off, `--verbose` adds reads); Activity, in the project menu and on the dashboard, shows the newest of
them.

For scripts, every command that only reads takes `--json`: `lh issue show`,
`lh pr show`, `lh issue list`, `lh pr list`, `lh status`, `lh settings` and the list, show
and get commands. It prints JSON in the shape of the API of `lh serve`.

## work: work on an issue

    lh issue start 1

This creates the branch `feature/issue-1-add-login-page` from the base
branch (see `settings`) and switches to it.

- It stops if tracked files have uncommitted changes. Commit or stash them
  first.
- Untracked files stay where they are and come along.
- Running it again later switches back to the issue's newest branch.
- `--branch <name>` makes another branch for the same issue.
- Only open issues can be started.

To keep your current checkout as it is, start the issue in a worktree:

    lh issue start 1 --worktree
    cd .localhub/worktrees/issue-1-add-login-page

- The worktree is made under `.localhub/worktrees/`, which is kept out of
  git. lh prints the path; it cannot change your shell's directory itself.
- Uncommitted changes in the current checkout do not matter here.
- Running it again prints the path of the existing worktree.

If the work already has a branch, made before lh or by hand, attach it
instead of making a new one:

    lh issue link 16 feature/changelog              # base: base_branch
    lh issue link 16 feature/changelog --base develop
    lh issue unlink 16 feature/changelog            # takes that back; the branch is kept

While working:

    lh comment add 1 "Form done, validation next"
    lh issue block 1 "Waiting for the API spec"     # mark as blocked
    lh issue unblock 1                              # take the mark off

- A blocked issue stays open. Closing it takes the mark off.
- `lh issue show 1` lists the comments and what happened to the issue.
- When Claude Code finishes a reply on an issue branch, lh records the files
  it changed with its Edit and Write tools; `lh issue show 1` counts them.
- `lh issue close 1` closes an issue without merging, and `lh issue reopen 1`
  opens it again.

When the work is committed, propose to merge it (see `review`). To let
Claude pick issues and work through them, use `/lh-work` in Claude Code.

## review: propose, review and merge

On the issue branch, with the work committed:

    lh pr create --body "Adds the form"

`lh proposal` is the same as `lh pr`.

- The proposal belongs to the branch's issue and takes its title. `--issue
  1,4` names other issues, `--no-issue` none, `--title` another title.
- New commits on the branch are part of the proposal at once. Uncommitted
  changes are not.
- A proposal is open or closed. `--draft` marks an open proposal as a draft,
  also before there is a branch. A draft cannot be approved or merged.
  `lh pr ready 2` takes the mark off, and `lh pr draft 2` puts it back.
- `lh pr edit 2 --branch <name>` gives a draft its branch. Use it also after
  `git branch -m`, because the proposal keeps the old name. The proposal page
  changes it under "Branch".
- `lh pr edit 2 --base <branch>` makes it merge into another branch. The
  verdicts before no longer count, as the merge result changes. The
  conflicts and the diff follow the new base, and the triggers on proposal
  run again. The proposal page changes it under "Merges into".
- A merged proposal is closed and shown as `closed (merged)`.
- A branch has one open proposal at a time.

Read the changes and comment on them:

    lh pr diff 2
    lh pr diff 2 --from a1b2c3d     # only what came after a commit
    lh comment add 2 "Password is logged" --at src/auth.zig:42 --category security
    lh comment add 2 "Split this file" --at src/auth.zig
    lh comment add 2 "No test for the error path"

- The line number of `--at` is the one in the changed file.
- A comment follows its line when new commits move it. When the line is
  changed, the comment is shown as outdated with the commit it was made on.
- `--category` is any name you like.

Comments are numbered: 2.1 is the first comment of #2.

    lh comment reply 2.1 "Kept: the name matches the API"
    lh comment resolve 2.1 --note "Checked in parse()"   # --note is added as a reply
    lh comment unresolve 2.1
    lh comment react 2.1 ok                              # ok, not-sure, explain, what, done
    lh comment edit 2.1 --body "..."
    lh comment delete 2.1

Then decide, and merge:

    lh pr request-changes 2
    lh pr approve 2
    lh pr merge 2

- A verdict is about the newest commit. After a new commit, approve again.
- `lh pr withdraw 2` takes back the verdict on the newest commit. Triggers that
  an approval started keep running.
- approve warns about unresolved comments. `lh config set require_resolved
  true` makes approve and merge refuse instead.
- merge makes a merge commit on the base branch, closes the proposal's
  issues and deletes the branch and its worktree under `.localhub/worktrees/`.
- An issue stays open while another proposal of it is open. Drafts do not
  count.
- `--squash` makes one commit without the branch's history. `--keep-open`
  leaves the issues open. `--keep-branch` keeps the branch, as does
  `lh config set delete_branch_on_merge false` for every merge.
- A branch that another proposal merges into is kept.
- It stops without changing anything on a conflict, or when one of the two
  branches has uncommitted changes.

When the base branch is merged on GitHub, publish the proposal there instead
of merging it. Push the branch first:

    git push -u origin feature/issue-1-add-login
    lh pr publish 2

- It takes an open proposal that is approved at its newest commit, as merge
  does, and runs `gh pr create` with its title and text. Attachments are not
  sent. If gh fails, its error is shown and nothing changes.
- The pull request merges into the proposal's base branch. `--base <branch>`
  names another branch of the remote: that of the branch's upstream, else
  `origin`, else the only remote. Run `git fetch` first if the branch is new.
- `--draft` makes a draft pull request. It needs no approval, and a draft
  proposal can be published so.
- The proposal stays open and is shown as `open (published)`, with the link to
  the pull request; a draft proposal stays `open (draft)`. It is published
  once, and `lh pr merge` refuses it: merge it on GitHub. The event records
  the base branch on GitHub.
- The Publish button on the proposal's page does the same. Its dialog chooses
  the base branch from those of the remote and asks if the pull request is a
  draft; for a draft or an unapproved proposal it can only be a draft.

After the pull request is merged or closed on GitHub, bring the result back:

    lh sync

- It asks `gh pr view` about each open published proposal. A merged one is
  closed with GitHub's merge commit, and its issues that no other proposal
  needs are closed, as after `lh pr merge`. The branch is kept, and nothing is
  fetched. A closed one is closed. An open one stays as it is.
- It runs only when you call it. If gh fails for one proposal, its error is
  shown, the others go on, and lh sync ends with an error.

To bring the newest commits of the base branch into the branch:

    lh pr update 2

- It merges the base branch into the branch, also when the branch has no
  worktree. It refuses while the worktree has uncommitted changes.
- On a conflict, it leaves the conflicts in the files of the worktree and
  names them. Edit them, `git add` them and run `git commit`. Without a
  worktree, it changes nothing.
- The Update branch button on the proposal's page, shown while the base branch
  has commits that the branch does not, does the same, but on a conflict it
  changes nothing and links to the Conflicts tab, where they can be resolved.
- The new commit starts the triggers on proposal, as other new commits do.

To look at proposals:

    lh pr list                  # open ones, drafts too
    lh pr list --state all      # also the closed ones, merged or not
    lh pr show 2

`lh pr close 2` closes a proposal without merging it, and `lh pr reopen 2`
opens it again, as a draft if it was one. A merged proposal cannot be
reopened, nor one whose branch is gone. `lh pr link 2 4` connects it to another issue, and
`lh pr unlink 2 4` takes that back.

`/lh-review` in Claude Code reviews a proposal from several perspectives and
records the result.

To have an agent look again, after comments or edits of yours:

    lh agent ask 2 "Is the error path enough now?"
    lh agent ask 2 --cancel

- "Ask agent" on the page of `lh serve` does the same.
- A Claude Code session that worked on #2 hears of it after its next tool
  call, or at once if it runs `lh agent wait 2` in the background. Any other
  session hears of it at your next prompt.
- The agent runs `lh pr show 2`, which tells it what you changed since it
  last looked. `lh pr show 2` then says "looked at it".

## parallel: several agents at once

Run each agent in its own git worktree inside the repository directory.
`lh issue start <id> --worktree` makes one under `.localhub/worktrees/`. lh finds
`.localhub/` by looking upward from the current directory, so a worktree
outside the repository gets "not a localhub project".

- All worktrees share `.localhub/`, and two agents never get the same
  number.
- `lh issue start` and `lh pr create` use the branch of the worktree they
  run in.
- A branch can be checked out in only one worktree, so two agents cannot
  start the same branch.
- Use `--depends` so no agent starts an issue before the work it needs is
  closed.

## tips: work well with lh

- Label issues so a person sees the kinds of work at a glance:
  `lh issue edit 3 --add-label UI`. Use the labels in `lh label list`.
- Give an issue the issues it needs: `lh issue edit 3 --add-depends 1,2`.
  The list shows "waits for #1".
- Give every proposal a body that says what changed, why, and how it was
  checked: `lh pr create --body "..."`. Start from `lh template proposal`,
  and drop or add sections to fit the change.
- When someone else uses the main checkout, work in a worktree:
  `lh issue start 3 --worktree`.
- When a change alters how the pages look, attach screenshots:
  `lh attach 4 before.png after.png`. Put the Markdown it prints in the
  body or a comment.
- When a change alters the architecture, add a diagram: a code block that
  starts with "```mermaid" in the body. The pages draw it.
- Read the comments on a proposal with `lh pr show 4` before you approve or
  merge it.
- Share build caches between worktrees through `$LH_CACHE_DIR`:
  `lh command add build 'ZIG_LOCAL_CACHE_DIR=$LH_CACHE_DIR/zig zig build'`.
  When `lh status` shows big worktrees, run `lh run clean` (`--cache` also
  empties the cache).

## commands: run tests and builds

Settings > Commands and Settings > Triggers in `lh serve` match this section.

Name the commands of the project once, then run them by name:

    lh command add test 'bun test'
    lh command add lint 'bun run lint' --dir web --shortcut
    lh run test                      # here, with uncommitted changes

In `lh serve`, `--shortcut` puts a button on the overview, which runs it on
the base branch, and on the page of each branch, which runs it where that
branch is checked out. The Branches page runs any command the same way.

Settings > Commands lists the commands with their last run, adds, edits and
deletes them, and shows the runs of each.

Make them run on their own:

    lh trigger add check --on proposal --command test --command lint
    lh trigger add web --on proposal --command lint --path 'web/**' --path '!web/**/*.md'
    lh trigger add build --on merged --command build --branch main
    lh trigger require check

- A trigger runs its commands in order when one of its events comes and both
  its branch patterns and its path patterns match. Events, one or more:
  `proposal` (made, or new commits), `approved`, `merged`, `closed`, as in
  `--on proposal approved`.
- `--branch` matches the base branch of the proposal. `--path` matches the
  changed files. `*` is any text but `/`, `**` any text, `?` one character,
  `!` excludes; the last line that matches decides. No patterns match all.
- `lh serve` sees new commits of proposals for `proposal`. `lh pr check <id>`
  runs the triggers on `proposal` again.
- `lh trigger require <name>... | --none` replaces the triggers required to
  merge, in the merge settings: a proposal is merged only when each of them
  that matches passed on `proposal` at its newest commit. Only triggers on
  `proposal` can be required.
- Jobs run in the background, each in its own worktree under
  `.localhub/worktrees/`. `lh pr show <id>` shows how they went; `lh run show
  <run>` shows the output. Commands of jobs also get `LH_EVENT`,
  `LH_TRIGGER`, `LH_BRANCH`, `LH_BASE_BRANCH`, `LH_COMMIT` and `LH_PROPOSAL`.
- A job tests the branch alone. Once the base branch moved on, its success is
  shown with "main has moved since", or as `outdated` on a conflict. `lh pr
  update <id>` brings the base branch in, and the new commit is tested.
- They run code an agent may have written: keep production keys out of them.

Every worktree builds on its own, so build caches and installed packages pile
up in each. Every command gets `LH_ROOT`, the project's root, and
`LH_CACHE_DIR`, the absolute path of `.localhub/cache/`, the same in every
worktree. Point the caches there to share them:

    lh command add build 'ZIG_LOCAL_CACHE_DIR=$LH_CACHE_DIR/zig zig build'
    lh command add install 'npm_config_cache=$LH_CACHE_DIR/npm npm ci'
    lh command add deps 'BUN_INSTALL_CACHE_DIR=$LH_CACHE_DIR/bun bun install'

`lh status` shows the size of `.localhub/worktrees/` and `.localhub/cache/`.
`lh run clean` removes the files git ignores (build output, caches,
installed packages) from the run worktrees that no job uses; `--cache` also
empties `.localhub/cache/` when no job runs or waits. Tracked files, untracked
files that git does not ignore, and issue worktrees stay. The Clean button on
the dashboard card of `lh serve` does the same without `--cache`.

Settings > Triggers lists the triggers, adds, edits and deletes them, and
shows the last job of each on the base branch.

## settings: change settings

`lh settings` shows every setting at once, in the order of the Settings
tabs: the policy, the proposal template, the newest patterns of memory, the
commands, the triggers, the labels and the config.

Settings > General in `lh serve` changes these settings, and the triggers
required to merge (see `commands`).

    lh config get
    lh config set base_branch develop

`base_branch` is where `lh issue start` creates new branches and where
proposals merge to.

- `lh init` leaves it empty, which uses main, or master if there is no
  main.
- `lh issue start <id> --from <branch>` overrides it once.
- Branches already started keep the base they were created from.

The other keys:

- `repository_name`: the project's name in `lh status` and the pages.
- `require_resolved`: `true` makes approve and merge refuse while a comment
  is unresolved. With `false`, the default, approve only warns.
- `delete_branch_on_merge`: `true`, the default, makes a merge delete the
  branch of the proposal. `lh pr merge --keep-branch` keeps it once.
- `version`: the lh version that wrote the files. It is read-only.

Use `lh config set` rather than editing `.localhub/config`.
`lh config --help` lists every key.

## policy: rules for all work, and the proposal template

Settings > Policy in `lh serve` shows and edits the policy.

    lh policy
    lh policy set --file rules.md

The policy is Markdown with the rules that every issue and proposal follows.

- Claude Code gets it when a session starts, from the hook
  `lh hook session-start`. A running session keeps the one it has read.
- The hook gives at most 10,000 characters with the usage of lh. A longer
  policy is cut, with a note to read all of it with `lh policy`.
- Claude changes it only when you ask.
- Keep it short: all of it is read each time. What was learned along the way
  goes to `lh memory` (see `remember`).

Settings > Templates in `lh serve` shows and edits the proposal template.

    lh template proposal
    lh template set proposal --file proposal.md

The proposal template is Markdown that the body of a new proposal starts
from: in the New proposal page of `lh serve`, and for Claude, which drops or
adds sections to fit the change. A proposal does not have to follow it.

- `lh init` and `lh update` write the default to
  `.localhub/templates/proposal.md` when the file is missing, and never
  overwrite it.
- `lh pr create` without `--body` or `--file` leaves the body empty.

## remember: keep what you learned

Settings > Memory in `lh serve` lists the patterns, and adds, edits and
deletes them.

    lh memory add "Run zig fmt before committing" --context zig
    lh memory search zig
    lh memory list
    lh memory edit p001 --pattern "Run zig fmt --check before committing"
    lh memory forget p001

- list and search print one pattern a line: `p001 [zig] Run zig fmt before committing`.
  `--json` prints them as the API of `lh serve` does.
- search matches any part of a pattern or its context, ignoring case.
- Claude records and searches patterns as told by `lh hook session-start`.

## desk: files that are not committed

`lh desk` keeps the files of the project that are not committed: notes,
logs, research, data. They are plain files and folders in
`.localhub/desk/`, which any editor opens too. The Desk page of
`lh serve` shows them (Markdown formatted, images shown) and makes, edits,
moves, deletes and searches them.

    lh desk add notes/plan.md --body "# Plan"
    lh desk add logs/test.log --file test.log
    lh desk edit notes/plan.md --file plan.md
    lh desk list notes
    lh desk show notes/plan.md
    lh desk search plan
    lh desk mkdir research
    lh desk mv notes/plan.md research/plan.md
    lh desk delete research --recursive

- Paths are inside `.localhub/desk/`. Absolute paths, `..` and symlinks
  that lead outside it are refused. Missing folders are made on the way.
- `add` fails if the file exists, `mv` never moves over another one, and
  `delete` deletes a folder only when it is empty unless `--recursive`.
- search matches names, and lines of text files up to 1 MiB, ignoring case:
  `notes/plan.md:3: the line`, or `notes/plan.md` for a name.
- It is not a place for temporary files. Agents may keep logs and research
  notes there, and do not delete what they did not make. Files for one
  conversation go in Claude Code's own scratchpad.

## safety: commands Claude may not run

A hook checks every Bash command Claude runs and denies destructive ones,
such as:

- `git reset --hard`, `git rebase`, `git push --force`, `git branch -D`
- `git commit --amend`, `git clean -f`
- commands that discard changes, such as `git checkout .` or `git restore`
- `rm -r`, `sudo`, and piping into a shell

The README lists them all.

Instead of `rm -r`, Claude uses `lh hook safe-rm <path>`:

- It deletes only inside the current directory or /tmp.
- It never deletes `.git`, `.localhub`, the current directory or one of
  its parents. Files inside a worktree in `.localhub/worktrees/` may go.

These rules stop accidents, not someone determined to get around them. You
can still run any of these commands yourself.

## data: where things are kept

Everything is in `.localhub/` at the repository root:

    lh.db                   issues, proposals, comments and attached files
                            (SQLite 3 format)
    policy.md               rules for all work (see `policy`)
    templates/proposal.md   the proposal template (see `policy`)
    memory/patterns.jsonl   remembered patterns
    desk/                   files that are not committed (see `desk`)
    config                  settings (see `settings`)
    logs/                   the output of runs (see `commands`)
    worktrees/              worktrees made by `lh issue start --worktree`,
                            and those where commands run
    cache/                  caches that commands share as $LH_CACHE_DIR

- Its `.gitignore` keeps it out of git, so it stays on this machine, in this
  clone.
- A new clone starts empty. To keep the data, back up the directory.
- The commits of proposals are kept in git under `refs/lh/`, so they can be
  shown after their branch is changed or deleted.

Outside the repository, lh keeps:

    ~/.config/localhub/config.json   the port of lh serve and the registered
                                     projects ($XDG_CONFIG_HOME if set)
    ~/.config/localhub/claude-files  what `lh claude install --global` wrote
    ~/.local/state/localhub/serve    the port and token of the running
                                     lh serve ($XDG_STATE_HOME if set)

## remove: stop using lh

    lh claude uninstall       # the skills and hooks in .claude/ (--global: ~/.claude/)
    lh uninstall --dry-run
    lh uninstall              # keeps .localhub/ (issues, proposals, memory)
    lh uninstall --purge      # deletes .localhub/ too

- Skills you edited are kept.
- Your other Claude Code settings are kept.
- The project is taken out of `~/.config/localhub/config.json`.
- `--purge` refuses while `.localhub/worktrees/` has worktrees; remove them
  with `git worktree remove` first.
