# Internals

## Data layout

```
.localhub/
├── config                  key=value settings
├── lh.db                   issues, proposals, comments and events (tables in src/lib/schema.sql)
├── files/<SHA-256>         contents of attached files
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
│   ├── issue.zig       lh issue
│   ├── proposal.zig    lh proposal, lh pr
│   ├── item.zig        commands that take a number: edit, comment, resolve, close, ...
│   ├── show.zig        lh show
│   ├── attach.zig
│   ├── review_view.zig findings placed on diff lines; terminal and HTML output
│   ├── review_watch.zig hooks that tell a session its review was cancelled
│   ├── serve.zig       lh serve: HTTP on 127.0.0.1, Host check, token cookie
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
│   ├── app.zig         what item commands share: config, database, lock, author
│   ├── args.zig        options, and targets such as 13.2
│   ├── branches.zig    proposal branches: commits, following lines, merging
│   ├── cli.zig         stdout/stderr output, error exit
│   ├── config.zig      key=value read/write
│   ├── date.zig        local date from /etc/localtime
│   ├── db.zig          the database: open, transactions, queries
│   ├── db/             issues, proposals, comments and attachments, and their rules
│   ├── schema.sql      the tables
│   ├── media_types.zig media type of a file name
│   ├── commits.zig     commits read from git, and their table in the pages
│   ├── diff.zig        unified diff parser (files, hunks, line numbers)
│   ├── diff_html.zig   a parsed diff as HTML, for reviews and commits
│   ├── html.zig        escaping, page frame with the LocalHub bar, small Markdown renderer
│   ├── exclude.zig     .git/info/exclude entries
│   ├── files.zig       append, atomic write, optional read
│   ├── git.zig         git subprocess wrapper
│   ├── history.zig     issue event log, comments, timeline
│   ├── ids.zig         zero-padded issue/review ids
│   ├── issues.zig      issue file lookup
│   ├── lock.zig        flock wrapper
│   ├── paths.zig       project root lookup
│   └── refs.zig        issue#3 / review#2@branch:path:lines references
└── resources/          embedded templates (@embedFile)
    ├── hooks.json
    ├── check-deny.sh
    ├── log-permission.sh
    ├── lh-review.md
    ├── lh-issue.md
    ├── lh-status.md
    ├── lh-work.md
    ├── serve.css       styles of the lh serve pages
    └── claude-md-section.md
```

## Design notes

- All data access through `lh` — Claude Code never reads/writes `.localhub/` directly
- A command that changes issues or proposals holds the lh lock (`flock`) and one `BEGIN IMMEDIATE` transaction, git operations included (`App.begin`, `App.commit`)
- The rules of issues and proposals (who may edit, which state may follow which) are in `src/lib/db/`; a refused change is an error of `RuleError` with a message for the user
- A proposal's commits are read from git while it is a draft or open, and stored when it is merged or closed. Its head commits are kept as `refs/lh/<id>/<commit>`
- `lh pr merge` builds the merge with `git merge-tree --write-tree` (git 2.38 or later) and `git commit-tree`, touching no working tree, and stops on a conflict. Then it moves the base branch: with `git merge --ff-only` in the worktree where the base is checked out, else with `git update-ref` from the old value
- Claude Code configs (hooks, slash commands, CLAUDE.local.md section) are embedded in the binary via `@embedFile`
- Nothing `lh` writes is committed: every path goes into `.git/info/exclude`, and `.gitignore` is left alone
- Project-scoped: one `.localhub/` per project, no global state. Project commands change to the project root first, but git runs in the directory lh was started in, so in a git worktree inside the repository (one per agent, for example) branches and diffs are the worktree's while `.localhub/` is shared
- config and patterns.jsonl are replaced atomically
- The version lives only in `build.zig.zon`; `build.zig` passes it to the code as `build_options.version`
- `lh update` plans every change before writing, so `--dry-run` prints the same plan
- Issue frontmatter has `depends`, `branch` and `base`. `branch` and `base` stay empty until `lh issue start` or `lh issue link`; start uses a recorded `branch` before the `feature/issue-<file name>` default, and the Stop hook finds the issue of a branch by that field when the name is not `feature/issue-N-...`; `lh review start` diffs the working tree against the merge base of `base` (or base_branch) and HEAD
- `lh review-watch record` (PostToolUse on Bash) appends the review id from "Started review #N" to `.localhub/tmp/review-sessions/<session_id>`, and drops it on "Cancelled review #N". `lh review-watch check` (PreToolUse on every tool) drops finished reviews from that file and denies the call once when one of them has `verdict: cancelled`. Both ignore their own errors
- A review directory has `info` (frontmatter: `issue` (ids separated by spaces), `branch`, `head` (the commit at the start), `base`, `created`, and `merged` once merged), written by `lh review start` and changed by `lh review link`/`unlink`/`merge`; reviews made by older lh have none and belong to no issue. The issue is `--issue`, else the current branch's issue (`issues.findForBranch`), else none
- A finding's id is `<perspective>.<n>`, n counting from 1 in its perspective file; the files are only appended to, so ids do not change. A review's `resolved` file has one line per resolved finding, `<id>\t<date>\t<review it was resolved in>`, rewritten under the review's lock by `lh review resolve`/`unresolve`. Its `replies` file has `### <id> <date> <time>` sections, appended under the same lock by `lh review reply` and `resolve --note`; a text line starting with `### ` gets a leading space. `view.earlierOpen` gives the unresolved findings of lower-numbered reviews that share an issue with a review
- `lh review merge` needs `verdict: approve` and the branch still at `head`, with no uncommitted changes in its worktree. It builds the merge with `git merge-tree --write-tree` (git 2.38 or later) and `git commit-tree`, touching no working tree, and stops on a conflict. Then it moves the base branch: with `git merge --ff-only` in the worktree where the base is checked out (which must be clean), else with `git update-ref` from the old value. It records `merged` in each issue's log and closes the issues. `--delete-branch` removes the branch with `git update-ref -d <ref> <head>`, which works after `--squash` too, and only while the branch is still at `head`
- An issue's timeline (history.zig) merges its log (created, started, linked, blocked, unblocked, closed, merged, and review started, verdict, linked, unlinked) with its comments, the `### <date> <time>` sections `lh issue comment` appends. Issues and reviews from before the log get their creation from the `created:` dates. Comments are numbered in file order for `lh issue uncomment`
- References (refs.zig) such as `issue#3`, `review#2` and `review#2@main:src/a.zig:10-20` are links in the pages. A file reference without a branch takes the branch of the issue or review it is written in (the review's `branch:`, else its issue's), else the base branch. It links to `/blob/<branch>/<path>#L10-L20`, a path without the host. `lh serve` answers `/blob/` and `/tree/` by taking the longest leading part of the path that `git rev-parse` resolves to a commit as the branch, and reading the file with `git cat-file` or the directory with `git ls-tree`. `/commits/<branch>` lists the commits the base branch lacks, then the history they share, and `/commit/<hash>` shows a commit's diff against its first parent. A review page lists the commits from its base to its head; after a merge, from the merge commit's first parent. Branch names on the pages link to `/commits/<branch>`
- `### auto` sections in an issue are written by `lh flush`; `issue show` and the web page take them out (`issues.splitAuto`) and show the listed files once
- A perspective file holds one finding per `### <path>:<line>`, `### <path>` or `### (general)` heading; text before the first heading (written by older lh) is read as general findings, one per paragraph.
- `lh serve` builds each page from `.localhub/` per request, one request at a time, closing every connection after its response. `.localhub/tmp/serve` holds `<port> <token> <auth|open>`; the token is reused, and the last port tried first, so open pages survive a restart. Requests whose Host is not `127.0.0.1:<port>` or `localhost:<port>` get 403, against DNS rebinding. Unless `--no-auth`, pages need the cookie `lh_<port>=<token>` (HttpOnly, SameSite=Strict; the port is in the name because browsers share cookies between ports); `/auth/<token>?next=<path>` sets it and redirects (`next` is percent-encoded, so it can hold a query), and the URLs lh prints go through it. `/issues` and `/reviews` read their filters, sort and page from the query (`web.listQuery`; unknown values fall back to the defaults), and every link on them writes the query back. "Last updated" is the latest mtime of an issue's file and log, or of a review's files. Pages poll `/_state` (a hash of names, sizes and mtimes under issues/, issues/log/ and reviews/, and the config) every 2 seconds and reload when it changes. `--web` checks that the server answers before printing or opening a URL
- POSTs come from the pages' forms: `/reviews/<n>/merge`, `/reviews/<n>/verdict`, `/reviews/<n>/finding` (`lh review add`, with `--at <path>:<line>` from a diff line's "+"), `/reviews/<n>/resolve` (`lh review resolve`/`unresolve`) and `/reviews/<n>/reply` (`lh review reply`), both back to the page in `in`, at the finding (`#c<review>-<finding>`) or, after a resolve, at the next unresolved one, which the page sends as `next`, and `/issues/<n>/comment` (`serve.formAction` maps each to an lh command; nothing else is accepted). Each needs the cookie (unless `--no-auth`), `Sec-Fetch-Site: same-origin` (or, without it, an Origin of this server), and the form field `csrf`, a SHA-256 of the token that only this server's pages carry (`web.csrfToken`). The command runs as a child process in the project root, since lh commands exit on errors; then the server redirects to the page, or shows the command's output with 409. Pages do not reload themselves while a textarea has text or the merge form is open. Responses send `referrer-policy: same-origin`: links to other sites carry nothing, and form posts keep their Origin
- Markdown (html.zig) covers headings, paragraphs, lists, fenced and indented code, tables, inline code, bold, links and references. Fenced code with a language gets `data-lang`, and file pages a `data-lang` from the extension; the page script colors them with shiki's tokens, setting text and colors without innerHTML
- `.localhub/config` is read and rewritten only while holding `.localhub/tmp/config.lock` (issue create, review start, config set)
