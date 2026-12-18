# localhub

`lh` is a CLI tool that replicates GitHub's Issue/PR/Review workflow locally using a `.localhub/` directory. It acts as middleware between Claude Code and local data — all data access goes through `lh`, not direct file manipulation (same pattern as `gh` wrapping the GitHub API).

Built with Zig 0.17. Zero runtime dependencies.

## Install

Requires Zig 0.17.1 and [Bun](https://bun.sh), which builds the web pages. If the `zig` on `PATH` is another version and mise is installed, the script runs Zig 0.17.1 through mise.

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

Tests that pass `/tmp`, `/` or system files to `lh safe-rm` are in `scripts/e2e-isolated.sh`. Run on your machine, it starts the container itself (`scripts/docker-test.sh isolated`). `scripts/docker-test.sh` builds lh for Linux, starts a container that mounts nothing from your machine, has no network, runs as a non-root user without extra privileges and has a read-only root, and sends lh and the e2e scripts into it through stdin. Every command meant for the container goes through `ctr` (`scripts/docker/container.sh`), which first checks inside the container that it is the test container (`/.dockerenv`, the marker `/etc/lh-test-container`, not root, read-only root) and stops the whole run if not. The container is removed at the end. The base image `lh-test-base` (Debian slim with git) is reused between runs; `--once` or `clean` deletes it. The `debian:trixie-slim` image it is built from is left in place. Run it after changing `safe_rm.zig`.

## Release

```sh
scripts/bump-version.sh patch      # or minor, major
```

The version is written only in `build.zig.zon`. The script must run on a clean `main`: it bumps the version, runs `zig build test` and `zig build`, checks `lh version`, then commits `Release vX.Y.Z` and creates the tag `vX.Y.Z`. If any step fails, `build.zig.zon` is put back. It does not push.

## Getting Started

```sh
cd your-project
lh init                            # creates .localhub/, hooks, commands; records the current branch as base_branch
lh issue create "Add login page"   # creates issue #1; no branch yet
lh issue start 1                   # creates feature/issue-1-add-login-page from base_branch and switches to it
# ... edit files and commit ...
lh pr create                       # creates proposal #2 to merge the branch
lh pr approve 2
lh pr merge 2                      # merges the branch into its base, closes issue #1 and deletes the branch
```

A proposal asks to merge a branch, like a pull request on GitHub. Issues and proposals share their numbers, and `2.1` is the first comment of #2.

`lh issue start` refuses to run while tracked files have uncommitted changes, because it switches branches, and while an issue it depends on (`--depends`) is not closed. Run it again to switch back to the issue's newest branch, or with `--branch <name>` to make another. Use `--from <branch>` to start from another branch; `lh config set base_branch <branch>` changes the default. `--worktree` puts the branch in a git worktree under `.lh-worktrees/` (excluded from git) instead of switching, and prints its path. `lh issue link <id> <branch>` makes an existing branch a branch of the issue.

An issue may have a type: `bug`, `feature`, `refactor`, `docs`, `design`, `test`, `chore` or `research` (`lh issue --help` says what each means). Set it with `--type`, change it with `lh edit <id> --type <type>` (`""` for none), and list one type with `lh issue list --type <type>` (`none` for issues without one).

Labels group issues your own way, any number per issue. `lh issue label <id> <name>...` adds them (a new name makes a label with one of 16 colors), `lh issue unlabel` takes them off, `--label <name>` on `lh issue create` gives them at once, and `lh issue list --label a --label b` lists the issues that have all of them. `lh label` and Project > Labels rename, recolor and delete them.

Issues can be written as Markdown files: the first line `# Title` is the title, optional `type: bug`, `depends: 3,5` and `slug: <name>` lines may follow it, and the rest is the body. `lh issue create --file <path>` creates one, `lh issue import <file>...` one per file (`--dry-run` shows the ids and branches first).

## Files lh writes

`lh init` and `lh update` write only these files. Proposals also keep their commits in git under `refs/lh/`. All of the files in the repository are added to `.git/info/exclude`, so none are committed and `.gitignore` is not changed. `lh init --help` lists every file and check; `lh init --dry-run` and `lh update --dry-run` show what would change without writing anything.

| Path | What happens |
|---|---|
| `.localhub/` | config, issues, proposals, attached files, policy, memory, hook scripts |
| `.claude/settings.local.json` | lh hooks and `Bash(lh:*)` are merged in; other settings are kept. If the file cannot be parsed, it is left as is and `settings.local.json.lh-new` is written |
| `.claude/commands/lh-*.md` | slash commands |
| `CLAUDE.local.md` | a `## localhub` section is appended if missing, and replaced when lh has a new version; the rest of the file is not touched |
| `.git/info/exclude` | the paths above are appended if missing |
| `~/.config/localhub/config.json` | the project's path and name are added to the global config (`$XDG_CONFIG_HOME/localhub/` if set), which `lh serve` reads. The name is `repository_name` unless `--name <name>` gives another; a name that is the same in URLs as another project's is refused |

`lh update` replaces a slash command, hook script or the `## localhub` section only if you have not edited it since lh wrote it. An edited one is kept, and the new version is written next to it with the `.lh-new` suffix (for the section: `CLAUDE.local.md.lh-new`).

If `repository_name` in `.localhub/config` is not valid UTF-8, `lh update` replaces it with the directory name.

It also moves issues and reviews kept in files (`.localhub/issues/`, `.localhub/reviews/`) to the database. Issues keep their numbers, and the reviews of a branch become one proposal. The files go to `.localhub/backup/`.

`lh uninstall` undoes this, and `lh uninstall --dry-run` shows what it would do:

- slash commands and hook scripts are removed, unless you edited them; `.lh-new` files are removed
- only lh's hooks and `Bash(lh:*)` are taken out of `settings.local.json`; the file is removed if nothing else is left
- the `## localhub` section is taken out of `CLAUDE.local.md` if it is unchanged; the file is removed if nothing else is left
- `.git/info/exclude` entries are removed once no file they cover is left
- the project is taken out of the global config
- `.localhub/` (issues, proposals, memory) is kept. `lh uninstall --purge` deletes it too

## Usage

```
lh --root <path> <command> ...     Run the command on the project in that folder
lh init [name] [--name <name>] [--dry-run]   Set up localhub in this repository and register it
lh update [--name <name>] [--dry-run]        Refresh hooks, commands, and CLAUDE.local.md, and register the project
lh uninstall [--dry-run] [--purge] Remove what init/update set up (--purge: .localhub/ too)
lh issue create <title> [--body <text>] [--depends <ids>] [--slug <slug>] [--type <type>] [--label <name>]...   Create issue (no branch)
lh issue create --file <path> [--depends <ids>] [--slug <slug>] [--type <type>] [--label <name>]...           Create issue from "# Title" + body
lh issue import [--dry-run] <file>...   Create one issue per Markdown file
lh issue depends <id> <ids>        Replace its dependencies ("" for none)
lh issue relate|unrelate <id> <issue>...   Link related issues, or remove the links
lh issue label|unlabel <id> <name>...   Add labels (a new name makes one), or take them off
lh issue start <id> [--branch <name>] [--from <branch>] [--worktree]   Create a branch for the issue and switch to it
lh issue link <id> <branch> [--base <branch>]   Use an existing branch for the issue
lh issue list [--all|--blocked] [--type <type>] [--label <name>]... [--json|--web]   List issues ("waits for #N" while a dependency is open)
lh issue block <id> <reason> / unblock <id>   Set an issue aside, or open it again
lh pr create [--title <t>] [--body <text> | --file <path>] [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>] [--draft]
                                   Propose to merge the current branch (pr is short for proposal)
lh pr list [--all] [--json|--web]  List proposals with their verdict, unresolved comments and conflicts
lh pr ready <id> / draft <id>      Open a draft / make it a draft
lh pr diff <id> [--from <commit>] [--to <commit>]   Show the changes
lh pr approve <id> / request-changes <id>   Give a verdict on the newest commit
lh pr update <id>                  Merge the base branch into the branch, to solve conflicts
lh pr merge <id> [--squash] [--keep-open] [--keep-branch|--delete-branch]   Merge an approved proposal and close its issues
lh pr link <id> <issue>... / unlink <id> <issue>...   Connect issues, or disconnect them
lh pr check <id>                   Run Proposal Check on the newest commit
lh command add <name> <command> [--dir <path>] [--env-file <path>]... [--env <KEY=VALUE>]... [--shortcut]
                                   Name a command, such as `bun test`; also list, show, edit, remove
lh run <name>                      Run a command here; lh run list / show <run> / cancel <run>
lh trigger check <name>... [--required]   Commands that run on new commits of proposals
lh trigger after-merge <name>...   Commands that run after each merge
lh label list / rename <name> <new> / color <name> <color> / delete <name>   Manage the labels of issues
lh show <id> [--json|--web]        Show an issue or a proposal with its comments, commits and events
lh edit <id>[.<n>] [--title <t>] [--body <text>] [--type <type>]   Change a text you wrote, or the type of an issue
lh history <id>[.<n>]              Show the texts before each edit
lh delete <id>[.<n>]               Delete an issue, a proposal or a comment you wrote
lh comment <id> <text> [--at <path>[:<line>]] [--category <name>]   Add a comment
lh reply <id>.<n> <text>           Reply to a comment
lh resolve <id>.<n>... [--note <text>] / unresolve <id>.<n>...   Mark comments as handled, or open them again
lh react <id>[.<n>] <name> [--remove]   React: ok, not-sure, explain, what, done
lh ask <id> [<note>] / ask <id> --cancel   Ask an agent to look at an issue or a proposal, or take it back
lh wait [<id>...]                  Wait until an agent is asked to look
lh attach <id> <file>... [--original]   Attach files
lh close <id> / reopen <id>        Close an issue or a proposal, or open it again
lh policy                          Show the rules for all work in the project
lh policy set <text> | --file <path>   Replace them
lh memory add <pattern> [--context <ctx>]   Record pattern
lh memory search <query>           Search patterns
lh memory list/forget              Manage patterns
lh status [--web]                  Project overview
lh serve [--port <n>] [--no-open] [--no-auth]   Show and change the issues and proposals of every registered project in the browser (127.0.0.1 only; a token cookie unless --no-auth)
lh config get [<key>] / set <key> <value>   Show or change base_branch and other settings
lh guide [<topic>]                 How to use lh, task by task
lh track <file>                    Record an edited file path
lh flush                           Record the edited files on the current branch's issue
lh generate hooks/commands/prompts Output Claude Code templates
lh safe-rm <path>...               Delete files/dirs inside the current directory or /tmp
                                   (never the current directory, its parents, .git or .localhub)
lh check-deny                      PreToolUse hook: deny destructive Bash commands
lh ask-watch                       PostToolUse and UserPromptSubmit hook: tell the session about requests of lh ask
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

Project commands work from any subdirectory of the project.

See [INTERNALS.md](INTERNALS.md) for data layout, source structure, and design notes.
