# localhub

`lh` is a CLI tool that replicates GitHub's Issue/PR/Review workflow locally using a `.localhub/` directory. It acts as middleware between Claude Code and local data — all data access goes through `lh`, not direct file manipulation (same pattern as `gh` wrapping the GitHub API).

Built with Zig 0.17. Runs on macOS and Linux, and needs only `git`.

Before 1.0, commands, options and the data format may change in any version. A new version may upgrade a project's data, and older versions cannot read it after that.

![A project's overview in lh serve](docs/images/overview.jpg)

## Install

Released binaries run on macOS (Apple silicon) and Linux (x86_64). They need neither Zig nor Bun:

```sh
curl -fsSL https://raw.githubusercontent.com/misebox/localhub/main/scripts/get.sh | sh
curl -fsSL https://raw.githubusercontent.com/misebox/localhub/main/scripts/get.sh | sh -s -- --version v0.13.2 --prefix /usr/local
```

The script downloads the latest release (or `--version`), checks it against `SHA256SUMS`, installs `~/.local/bin/lh` (or `<prefix>/bin/lh`), prints `lh version`, and warns if `lh` on `PATH` is not the installed one. To update, run it again. To uninstall, delete the binary. The Claude Code hooks run `lh` from `PATH`, so install it before `lh claude install`.

### Build from source

On other systems, or to build a checkout, run `scripts/install.sh`. It requires Zig 0.17.1 and [Bun](https://bun.sh), which builds the web pages. If the `zig` on `PATH` is another version and mise is installed, the script runs Zig 0.17.1 through mise.

```sh
scripts/install.sh                 # installs ~/.local/bin/lh
scripts/install.sh --prefix /usr/local
```

The script builds with `-Doptimize=ReleaseSafe`, prints `lh version`, and warns if `lh` on `PATH` is not the installed one. The Claude Code hooks run `lh` from `PATH`, so install it before `lh claude install`. To update, run the script again. To uninstall, delete the binary.

## Test

```sh
zig build test   # unit tests
zig build e2e    # runs lh against throwaway git repositories (E2E_KEEP=1 keeps them)
scripts/docker-test.sh   # e2e plus the risky safe-rm tests, in a throwaway container (or: e2e, isolated)
scripts/docker-test.sh --once   # the same, then delete the base image
scripts/docker-test.sh -v       # print each step, and every check with its command and output
scripts/docker-test.sh clean    # delete everything it made in Docker
scripts/docker-test.sh update <project>   # try this lh's `lh update` on a copy of a project, in the container
```

The e2e repositories live in `.zig-cache/e2e/`, not under `/tmp`, and `lh hook safe-rm` is only ever given paths inside them. `zig build e2e` refuses to run when a folder above them has `.localhub/`, so it never touches a real project. In a checkout that uses lh itself, run the e2e tests with `scripts/docker-test.sh e2e`.

`scripts/docker-test.sh update <project>` sends a copy of the project's `.git` and `.localhub/` (without its worktrees) into the container, runs `lh update` with the lh built here, and then commands that read the data. It shows whether a new version upgrades the project's data cleanly before you install it. The project itself is not changed. Each safe-rm check compares every file in the test tree before and after: a refusal must change nothing, and a deletion must remove exactly the expected path.

Tests that pass `/tmp`, `/` or system files to `lh hook safe-rm` are in `scripts/e2e-isolated.sh`. Run on your machine, it starts the container itself (`scripts/docker-test.sh isolated`). `scripts/docker-test.sh` builds lh for Linux, starts a container that mounts nothing from your machine, has no network, runs as a non-root user without extra privileges and has a read-only root, and sends lh and the e2e scripts into it through stdin. Every command meant for the container goes through `ctr` (`scripts/docker/container.sh`), which first checks inside the container that it is the test container (`/.dockerenv`, the marker `/etc/lh-test-container`, not root, read-only root) and stops the whole run if not. The container is removed at the end. The base image `lh-test-base` (Debian slim with git and sqlite3) is reused between runs; `--once` or `clean` deletes it. The `debian:trixie-slim` image it is built from is left in place. Run it after changing `safe_rm.zig`.

## Release

```sh
scripts/bump-version.sh patch      # or minor, major
```

The version is written only in `build.zig.zon`. The script must run on a clean `main`: it bumps the version, runs `zig build test` and `zig build`, checks `lh version`, commits `Release vX.Y.Z`, creates the tag `vX.Y.Z`, then pushes `main` and the tag to `origin`. If a step before the commit fails, `build.zig.zon` is put back. If the push fails, the commit and the tag stay, and the script prints the command to push them.

Pushing the tag runs `.github/workflows/release.yml`. It builds lh for `aarch64-macos` and `x86_64-linux-musl`, checks that `lh version` matches the tag, and creates a GitHub Release with `lh-<version>-<target>.tar.gz` and `SHA256SUMS`. To build the same files here:

```sh
scripts/package-release.sh <version> zig-out/dist   # e.g. 0.13.2
```

## Getting Started

```sh
cd your-project
lh init                            # creates .localhub/; the base branch is main or master
lh claude install                  # adds the skills and hooks for Claude Code to .claude/ (--global: ~/.claude/)
lh issue create "Add login page"   # creates issue #1; no branch yet
lh issue start 1                   # creates feature/issue-1-add-login-page from base_branch and switches to it
# ... edit files and commit ...
lh pr create                       # creates proposal #2 to merge the branch
lh pr approve 2
lh pr merge 2                      # merges the branch into its base, closes issue #1 and deletes the branch
```

A proposal asks to merge a branch, like a pull request on GitHub. Issues and proposals share their numbers, and `2.1` is the first comment of #2.

`lh issue start` refuses to run while tracked files have uncommitted changes, because it switches branches, and while an issue it depends on (`--depends`) is not closed. Run it again to switch back to the issue's newest branch, or with `--branch <name>` to make another. Use `--from <branch>` to start from another branch; `lh config set base_branch <branch>` changes the default. `--worktree` puts the branch in a git worktree under `.localhub/worktrees/` instead of switching, and prints its path. `lh issue link <id> <branch>` makes an existing branch a branch of the issue.

An issue may have a type: `bug`, `feature`, `refactor`, `docs`, `design`, `test`, `chore`, `research` or `appearance` (`lh issue --help` says what each means). Set it with `--type`, change it with `lh issue edit <id> --type <type>` (`""` for none), and list one type with `lh issue list --type <type>` (`none` for issues without one).

Labels group issues your own way, any number per issue. `lh issue edit <id> --add-label <name>` adds one (a new name makes a label with one of 16 colors; repeat the option for more), `--remove-label <name>` takes one off, `--label <name>` on `lh issue create` gives them at once, and `lh issue list --label a --label b` lists the issues that have all of them. `lh label` and Settings > Labels rename, recolor and delete them.

A large issue can be split into sub-issues: `lh issue edit <id> --parent 3` puts it under #3 (`""` for none), and `lh issue edit 3 --add-sub-issue 5,6` does the same from the parent's side. An issue has one parent; its page and `lh issue show` list the sub-issues with how many are closed. Nothing else follows from it, and a parent with sub-issues cannot be deleted.

Issues can be written as Markdown files: the first line `# Title` is the title, optional `type: bug`, `depends: 3,5`, `parent: 3` and `slug: <name>` lines may follow it, and the rest is the body. `lh issue create --file <path>` creates one, `lh issue import <file>...` one per file (`--dry-run` shows the ids and branches first).

## Web pages

`lh serve` shows every registered project in the browser, where you can read and change issues and proposals, review a proposal's changes and merge it.

![A proposal's conversation](docs/images/proposal.jpg)

![A proposal's changed files](docs/images/proposal-files.jpg)

## Files lh writes

`lh init` and `lh update` write only these files. Proposals also keep their commits in git under `refs/lh/`. `lh init --help` lists every file and check; `lh init --dry-run` and `lh update --dry-run` show what would change without writing anything.

| Path | What happens |
|---|---|
| `.localhub/` | config, issues, proposals, attached files, policy, the proposal template (`templates/proposal.md`, written only when missing), memory, desk files (`desk/`), worktrees. Its `.gitignore` is `*`, so it keeps itself out of git. lh does not write `.gitignore`, `.git/info/exclude` or the git config |
| `~/.config/localhub/config.json` | the project's path and name are added to the global config (`$XDG_CONFIG_HOME/localhub/` if set), which `lh serve` reads. The name is `repository_name` unless `--name <name>` gives another; a name that is the same in URLs as another project's is refused |

If `repository_name` in `.localhub/config` is not valid UTF-8, `lh update` replaces it with the directory name.

It also moves issues and reviews kept in files (`.localhub/issues/`, `.localhub/reviews/`) to the database. Issues keep their numbers, and the reviews of a branch become one proposal. The files go to `.localhub/backup/`.

`lh update` cleans up what older versions of lh wrote outside `.localhub/`, unless you edited it, and lists what it keeps:

- the slash commands `.claude/commands/lh-*.md` and the hook scripts in `.localhub/hooks/` are removed; `permission.log` moves to `.localhub/`
- the hooks that ran those scripts are taken out of `.claude/settings.local.json`; the file is removed if nothing else is left
- the `## localhub` section is taken out of `CLAUDE.local.md`; the file is removed if nothing else is left
- lh's lines are taken out of `.git/info/exclude`, each once no file it covers is left
- the worktrees in `.lh-worktrees/` move to `.localhub/worktrees/` with `git worktree move`. One that a run uses is moved by the next `lh update`

`lh init` and `lh update` tell you to run `lh claude install` while lh's hooks are in neither the project's settings nor yours, and `lh update` also when the installed hooks use the older command names.

`lh uninstall` takes the project out of the global config and cleans up what older versions wrote, as `lh update` does; `lh uninstall --dry-run` shows what it would do. `.localhub/` (issues, proposals, memory) is kept. `lh uninstall --purge` deletes it too, and refuses while `.localhub/worktrees/` has worktrees.

## Claude Code

`lh claude install` writes only to the project's `.claude/`. With `--global`, it writes only to `~/.claude/` (`$CLAUDE_CONFIG_DIR` if set), for all projects.

| What | `lh claude install` | `lh claude install --global` |
|---|---|---|
| skills `/lh-work`, `/lh-review`, `/lh-issue`, `/lh-status` | `.claude/skills/<name>/SKILL.md` | `~/.claude/skills/<name>/SKILL.md` |
| hooks and `Bash(lh:*)` | merged into `.claude/settings.local.json` | merged into `~/.claude/settings.json` |

- Other settings are kept. If the settings cannot be parsed, nothing is changed and lh's are written next to them with the `.lh-new` suffix.
- Hooks with the older command names, such as `lh session-start`, are replaced with `lh hook <name>`.
- Running it again replaces a file only if you have not edited it since lh wrote it. An edited one is kept, and the new version is written next to it with the `.lh-new` suffix. The hashes of what lh wrote are in `.localhub/installed-files`, or with `--global` in `claude-files` of the global config folder.
- The global skills have `disable-model-invocation: true`: they load only when you call them, so Claude does not load them in projects without lh.
- After a project install, lh prints the commands that keep its files out of git, to run if you need them. It does not run them:

  ```sh
  echo 'settings.local.json' >> .claude/.gitignore
  echo 'skills/lh-*' >> .claude/.gitignore
  # or, to keep all of .claude/ out of git
  echo '*' >> .claude/.gitignore
  ```

- `lh claude uninstall [--global]` takes out what lh added, from the same place: the skills you have not edited, and lh's hooks and `Bash(lh:*)`. A settings file left empty is removed.

The hooks are lh commands. Each one finds `.localhub/` by looking upward from the `cwd` in its input, and does nothing if there is none, so projects without lh are not affected. Their errors never block Claude Code. If `lh` is not on `PATH`, the hooks fail, and `check-deny` cannot check commands.

| Event | Command |
|---|---|
| `SessionStart` (`startup`, `resume`, `clear`, `compact`) | `lh hook session-start`: tells the session how to use lh, and the policy |
| `PostToolUse` (`Write`, `Edit`) | `lh hook track`: records the edited file |
| `PostToolUse`, `UserPromptSubmit` | `lh hook ask-watch`: tells the session about requests of `lh agent ask` |
| `Stop` | `lh hook flush`: records the edited files on the branch's issue |
| `PreToolUse` (`Bash`) | `lh hook check-deny`: denies destructive commands |
| `PermissionRequest` | `lh hook log-permission`: logs the prompt to `.localhub/permission.log` |

`lh hook session-start` gives at most 10,000 characters, Claude Code's limit. A policy that does not fit is cut, with a note to read all of it with `lh policy`.

## Usage

```
lh --root <path> <command> ...     Run the command on the project in that folder
lh init [name] [--name <name>] [--dry-run]   Set up localhub in this repository and register it
lh update [--name <name>] [--dry-run]        Bring .localhub/ up to date after upgrading lh, and register the project
lh uninstall [--dry-run] [--purge] Take the project out of the global config (--purge: delete .localhub/ too)
lh claude install [--global] [--dry-run]     Add the skills and hooks for Claude Code to .claude/ (--global: ~/.claude/)
lh claude uninstall [--global] [--dry-run]   Remove what lh claude install added
lh issue create <title> [--body <text>] [--depends <ids>] [--parent <id>] [--slug <slug>] [--type <type>] [--label <name>]...   Create issue (no branch)
lh issue create --file <path> [--depends <ids>] [--parent <id>] [--slug <slug>] [--type <type>] [--label <name>]...           Create issue from "# Title" + body
lh issue import [--dry-run] <file>...   Create one issue per Markdown file
lh issue start <id> [--branch <name>] [--from <branch>] [--worktree]   Create a branch for the issue and switch to it
lh issue link <id> <branch> [--base <branch>] / unlink <id> <branch>   Use an existing branch for the issue, or take it off
lh issue list [--state open|closed|all] [--type <type>] [--label <name>]... [--json|--web]   List issues ("waits for #N" while a dependency is open, "under #N" for a sub-issue)
lh issue block <id> <reason> / unblock <id>   Mark an open issue as blocked, or take the mark off
lh issue show <id> [--json|--web]  Show an issue with its comments, branches and events
lh issue edit <id> [--title <t>] [--body <text>] [--type <type>]   Change a text you wrote, or the type
lh issue edit <id> [--add-depends|--remove-depends <ids>] [--add-related|--remove-related <ids>]   Add or remove dependencies and related issues
lh issue edit <id> [--parent <id>] [--add-sub-issue|--remove-sub-issue <ids>]   Put the issue under another ("" for none), or others under it
lh issue edit <id> [--add-label|--remove-label <name>]...   Add labels (a new name makes one), or take them off
lh issue close <id> / reopen <id>  Close an issue, or open it again
lh issue delete <id>               Delete an issue you wrote
lh issue history <id>[.<n>]        Show the texts before each edit
lh pr create [--title <t>] [--body <text> | --file <path>] [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>] [--draft]
                                   Propose to merge the current branch
lh pr list [--state open|closed|all] [--json|--web]  List proposals with their verdict, unresolved comments and conflicts
lh pr ready <id> / draft <id>      Take the draft mark off an open proposal / put it on
lh pr edit <id> --branch <name>    Give an open proposal a branch, or another one after a rename
lh pr edit <id> --base <branch>    Merge an open proposal into another branch; its verdict no longer counts
lh pr diff <id> [--from <commit>] [--to <commit>]   Show the changes
lh pr approve <id> / request-changes <id>   Give a verdict on the newest commit
lh pr withdraw <id>                Take back the verdict on the newest commit
lh pr update <id>                  Merge the base branch into the branch; conflicts are left in its worktree
lh pr merge <id> [--squash] [--keep-open] [--keep-branch|--delete-branch]   Merge an approved proposal and close its issues
lh pr publish <id> [--base <branch>] [--draft]   Make an approved proposal a GitHub pull request with `gh`, to merge it there; --base: a remote branch to merge into; --draft: a draft pull request, also of a draft or unapproved proposal
lh sync                            Close the published proposals merged or closed on GitHub, and the issues they finish
lh pr link <id> <issue>... / unlink <id> <issue>...   Connect issues, or disconnect them
lh pr check <id>                   Run the triggers on proposal that match, on the newest commit
lh pr show|edit|close|reopen|delete|history <id> ...   As for issues, on a proposal
lh comment add <id> <text> [--at <path>[:<line>]] [--category <name>]   Add a comment
lh comment reply <id>.<n> <text>   Reply to a comment
lh comment edit <id>.<n> --body <text> / delete <id>.<n>   Change or delete a comment you wrote
lh comment resolve <id>.<n>... [--note <text>] / unresolve <id>.<n>...   Mark comments as handled, or open them again
lh comment react <id>[.<n>] <name> [--remove]   React: ok, not-sure, explain, what, done
lh agent ask <id> [<note>] / ask <id> --cancel   Ask an agent to look at an issue or a proposal, or take it back
lh agent wait [<id>...]            Wait until an agent is asked to look
lh attach <id> <file>... [--original]   Attach files
lh attach --delete <number>...     Delete files you attached (5 for /files/5/...)
lh command add <name> <command> [--description <text>] [--dir <path>] [--env-file <path>]... [--env <KEY=VALUE>]... [--shortcut]
                                   Name a command, such as `bun test`; also list, show, edit, remove
lh run <name>                      Run a command here; lh run list / show <run> / cancel <run>
lh trigger add <name> --on <event>... --command <name>... [--branch <pattern>]... [--path <pattern>]...
                                   Run commands on proposal, approved, merged or closed; also list, show, edit, remove
lh trigger require <name>... | --none   Replace the triggers that must pass before a merge
lh label list / rename <name> <new> / color <name> <color> / delete <name>   Manage the labels of issues
lh policy                          Show the rules for all work in the project
lh policy set <text> | --file <path>   Replace them
lh template proposal               Show the template that new proposals start from
lh template set proposal <text> | --file <path>   Replace it
lh memory add <pattern> [--context <ctx>]   Record pattern
lh memory search <query> [--json]  Search patterns
lh memory edit <id> [--pattern <text>] [--context <ctx>]   Change a pattern
lh memory list/forget              Manage patterns
lh desk list/show/add/edit/mkdir/mv/delete/search   Files of the project that are not committed, in .localhub/desk/
lh status [--json|--web]           Project overview
lh settings [--json]               Every setting at once: policy, proposal template, memory, commands, triggers, labels, config
lh serve [--port <n>] [--no-open] [--no-auth] [--quiet | --verbose]   Show and change the issues and proposals of every registered project in the browser (127.0.0.1 only; a token cookie unless --no-auth); prints a line for each change or failed request, none with --quiet, every request with --verbose
lh config get [<key>] / set <key> <value>   Show or change base_branch and other settings
lh guide [<topic>]                 How to use lh, task by task
lh hook generate hooks|skills      Print what lh claude install writes
lh hook safe-rm <path>...          Delete files/dirs inside the current directory or /tmp
                                   (never the current directory, its parents, .git or .localhub,
                                   except the files inside a worktree in .localhub/worktrees/)
```

The other hook commands (`lh hook session-start`, `track`, `flush`, `check-deny`, `log-permission`, `ask-watch`) are in "Claude Code" above; lh runs `lh hook run-job` for background jobs.

The older short forms still work, such as `lh show`, `lh reply`, `lh ask`, `lh proposal`, `lh install-claude` and the hook names without `lh hook` (`lh session-start`, `lh safe-rm`). `lh show` and the other shared verbs take both issues and proposals.

## Denied commands

The PreToolUse hook `lh hook check-deny` denies:

- `git reset --hard`, `git rebase`, `git branch -D`, `git commit --amend`, `git push --force` (and `+<refspec>`), `git clean -f`
- commands that discard changes: `git checkout -- <path>`, `git checkout .`, `git checkout --force`, `git switch --discard-changes`, `git restore` (except `--staged` alone)
- `rm -r` (use `lh hook safe-rm`), `chmod` other than `+x`, `chown`, `sudo`, `killall`, `pkill`
- piping into a shell (`curl ... | sh`)

The command is split the way a shell splits it, so extra spaces, `git -C <dir>`, `cd x;` prefixes, `$(...)`, `sh -c`, `eval`, `xargs` and `find -exec` do not hide a denied command. Heredoc bodies with a quoted delimiter are not checked, because they do not run. If the hook input cannot be read, the command is denied. Outside a localhub project, and if `lh` is not on `PATH`, nothing is checked.

This stops accidents, not a deliberate bypass: variables, shell or git aliases, and scripts written to a file are not followed.

Commands that only read take `--json`: status, settings, policy, template, config get, memory list/search, desk list/show/search, command list/show, trigger list/show, run list/show, label list, issue list/show/history, pr list/show/history. The JSON has the shape of the matching API of `lh serve`.

`lh guide` explains how to use lh task by task (setup, plan, work, review, parallel, tips, commands, settings, policy, remember, desk, safety, data, remove); `lh guide <topic>` shows one section. `lh <command> --help` (or `-h`, or `lh help <command>`) shows a command's help. If `--help` or `-h` appears anywhere in the arguments, the help is shown instead of running the command.

Project commands work from any subdirectory of the project.

See [INTERNALS.md](INTERNALS.md) for data layout, source structure, and design notes.

## License

[MIT](LICENSE)
