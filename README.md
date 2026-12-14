# localhub

`lh` is a CLI tool that replicates GitHub's Issue/PR/Review workflow locally using a `.localhub/` directory. It acts as middleware between Claude Code and local data — all data access goes through `lh`, not direct file manipulation (same pattern as `gh` wrapping the GitHub API).

Built with Zig 0.15. Zero runtime dependencies.

## Install

Requires Zig 0.15.2.

```sh
zig build
# binary at zig-out/bin/lh
```

## Getting Started

```sh
cd your-project
lh init                            # creates .localhub/, bare repo, hooks, commands
lh issue create "Add login page"   # creates issue #001 + switches to feature/issue-001-add-login-page
# ... edit files ...
lh review start --issue 1          # open a review for the issue
lh issue close 1                   # done
```

## Files lh writes

`lh init` and `lh update` write only these files. All of them are added to `.git/info/exclude`, so none are committed and `.gitignore` is not changed.

| Path | What happens |
|---|---|
| `.localhub/` | issues, reviews, memory, bare repo, hook scripts |
| `.claude/settings.local.json` | lh hooks and `Bash(lh:*)` are merged in; other settings are kept. If the file cannot be parsed, it is left as is and `settings.local.json.lh-new` is written |
| `.claude/commands/lh-*.md` | slash commands, overwritten on every update |
| `CLAUDE.local.md` | a `## localhub` section is appended if missing |
| `.git/info/exclude` | the paths above are appended if missing |

## Usage

```
lh init [name]                     Initialize .localhub/ with bare repo
lh update                          Refresh hooks, commands, and CLAUDE.local.md
lh issue create <title>            Create issue + branch
lh issue list [--all]              List issues
lh issue show <id>                 Show issue
lh issue close <id>                Close issue
lh issue comment <id> <msg>        Add comment
lh review start [--issue <id>]     Start review (saves diff)
lh review add <id> <persp> <msg>   Add finding (concurrent-safe)
lh review verdict <id> <verdict>   Set verdict
lh review list/show/diff           View reviews
lh memory add <pattern> [--context <ctx>]   Record pattern
lh memory search <query>           Search patterns
lh memory list/forget              Manage patterns
lh status                          Project overview
lh track <file>                    Record an edited file path
lh flush                           Write edit summary to current issue
lh generate hooks/commands/prompts Output Claude Code templates
lh safe-rm <path>...               Safely delete files/dirs within project
```

See [INTERNALS.md](INTERNALS.md) for data layout, source structure, and design notes.
