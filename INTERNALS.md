# Internals

## Data layout

```
.localhub/
├── config                  key=value settings (base_branch, next ids)
├── issues/{open,closed,blocked}/
│                           Markdown with YAML frontmatter
├── reviews/{active,done}/  per-review dirs with perspective files
├── memory/patterns.jsonl   learned patterns (JSONL)
├── hooks/                  hook scripts registered in .claude/settings.local.json
├── installed-files         SHA-256 of each file lh last wrote, to detect user edits
├── tmp/                    lock files, edited files, reviews started per session
└── cache/
```

## Source structure

```
src/
├── main.zig            entry point, subcommand routing
├── cmd/                one file per command
│   ├── init.zig
│   ├── update.zig
│   ├── uninstall.zig
│   ├── issue.zig
│   ├── review.zig
│   ├── review_view.zig findings placed on diff lines; terminal and HTML output
│   ├── review_watch.zig hooks that tell a session its review was cancelled
│   ├── serve.zig       lh serve: HTTP on 127.0.0.1 with a token in every URL
│   ├── web.zig         the pages lh serve builds; --web opens one
│   ├── memory.zig
│   ├── status.zig
│   ├── config.zig      lh config get/set
│   ├── guide.zig       lh guide (text in resources/guide.md)
│   ├── generate.zig
│   ├── track.zig
│   ├── flush.zig
│   ├── safe_rm.zig
│   └── check_deny.zig  shell splitting and deny rules for the PreToolUse hook
├── lib/                shared utilities
│   ├── cli.zig         stdout/stderr output, error exit
│   ├── config.zig      key=value read/write
│   ├── date.zig        local date from /etc/localtime
│   ├── diff.zig        unified diff parser (files, hunks, line numbers)
│   ├── html.zig        escaping, page frame with the LocalHub bar, small Markdown renderer
│   ├── exclude.zig     .git/info/exclude entries
│   ├── files.zig       append, atomic write, optional read
│   ├── git.zig         git subprocess wrapper
│   ├── ids.zig         zero-padded issue/review ids
│   ├── issues.zig      issue file lookup
│   ├── lock.zig        flock wrapper
│   └── paths.zig       project root lookup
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
- Project-scoped: one `.localhub/` per project, no global state. Project commands change to the project root first, but git runs in the directory lh was started in, so in a git worktree inside the repository (one per agent, for example) branches and diffs are the worktree's while `.localhub/` is shared
- Existing data is never overwritten: issue files and review directories are created exclusively, and config and patterns.jsonl are replaced atomically
- The version lives only in `build.zig.zon`; `build.zig` passes it to the code as `build_options.version`
- `lh update` plans every change before writing, so `--dry-run` prints the same plan
- Issue frontmatter has `depends`, `branch` and `base`. `branch` and `base` stay empty until `lh issue start` or `lh issue link`; start uses a recorded `branch` before the `feature/issue-<file name>` default, and the Stop hook finds the issue of a branch by that field when the name is not `feature/issue-N-...`; `lh review start` diffs the working tree against the merge base of `base` (or base_branch) and HEAD
- `lh review-watch record` (PostToolUse on Bash) appends the review id from "Started review #N" to `.localhub/tmp/review-sessions/<session_id>`, and drops it on "Cancelled review #N". `lh review-watch check` (PreToolUse on every tool) drops finished reviews from that file and denies the call once when one of them has `verdict: cancelled`. Both ignore their own errors
- A review directory has `info` (frontmatter: `issue`, `base`, `created`), written by `lh review start`; reviews made by older lh have none and belong to no issue. The issue is `--issue`, else the current branch's issue (`issues.findForBranch`), else none
- `### auto` sections in an issue are written by `lh flush`; `issue show` and the web page take them out (`issues.splitAuto`) and show the listed files once
- A perspective file holds one finding per `### <path>:<line>`, `### <path>` or `### (general)` heading; text before the first heading (written by older lh) is read as general findings, one per paragraph.
- `lh serve` builds each page from `.localhub/` per request, one request at a time, closing every connection after its response. `.localhub/tmp/serve` holds `<port> <token>`; the token is reused, and the last port tried first, so open pages survive a restart. Pages poll `_state` (a hash of names, sizes and mtimes under issues/ and reviews/, and the config) every 2 seconds and reload when it changes. Responses send `referrer-policy: no-referrer` so links to other sites do not carry the token. `--web` checks that the server answers before printing or opening a URL
- `.localhub/config` is read and rewritten only while holding `.localhub/tmp/config.lock` (issue create, review start, config set)
