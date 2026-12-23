# Internals

## Data layout

```
.localhub/
├── config                  key=value settings
├── lh.db                   issues, proposals, comments, events and attached files (tables in src/lib/schema/)
├── .gitignore              "*": keeps .localhub/ out of git
├── policy.md               rules for all work, given to each session by lh hook session-start
├── templates/proposal.md   the template that new proposals start from
├── memory/patterns.jsonl   learned patterns (JSONL)
├── scratch/                files of the project that are not committed (lh scratch), made on the first write
├── installed-files         SHA-256 of each file lh claude install last wrote, to detect user edits
├── permission.log          permission prompts, written by lh hook log-permission
├── logs/<name>/<run>.log   the last 1000 lines of each run; the newest 20 of a command
├── worktrees/<name>/       worktrees of lh issue start --worktree, and run-<n>/: detached
│                           worktrees where commands run, reused when idle
├── tmp/                    lock files, edited files, items and requests per session
└── cache/
```

Outside projects: `$XDG_CONFIG_HOME/localhub/` (else `~/.config/localhub/`) has `config.json` and `claude-files`, the hashes of what `lh claude install --global` wrote to `~/.claude/` (`$CLAUDE_CONFIG_DIR`).

## Source structure

```
src/
├── main.zig            entry point, subcommand routing, the older short forms as aliases
├── cmd/                one file per command
│   ├── init.zig
│   ├── update.zig
│   ├── legacy.zig      what update cleans up of older versions' files and worktrees
│   ├── uninstall.zig
│   ├── install_claude.zig  lh claude install, lh claude uninstall
│   ├── session_start.zig   hook that gives a session the usage and the policy
│   ├── issue.zig       lh issue
│   ├── proposal.zig    lh pr (also lh proposal)
│   ├── item.zig        commands that take a number: edit, close, lh comment, lh agent ask, ...
│   ├── show.zig        lh issue show, lh pr show
│   ├── print_json.zig  --json
│   ├── attach.zig
│   ├── wait.zig        lh agent wait
│   ├── ask_watch.zig   hook that tells a session about requests of lh agent ask
│   ├── serve.zig       lh serve: HTTP on 127.0.0.1, access checks, pages, attached files
│   ├── command.zig     lh command
│   ├── run.zig         lh run, and lh hook run-job, which runs a job in the background
│   ├── trigger.zig     lh trigger: list, show, add, edit, require, remove
│   ├── label.zig       lh label: rename, recolor and delete labels
│   ├── memory.zig
│   ├── policy.zig
│   ├── template.zig    lh template: show or replace the proposal template
│   ├── scratch.zig     lh scratch: list, show, add, edit, mkdir, mv, delete, search
│   ├── status.zig
│   ├── config.zig      lh config get/set
│   ├── guide.zig       lh guide (text in resources/guide.md)
│   ├── generate.zig
│   ├── track.zig
│   ├── flush.zig
│   ├── log_permission.zig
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
│   ├── project.zig     settings, branches, policy, templates, patterns
│   ├── global.zig      the registered projects and the global settings, outside any project
│   ├── conflicts.zig   showing and resolving conflicts
│   ├── commands.zig    commands, runs and triggers
│   ├── labels.zig      the labels of the project
│   ├── scratch.zig     the scratch files, and refusals that name the path
│   └── attachments.zig
├── lib/                shared utilities
│   ├── app.zig         what item commands share: config, database, lock, author
│   ├── args.zig        options, and targets such as 13.2
│   ├── branches.zig    proposal branches: commits, following lines, moving and deleting
│   ├── creating.zig    creating issues and proposals, for the CLI and the API
│   ├── merging.zig     merging a proposal, for the CLI and the API
│   ├── running.zig     running commands: jobs in their own process, worktrees, environment, logs
│   ├── cleaning.zig    lh run clean: ignored files of idle run worktrees, the cache
│   ├── triggering.zig  which triggers an event starts, the jobs they replace or wait for, new branch heads
│   ├── watch.zig       waiting for changes of files and folders: kqueue, inotify
│   ├── glob.zig        branch and path patterns, as in the paths of GitHub Actions
│   ├── conflicts.zig   conflicts of a merge, and its tree once they are resolved
│   ├── cli.zig         stdout/stderr output, error exit
│   ├── config.zig      key=value read/write, checked changes
│   ├── policy.zig      policy.md read/write
│   ├── templates.zig   templates/<kind>.md: the default text and the file
│   ├── text_file.zig   a Markdown file replaced as a whole under a lock, with a revision
│   ├── scratch.zig     scratch/: path checks, list, atomic writes, move, delete, search
│   ├── patterns.zig    patterns.jsonl: read, add, edit and forget under a lock, for the CLI and the API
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
│   ├── visit.zig       what lh issue show and lh pr show tell first: the request, changes since the last look
│   ├── sessions.zig    what each Claude Code session worked on and was told
│   ├── web.zig         the running lh serve, and --web
│   ├── global_config.zig  the global config: port and registered projects
│   ├── disk_usage.zig  the size of a project's .localhub/, its worktrees and cache
│   ├── claude.zig      the skills and hooks for Claude Code, where they go, merging settings
│   ├── hook.zig        hook input, and the project found from its cwd
│   ├── exclude.zig     .git/info/exclude entries
│   ├── files.zig       append, atomic write, optional read
│   ├── git.zig         git subprocess wrapper
│   ├── git_cache.zig   results of git commands that never change
│   ├── lock.zig        flock wrapper
│   └── paths.zig       project root lookup
└── resources/          embedded templates (@embedFile)
    ├── hooks.json          hooks and permission merged into the settings
    ├── skills/lh-*.md      bodies of the skills; frontmatter is added in claude.zig
    ├── session-start.md    the usage that lh hook session-start gives
    └── guide.md
web/
├── src/                the pages (Solid, TypeScript)
└── mock/               the API over data in memory, for `bun run dev` and the tests
```

## Design notes

- All data access through `lh` — Claude Code never reads/writes `.localhub/` directly, except in the worktrees in `.localhub/worktrees/`
- Only `src/lib/db.zig` and `src/lib/db/` read and write the database
- A command that changes issues or proposals holds the lh lock (`flock`) and one `BEGIN IMMEDIATE` transaction, git operations included (`App.begin`, `App.commit`)
- The rules of issues and proposals (who may edit, which state may follow which) are in `src/lib/db/`; a refused change is an error of `RuleError` with a message for the user. Code that the API uses must refuse this way: `App.fail` ends the process
- A proposal's commits are read from git while it is open, and stored when it is closed, merged or not. Its head commits are kept as `refs/lh/<id>/<commit>`
- A merge is built with `git merge-tree --write-tree` (git 2.38 or later) and `git commit-tree`, touching no working tree, and stops on a conflict. Then it moves the base branch: with `git merge --ff-only` in the worktree where the base is checked out, else with `git update-ref` from the old value
- Conflicts are shown with `git merge-file --object-id` (git 2.43 or later). A resolution is written as a tree through a temporary index in `.localhub/tmp/`, and becomes a merge commit on the proposal's branch
- The files for Claude Code (hooks, skills, the usage of lh hook session-start) are embedded in the binary via `@embedFile`
- Hooks read their input first and find the project from its `cwd` (`src/lib/hook.zig`); outside a project they return before doing anything. Except check-deny, which denies when it cannot check, they ignore their errors
- `zig build` builds the pages with Bun (`scripts/build-web.sh`) and embeds `index.html`, `app.js` and `app.css`. It runs again only when a file it read has changed
- `lh init` and `lh update` write only in `.localhub/`, whose `.gitignore` is `*`. lh writes no `.gitignore`, `.git/info/exclude` or git config
- One `.localhub/` per project. Project commands change to the project root first, but git runs in the directory lh was started in, so in a git worktree inside the repository (one per agent, for example) branches and diffs are the worktree's while `.localhub/` is shared. `--root <path>` makes that folder both the project root and the directory git runs in
- The only state outside projects is the global config `$XDG_CONFIG_HOME/localhub/config.json` (else `~/.config/localhub/`): the port and the registered projects (`src/lib/global_config.zig`). `lh init`, `lh update` and `lh uninstall` change it, and so do the dashboard and Global Settings. A change holds a nonblocking flock on `config.lock` beside it, reads, changes, and writes a temporary file that is renamed over the config; a held lock is an error, not a wait
- config, policy.md, templates/ and patterns.jsonl are replaced atomically
- A scratch path is refused when it is absolute or has an empty, `.` or `..` part or a NUL, and when the nearest part of it that exists resolves (symlinks followed) outside the real path of `.localhub/scratch/`. Files are written to a temporary file, then linked (a new file, never over another) or renamed (a replacement) into place; `mv` uses `renamePreserve`, which never moves over another
- The version lives only in `build.zig.zon`; `build.zig` passes it to the code as `build_options.version`
- `lh update` and `lh claude install` plan every change before writing, so `--dry-run` prints the same plan
- A request to an agent is an `asked` event with no `ask_cancelled` or `seen` after it. `lh issue show` or `lh pr show` run by an agent adds `seen` and keeps the time in `visits`, in one transaction
- Commands on issues and proposals note the items they are about in `.localhub/tmp/ask-sessions/<session_id>`, with the id from `CLAUDE_CODE_SESSION_ID`. `lh hook ask-watch` gets the same id in the hook input, and notes there which requests it told the session about. It ignores its own errors
- `lh agent wait` reads the database every second
- `lh serve` has a watcher (`src/lib/watch.zig`: kqueue on macOS, inotify on Linux) on the global config, each project's `.localhub/` (the database, config, policy, `memory/`, the top of `scratch/`) and the branches in its git common dir (`refs/heads/` and the folders under it, `packed-refs`, `reftable/`). Each watch has a tag: the global config, or the data or the branches of one project. After a change it waits 0.2 seconds for more, then looks only at what changed: a change of branches compares the heads, starts triggers and watches new folders of branches; a change of data only hashes the files again. Either way it makes the revision anew. Only starting triggers holds the server's lock, as it goes into the project's folder; requests are answered meanwhile. At the start, when the global config changes, and every 60 seconds it watches everything again and looks at every project. It looks every 2 seconds at a project it cannot watch (another OS, the limit of open files)
- A look keeps the heads in `branch_heads`. A head that moved starts the triggers on `proposal` for the branch's open proposal, a draft or not. The first look, with no heads kept, only keeps them. A look that finds no moved head writes nothing, so it does not wake the watcher again. The other events start triggers where they happen: `lh pr` and the API
- A trigger has one or more events (`trigger_events`); a job keeps the one event it ran on, and a proposal shows the newest job of each trigger and event
- The triggers required to merge are chosen in the merge settings (`lh trigger require`, Settings > General) but kept as `is_required` on each trigger, so a rename keeps it; a trigger whose events lose `proposal` loses it
- A job keeps its own list of commands (`job_commands`), so a change to its trigger does not change a job that runs or waits. The paths of a trigger are matched against `git diff --name-only --no-renames`, so a renamed file counts by both names
- `lh serve` has a task for each connection and closes it after the response. Requests are answered one at a time, as the user and never as an agent, each with its own database connection
- After the response, a request that is not GET or HEAD, or that failed, goes into a ring of the newest 1000 entries in memory (`src/lib/activity.zig`, with its own lock) for `/api/activity`, and unless `--quiet` its line goes to stdout in one write
- One `lh serve` serves every registered project: `/api/projects/<name>/…` and `/projects/<name>/…` find the project's folder in the global config, change to it, and answer as a command run there would. Markdown and attachment URLs get the `/projects/<name>` prefix (`App.base`). git results are cached per project root
- `$XDG_STATE_HOME/localhub/serve` (else `~/.local/state/localhub/serve`) holds `<port> <token> <auth|open>`; the token is reused, and the last port tried first, so open pages survive a restart. A port that is taken falls back to a free one unless `--port` or `strict_port` asks for that port
- Requests whose Host is not `127.0.0.1:<port>` or `localhost:<port>` get 403, against DNS rebinding. Unless `--no-auth`, they need the cookie `lh_<port>=<token>` (HttpOnly, SameSite=Strict; the port is in the name because browsers share cookies between ports). `/auth/<token>?next=<path>` sets it and redirects, and the URLs lh prints go through it. Requests that change something also need an Origin of this server and, if it is sent, `Sec-Fetch-Site: same-origin`
- The pages have a Content-Security-Policy that allows scripts only from this server. Attached files are sent with `sandbox`, except PDFs, whose viewer does not work in it
- The pages ask `/api/revision` every 2 seconds and read their data again when it changes: a hash of the global config and, for each project, of the size and time of the database, the config, the policy and the patterns, and of the branches. Each look of the watcher makes it; a request only reads it
- `.localhub/config` is read and rewritten only while holding `.localhub/tmp/config.lock` (config set, the settings page, update)
