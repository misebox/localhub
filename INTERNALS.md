# Internals

## Data layout

```
.localhub/
├── local.git/              bare repo (remote "local")
├── config                  key=value settings
├── issues/{open,closed,blocked}/
│                           Markdown with YAML frontmatter
├── reviews/{active,done}/  per-review dirs with perspective files
├── memory/patterns.jsonl   learned patterns (JSONL)
├── tmp/                    lock files
└── cache/
```

## Source structure

```
src/
├── main.zig            entry point, subcommand routing
├── cmd/                one file per command
│   ├── init.zig
│   ├── update.zig
│   ├── issue.zig
│   ├── review.zig
│   ├── memory.zig
│   ├── status.zig
│   ├── generate.zig
│   ├── track.zig
│   ├── flush.zig
│   └── safe_rm.zig
├── lib/                shared utilities
│   ├── config.zig      key=value read/write
│   ├── exclude.zig     .git/info/exclude entries
│   ├── git.zig         git subprocess wrapper
│   ├── lock.zig        flock wrapper
│   └── paths.zig       .localhub/ path resolution
└── resources/          embedded templates (@embedFile)
    ├── hooks.json
    ├── check-deny.sh
    ├── log-permission.sh
    ├── lh-review.md
    ├── lh-issue.md
    ├── lh-status.md
    ├── lh-work.md
    └── claude-md-section.md
```

## Design notes

- All data access through `lh` — Claude Code never reads/writes `.localhub/` directly
- `flock` for atomic operations: ID generation, file moves, concurrent review writes
- Claude Code configs (hooks, slash commands, CLAUDE.local.md section) are embedded in the binary via `@embedFile`
- Nothing `lh` writes is committed: every path goes into `.git/info/exclude`, and `.gitignore` is left alone
- Project-scoped: one `.localhub/` per project, no global state
