# localhub

`lh` is a CLI tool that replicates GitHub's Issue/PR/Review workflow locally using a `.localhub/` directory. It acts as middleware between Claude Code and local data — all data access goes through `lh`, not direct file manipulation (same pattern as `gh` wrapping the GitHub API).

Built with Zig 0.15. Zero runtime dependencies.

## Install

Requires Zig 0.15.2.

```sh
zig build
# binary at zig-out/bin/lh
```

## Usage

```
lh init [name]                     Initialize .localhub/ with bare repo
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
lh generate hooks/commands/prompts Output Claude Code templates
```

## Data layout

```
.localhub/
├── local.git/              bare repo (remote "local")
├── config                  key=value settings
├── issues/{open,closed}/   Markdown with YAML frontmatter
├── reviews/{active,done}/  per-review dirs with perspective files
├── memory/patterns.jsonl   learned patterns (JSONL)
├── tmp/                    lock files
└── cache/
```

## Source structure

```
src/
├── main.zig          entry point, subcommand routing
├── cmd/              one file per command
│   ├── init.zig
│   ├── issue.zig
│   ├── review.zig
│   ├── memory.zig
│   ├── status.zig
│   └── generate.zig
├── lib/              shared utilities
│   ├── config.zig    key=value read/write
│   ├── git.zig       git subprocess wrapper
│   ├── lock.zig      flock wrapper
│   └── paths.zig     .localhub/ path resolution
└── resources/        embedded templates (@embedFile)
    ├── hooks.json
    ├── lh-review.md
    ├── lh-issue.md
    ├── lh-status.md
    └── claude-md-section.md
```

## Design notes

- All data access through `lh` — Claude Code never reads/writes `.localhub/` directly
- `flock` for atomic operations: ID generation, file moves, concurrent review writes
- Claude Code configs (hooks, slash commands, CLAUDE.md section) are embedded in the binary via `@embedFile`
- Project-scoped: one `.localhub/` per project, no global state
