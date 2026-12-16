# localhub

`lh` is a CLI tool that replicates GitHub's Issue/PR/Review workflow locally using a `.localhub/` directory. It acts as middleware between Claude Code and local data — all data access goes through `lh`, not direct file manipulation (same pattern as `gh` wrapping the GitHub API).

Built with Zig 0.17. Zero runtime dependencies.

## Install

Requires Zig 0.17.1. If the `zig` on `PATH` is another version and mise is installed, the script runs Zig 0.17.1 through mise.

```sh
scripts/install.sh                 # installs ~/.local/bin/lh
scripts/install.sh --prefix /usr/local
```

The script builds with `-Doptimize=ReleaseSafe`, prints `lh version`, and warns if `lh` on `PATH` is not the installed one. The Claude Code hooks run `lh` from `PATH`, so install it before `lh init`. To update, run the script again. To uninstall, delete the binary.

## Test

```sh
zig build test   # unit tests
zig build e2e    # runs lh against throwaway git repositories (E2E_KEEP=1 keeps them)
scripts/docker-test.sh   # e2e plus the risky safe-rm tests, in a throwaway container (or: e2e, isolated)
scripts/docker-test.sh --once   # the same, then delete the base image
scripts/docker-test.sh -v       # print each step, and every check with its command and output
scripts/docker-test.sh clean    # delete everything it made in Docker
```

The e2e repositories live in `.zig-cache/e2e/`, not under `/tmp`, and `lh safe-rm` is only ever given paths inside them. Each safe-rm check compares every file in the test tree before and after: a refusal must change nothing, and a deletion must remove exactly the expected path.

Tests that pass `/tmp`, `/` or system files to `lh safe-rm` are in `scripts/e2e-isolated.sh`. Run on your machine, it starts the container itself (`scripts/docker-test.sh isolated`). `scripts/docker-test.sh` builds lh for Linux, starts a container that mounts nothing from your machine, has no network, runs as a non-root user without extra privileges and has a read-only root, and sends lh and `e2e.sh` into it through stdin. Every command meant for the container goes through `ctr` (`scripts/docker/container.sh`), which first checks inside the container that it is the test container (`/.dockerenv`, the marker `/etc/lh-test-container`, not root, read-only root) and stops the whole run if not. The container is removed at the end. The base image `lh-test-base` (Debian slim with git) is reused between runs; `--once` or `clean` deletes it. The `debian:trixie-slim` image it is built from is left in place. Run it after changing `safe_rm.zig`.

## Release

```sh
scripts/bump-version.sh patch      # or minor, major
```

The version is written only in `build.zig.zon`. The script must run on a clean `main`: it bumps the version, runs `zig build test` and `zig build`, checks `lh version`, then commits `Release vX.Y.Z` and creates the tag `vX.Y.Z`. If any step fails, `build.zig.zon` is put back. It does not push.

## Getting Started

```sh
cd your-project
lh init                            # creates .localhub/, hooks, commands; records the current branch as base_branch
lh issue create "Add login page"   # creates issue #001; no branch yet
lh issue start 1                   # creates feature/issue-001-add-login-page from base_branch and switches to it
# ... edit files ...
lh review start --issue 1          # open review #001 of the changes since the issue's base branch
lh review verdict 1 approve
lh review merge 1                  # merge the branch into its base and close issue #001
```

`lh issue start` refuses to run while tracked files have uncommitted changes, because it switches branches, and while an issue it depends on (`--depends`) is not closed. Run it again to switch back to an existing issue branch. Use `--from <branch>` to start from another branch; `lh config set base_branch <branch>` changes the default. `--worktree` puts the branch in a git worktree under `.lh-worktrees/` (excluded from git) instead of switching, and prints its path. `lh issue link <id> <branch>` makes an existing branch the issue's branch.

Issues can be written as Markdown files: the first line `# Title` is the title, optional `depends: 3,5` and `slug: <name>` lines may follow it, and the rest is the body. `lh issue create --file <path>` creates one, `lh issue import <file>...` one per file (`--dry-run` shows the ids and branches first).

## Files lh writes

`lh init` and `lh update` write only these files. All of them are added to `.git/info/exclude`, so none are committed and `.gitignore` is not changed. `lh init --help` lists every file and check; `lh init --dry-run` and `lh update --dry-run` show what would change without writing anything.

| Path | What happens |
|---|---|
| `.localhub/` | config, issues, reviews, memory, hook scripts |
| `.claude/settings.local.json` | lh hooks and `Bash(lh:*)` are merged in; other settings are kept. If the file cannot be parsed, it is left as is and `settings.local.json.lh-new` is written |
| `.claude/commands/lh-*.md` | slash commands |
| `CLAUDE.local.md` | a `## localhub` section is appended if missing, and replaced when lh has a new version; the rest of the file is not touched |
| `.git/info/exclude` | the paths above are appended if missing |

`lh update` replaces a slash command, hook script or the `## localhub` section only if you have not edited it since lh wrote it. An edited one is kept, and the new version is written next to it with the `.lh-new` suffix (for the section: `CLAUDE.local.md.lh-new`).

`lh uninstall` undoes this, and `lh uninstall --dry-run` shows what it would do:

- slash commands and hook scripts are removed, unless you edited them; `.lh-new` files are removed
- only lh's hooks and `Bash(lh:*)` are taken out of `settings.local.json`; the file is removed if nothing else is left
- the `## localhub` section is taken out of `CLAUDE.local.md` if it is unchanged; the file is removed if nothing else is left
- `.git/info/exclude` entries are removed once no file they cover is left
- `.localhub/` (issues, reviews, memory) is kept. `lh uninstall --purge` deletes it too

## Usage

```
lh init [name] [--dry-run]         Set up localhub in this repository
lh update [--dry-run]              Refresh hooks, commands, and CLAUDE.local.md
lh uninstall [--dry-run] [--purge] Remove what init/update set up (--purge: .localhub/ too)
lh issue create <title> [--body <text>] [--depends <ids>] [--slug <slug>]   Create issue (no branch)
lh issue create --file <path> [--depends <ids>] [--slug <slug>]           Create issue from "# Title" + body
lh issue import [--dry-run] <file>...   Create one issue per Markdown file
lh issue edit <id> [--title <t>] [--body <text>] [--slug <slug>]   Change an issue
lh issue depends <id> <ids>        Replace its dependencies ("" for none)
lh issue delete <id>               Delete an issue no other issue depends on
lh issue start <id> [--from <branch>] [--worktree]   Create the issue branch and switch to it
lh issue link <id> <branch> [--base <branch>]   Use an existing branch for the issue
lh issue list [--all|--blocked] [--web]   List issues ("waits for #N" while a dependency is open)
lh issue show <id> [--full] [--web]   Show issue and its reviews (--full: the file as is)
lh issue close <id>                Close issue
lh issue comment <id> <msg>        Add comment
lh issue uncomment <id> <n>        Delete comment n (numbered in `lh issue show`)
lh issue block <id> <reason>       Block issue
lh issue unblock <id>              Unblock issue
lh review start [--issue <id> | --no-issue] [--include-untracked]   Start review of an issue (default: the current branch's) and save the diff since the base branch
lh review add <id> <persp> <msg> [--at <path>[:<line>]]   Add finding (concurrent-safe)
lh review verdict <id> <verdict>   Set verdict
lh review cancel <id>              Finish a review without a verdict
lh review resolve <id> <finding>... [--in <review>] [--note <text>] / unresolve <id> <finding>...   Mark findings (such as security.2) handled, or open them again; later reviews of the issue list the unresolved ones
lh review reply <id> <finding> <text>   Reply to a finding
lh review link <id> <issue>... / unlink <id> [<issue>...]   Tie a review to issues, or untie it
lh review merge <id> [--squash] [--keep-open] [--delete-branch]   Merge an approved review's branch, as reviewed, into its base and close its issues
lh review show <id> [--web]        Findings next to their diff lines
lh review list/diff                List reviews / show the saved diff
lh memory add <pattern> [--context <ctx>]   Record pattern
lh memory search <query>           Search patterns
lh memory list/forget              Manage patterns
lh status [--web]                  Project overview
lh serve [--port <n>] [--no-open] [--no-auth]   Issues and reviews in the browser, always current: /, /issues?status=open&q=<text>&page=2, /issues/3, /reviews?state=done&verdict=approve, /reviews/2, /reviews/2/files, /commits/<branch>, /commit/<hash>, /tree/<branch>, /blob/<branch>/<path> (127.0.0.1 only; a token cookie unless --no-auth)

--web (on status, issue list/show, review list/show) opens that page in the running `lh serve`;
--no-open prints its URL. ```mermaid and ```erd (rusterd) blocks are drawn as diagrams,
loading the library from jsDelivr only on pages that have one. Code blocks with a language,
and file pages, are colored by shiki from esm.sh the same way. Markdown tables are drawn too.
Review pages have verdict and Merge buttons and take comments on the review or on a line (as findings); issue pages have a comment box. Cmd+Enter or Ctrl+Enter posts a comment. Prev and Next go through a review's comments, and resolving one goes to the next unresolved one. A click on a list's column heading sorts by it. They run the lh commands.

References in issues, comments and review findings become links in `lh serve`: issue#3,
review#2, and files as review#2@main:src/a.zig:10-20. Left-out parts come from where the
reference is written: @src/a.zig:10 is a file on the branch of that issue or review. Each
issue page shows its activity: comments, start, block, close, reviews and their verdicts.
lh config get [<key>] / set <key> <value>   Show or change base_branch and other settings
lh guide [<topic>]                 How to use lh, task by task
lh track <file>                    Record an edited file path
lh flush                           Write edit summary to current issue
lh review-watch record|check       Tell the Claude Code session that started a review when it is cancelled
lh generate hooks/commands/prompts Output Claude Code templates
lh safe-rm <path>...               Delete files/dirs inside the current directory or /tmp
                                   (never the current directory, its parents, .git or .localhub)
lh check-deny                      PreToolUse hook: deny destructive Bash commands
```

## Denied commands

The PreToolUse hook `.localhub/hooks/check-deny.sh` runs `lh check-deny`, which denies:

- `git reset --hard`, `git rebase`, `git branch -D`, `git commit --amend`, `git push --force` (and `+<refspec>`), `git clean -f`
- commands that discard changes: `git checkout -- <path>`, `git checkout .`, `git checkout --force`, `git switch --discard-changes`, `git restore` (except `--staged` alone)
- `rm -r` (use `lh safe-rm`), `chmod` other than `+x`, `chown`, `sudo`, `killall`, `pkill`
- piping into a shell (`curl ... | sh`)

The command is split the way a shell splits it, so extra spaces, `git -C <dir>`, `cd x;` prefixes, `$(...)`, `sh -c`, `eval`, `xargs` and `find -exec` do not hide a denied command. Heredoc bodies with a quoted delimiter are not checked, because they do not run. If the hook input cannot be read, or `lh` is not on `PATH`, the command is denied.

This stops accidents, not a deliberate bypass: variables, shell or git aliases, and scripts written to a file are not followed.

`lh guide` explains how to use lh task by task (setup, plan, work, review, parallel, settings, remember, safety, data, remove); `lh guide <topic>` shows one section. `lh <command> --help` (or `-h`, or `lh help <command>`) shows a command's help. If `--help` or `-h` appears anywhere in the arguments, the help is shown instead of running the command.

Project commands (`issue`, `review`, `memory`, `status`, `update`, `uninstall`) work from any subdirectory of the project.

See [INTERNALS.md](INTERNALS.md) for data layout, source structure, and design notes.
