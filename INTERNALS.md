# Internals

## Data layout

```
.localhub/
├── config                  key=value settings
├── lh.db                   issues, proposals, comments, events and attached files (tables in src/lib/schema/)
├── policy.md               rules for all work, imported by CLAUDE.local.md
├── memory/patterns.jsonl   learned patterns (JSONL)
├── hooks/                  hook scripts registered in .claude/settings.local.json
├── installed-files         SHA-256 of each file lh last wrote, to detect user edits
├── logs/<name>/<run>.log   the last 1000 lines of each run; the newest 20 of a command
├── tmp/                    lock files, edited files, items and requests per session
└── cache/
.lh-worktrees/run-<n>/      detached worktrees where commands run, reused when idle
```

## Source structure

```
src/
├── main.zig            entry point, subcommand routing
├── cmd/                one file per command
│   ├── init.zig
│   ├── update.zig
│   ├── uninstall.zig
│   ├── issue.zig       lh issue
│   ├── proposal.zig    lh proposal, lh pr
│   ├── item.zig        commands that take a number: edit, comment, resolve, close, ...
│   ├── show.zig        lh show
│   ├── print_json.zig  --json
│   ├── attach.zig
│   ├── wait.zig        lh wait
│   ├── ask_watch.zig   hook that tells a session about requests of lh ask
│   ├── serve.zig       lh serve: HTTP on 127.0.0.1, access checks, pages, attached files
│   ├── command.zig     lh command
│   ├── run.zig         lh run, and lh run-job, which runs a job in the background
│   ├── trigger.zig     lh trigger: Proposal Check and After Merge
│   ├── label.zig       lh label: rename, recolor and delete labels
│   ├── memory.zig
│   ├── policy.zig
│   ├── status.zig
│   ├── config.zig      lh config get/set
│   ├── guide.zig       lh guide (text in resources/guide.md)
│   ├── generate.zig
│   ├── track.zig
│   ├── flush.zig
│   ├── safe_rm.zig
│   └── check_deny.zig  shell splitting and deny rules for the PreToolUse hook
├── api/                the JSON under /api/ (docs/design.md), also printed by --json
│   ├── router.zig      paths, request bodies, error codes
│   ├── context.zig     what the answers are made from; looks up commits and files
│   ├── query.zig       the part of a URL after "?"
│   ├── items.zig       one issue or proposal
│   ├── lists.zig       filtered, sorted lists in pages
│   ├── diffs.zig       diffs with highlighted lines
│   ├── repository.zig  commits, directories, files
│   ├── project.zig     settings, branches, policy, patterns
│   ├── global.zig      the registered projects and the global settings, outside any project
│   ├── conflicts.zig   showing and resolving conflicts
│   ├── commands.zig    commands, runs and triggers
│   ├── labels.zig      the labels of the project
│   └── attachments.zig
├── lib/                shared utilities
│   ├── app.zig         what item commands share: config, database, lock, author
│   ├── args.zig        options, and targets such as 13.2
│   ├── branches.zig    proposal branches: commits, following lines, moving and deleting
│   ├── creating.zig    creating issues and proposals, for the CLI and the API
│   ├── merging.zig     merging a proposal, for the CLI and the API
│   ├── running.zig     running commands: jobs in their own process, worktrees, environment, logs
│   ├── conflicts.zig   conflicts of a merge, and its tree once they are resolved
│   ├── cli.zig         stdout/stderr output, error exit
│   ├── config.zig      key=value read/write, checked changes
│   ├── policy.zig      policy.md read/write
│   ├── patterns.zig    patterns.jsonl read
│   ├── date.zig        local date from /etc/localtime, UTC
│   ├── db.zig          the database: open, transactions, queries
│   ├── db/             issues, labels, proposals, comments, attachments, commands and jobs, and their rules
│   ├── schema/         the tables: 1.sql, and what each later version adds
│   ├── migrate.zig     moves issues and reviews from files to the database
│   ├── migrate/        readers of those files
│   ├── media_types.zig media type of a file name
│   ├── commits.zig     commits read from git
│   ├── diff.zig        unified diff parser (files, hunks, line numbers)
│   ├── json.zig        values as the JSON of the API
│   ├── markdown.zig    Markdown as HTML
│   ├── highlight.zig   code as HTML with highlighted tokens
│   ├── refs.zig        #3, #3.2 and @branch:path:line references; percent-encoding
│   ├── visit.zig       what lh show tells first: the request, changes since the last look
│   ├── sessions.zig    what each Claude Code session worked on and was told
│   ├── web.zig         the running lh serve, and --web
│   ├── global_config.zig  the global config: port and registered projects
│   ├── exclude.zig     .git/info/exclude entries
│   ├── files.zig       append, atomic write, optional read
│   ├── git.zig         git subprocess wrapper
│   ├── git_cache.zig   results of git commands that never change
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
web/
├── src/                the pages (Solid, TypeScript)
└── mock/               the API over data in memory, for `bun run dev` and the tests
```

## Design notes

- All data access through `lh` — Claude Code never reads/writes `.localhub/` directly
- A command that changes issues or proposals holds the lh lock (`flock`) and one `BEGIN IMMEDIATE` transaction, git operations included (`App.begin`, `App.commit`)
- The rules of issues and proposals (who may edit, which state may follow which) are in `src/lib/db/`; a refused change is an error of `RuleError` with a message for the user. Code that the API uses must refuse this way: `App.fail` ends the process
- A proposal's commits are read from git while it is a draft or open, and stored when it is merged or closed. Its head commits are kept as `refs/lh/<id>/<commit>`
- A merge is built with `git merge-tree --write-tree` (git 2.38 or later) and `git commit-tree`, touching no working tree, and stops on a conflict. Then it moves the base branch: with `git merge --ff-only` in the worktree where the base is checked out, else with `git update-ref` from the old value
- Conflicts are shown with `git merge-file --object-id` (git 2.43 or later). A resolution is written as a tree through a temporary index in `.localhub/tmp/`, and becomes a merge commit on the proposal's branch
- Claude Code configs (hooks, slash commands, CLAUDE.local.md section) are embedded in the binary via `@embedFile`
- `zig build` builds the pages with Bun (`scripts/build-web.sh`) and embeds `index.html`, `app.js` and `app.css`. It runs again only when a file it read has changed
- Nothing `lh` writes is committed: every path goes into `.git/info/exclude`, and `.gitignore` is left alone
- One `.localhub/` per project. Project commands change to the project root first, but git runs in the directory lh was started in, so in a git worktree inside the repository (one per agent, for example) branches and diffs are the worktree's while `.localhub/` is shared. `--root <path>` makes that folder both the project root and the directory git runs in
- The only state outside projects is the global config `$XDG_CONFIG_HOME/localhub/config.json` (else `~/.config/localhub/`): the port and the registered projects (`src/lib/global_config.zig`). `lh init`, `lh update` and `lh uninstall` change it, and so do the dashboard and Global Settings. A change holds a nonblocking flock on `config.lock` beside it, reads, changes, and writes a temporary file that is renamed over the config; a held lock is an error, not a wait
- config, policy.md and patterns.jsonl are replaced atomically
- The version lives only in `build.zig.zon`; `build.zig` passes it to the code as `build_options.version`
- `lh update` plans every change before writing, so `--dry-run` prints the same plan
- A request to an agent is an `asked` event with no `ask_cancelled` or `seen` after it. `lh show` run by an agent adds `seen` and keeps the time in `visits`, in one transaction
- Commands on issues and proposals note the items they are about in `.localhub/tmp/ask-sessions/<session_id>`, with the id from `CLAUDE_CODE_SESSION_ID`. `lh ask-watch` gets the same id in the hook input, and notes there which requests it told the session about. It ignores its own errors
- `lh wait` reads the database every second
- `lh serve` has a task for each connection and closes it after the response. Requests are answered one at a time, as the user and never as an agent, each with its own database connection
- One `lh serve` serves every registered project: `/api/projects/<name>/…` and `/projects/<name>/…` find the project's folder in the global config, change to it, and answer as a command run there would. Markdown and attachment URLs get the `/projects/<name>` prefix (`App.base`). git results are cached per project root
- `$XDG_STATE_HOME/localhub/serve` (else `~/.local/state/localhub/serve`) holds `<port> <token> <auth|open>`; the token is reused, and the last port tried first, so open pages survive a restart. A port that is taken falls back to a free one unless `--port` or `strict_port` asks for that port
- Requests whose Host is not `127.0.0.1:<port>` or `localhost:<port>` get 403, against DNS rebinding. Unless `--no-auth`, they need the cookie `lh_<port>=<token>` (HttpOnly, SameSite=Strict; the port is in the name because browsers share cookies between ports). `/auth/<token>?next=<path>` sets it and redirects, and the URLs lh prints go through it. Requests that change something also need an Origin of this server and, if it is sent, `Sec-Fetch-Site: same-origin`
- The pages have a Content-Security-Policy that allows scripts only from this server. Attached files are sent with `sandbox`, except PDFs, whose viewer does not work in it
- The pages ask `/api/revision` every 2 seconds and read their data again when it changes: a hash of the global config and, for each project, of the size and time of the database, the config, the policy and the patterns, and of the branches
- `.localhub/config` is read and rewritten only while holding `.localhub/tmp/config.lock` (config set, the settings page, update)
