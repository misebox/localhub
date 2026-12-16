//! Moves the issues and reviews that older versions of lh kept in files to the
//! database. Reviews of the same branch become one proposal.

const std = @import("std");
const Io = std.Io;
const app_mod = @import("app.zig");
const branches = @import("branches.zig");
const cli = @import("cli.zig");
const config_mod = @import("config.zig");
const date = @import("date.zig");
const db_mod = @import("db.zig");
const files = @import("files.zig");
const git = @import("git.zig");
const history = @import("history.zig");
const issue_files = @import("issues.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");
const reviews_mod = @import("../cmd/review_view.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;
const Review = reviews_mod.Review;
const import = db_mod.import;
const items = db_mod.items;

const lh = paths.localhub_dir;
const issues_dir = lh ++ "/issues";
const reviews_dir = lh ++ "/reviews";
const backup_dir = lh ++ "/backup";
const new_db_path = db_mod.db_path ++ ".new";
const max_patch_size = 64 << 20;

/// Whether the project still has its issues and reviews in files.
pub fn isNeeded(io: Io) bool {
    return files.exists(io, issues_dir) or files.exists(io, reviews_dir);
}

/// Makes the database and moves the files to `.localhub/backup/`. With
/// `is_dry_run`, does the same in memory and changes nothing. Fails with
/// `OtherData` if there is a database that was not made from these files.
pub fn run(gpa: Allocator, io: Io, home: ?[]const u8, is_dry_run: bool) !import.Counts {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var lock: ?lock_mod.Lock = if (is_dry_run) null else try .acquire(io, app_mod.lock_path);
    defer if (lock) |*held| held.release();
    const config = try config_mod.read(arena, io, config_mod.path);
    const old_issues = try readIssues(arena, io);
    const old_reviews = try reviews_mod.loadAll(arena, io);

    // An earlier run may have stopped after it made the database.
    const has_db = try hasDatabase(io);
    const is_trial = is_dry_run or has_db;
    if (!is_trial) try deleteNewDb(io);
    errdefer if (!is_trial) deleteNewDb(io) catch {};
    const counts = blk: {
        var db: Db = try .open(gpa, if (is_trial) ":memory:" else new_db_path);
        defer db.close();
        var migration: Migration = .{
            .arena = arena,
            .io = io,
            .db = &db,
            .user = .{ .kind = .human, .name = try app_mod.findUserName(arena, io, home) },
            .base_branch = if (config.base_branch.len > 0) config.base_branch else "main",
            .issues = old_issues,
            .is_trial = is_trial,
        };
        try db.begin();
        errdefer db.rollback();
        for (old_issues) |issue| try migration.addIssue(issue);
        for (old_issues) |issue| try migration.addDependencies(issue);
        const last_issue = if (old_issues.len > 0) old_issues[old_issues.len - 1].id else 0;
        try migration.addProposals(old_reviews, @max(config.next_issue_id orelse 1, last_issue + 1));
        try import.setUpdatedTimes(&db);
        try db.commit();

        const counts = try import.count(&db, arena);
        const is_complete = counts.issues == old_issues.len and counts.reviews == old_reviews.len and
            counts.comments == migration.comment_count;
        if (!is_complete or !try import.isIntact(&db, arena)) return error.IncompleteDatabase;
        if (has_db) {
            var existing: Db = try .open(gpa, db_mod.db_path);
            defer existing.close();
            if (!try import.hasItemsOf(&existing, &db, arena)) return error.OtherData;
        }
        break :blk counts;
    };
    if (is_dry_run) return counts;

    const cwd = Io.Dir.cwd();
    if (!has_db) try cwd.rename(new_db_path, cwd, db_mod.db_path, io);
    try moveFiles(arena, io);
    try dropNextIds(arena, io);
    return counts;
}

fn deleteNewDb(io: Io) !void {
    for ([_][]const u8{ new_db_path, new_db_path ++ "-journal" }) |path| {
        Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
}

/// Whether there is a database that is not just an empty file.
fn hasDatabase(io: Io) !bool {
    const stat = Io.Dir.cwd().statFile(io, db_mod.db_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return stat.size > 0;
}

/// Issues go last: if this stops halfway, they can still be compared with the
/// database, while reviews need the issues for that.
fn moveFiles(arena: Allocator, io: Io) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, backup_dir);
    for ([_][]const u8{ "reviews", "issues" }) |name| {
        const from = try std.fs.path.join(arena, &.{ lh, name });
        if (!files.exists(io, from)) continue;
        var to = try std.fs.path.join(arena, &.{ backup_dir, name });
        var n: u32 = 2;
        while (files.exists(io, to)) : (n += 1) to = try std.fmt.allocPrint(arena, "{s}/{s}-{d}", .{ backup_dir, name, n });
        try cwd.rename(from, cwd, to, io);
    }
}

/// The database counts the numbers now.
fn dropNextIds(arena: Allocator, io: Io) !void {
    var lock: lock_mod.Lock = try .acquire(io, config_mod.lock_path);
    defer lock.release();
    var config = try config_mod.read(arena, io, config_mod.path);
    config.next_issue_id = null;
    config.next_review_id = null;
    try config_mod.write(io, config_mod.path, config);
}

// ---- Issue files ----

const OldIssue = struct {
    id: u32,
    status: items.State,
    slug: []const u8,
    title: []const u8,
    body: []const u8,
    branch: []const u8,
    base: []const u8,
    /// As in the file: "001, 002".
    depends: []const u8,
    /// Local time.
    created: ?[]const u8,
    /// UTC.
    updated: []const u8,
    events: []const history.Event,
    comments: []const history.Comment,
    edited_files: []const []const u8,
};

/// In the order of their numbers.
fn readIssues(arena: Allocator, io: Io) ![]OldIssue {
    var list: std.ArrayList(OldIssue) = .empty;
    const places = [_]struct { []const u8, items.State }{
        .{ issue_files.open_dir, .open }, .{ issue_files.blocked_dir, .blocked }, .{ issue_files.closed_dir, .closed },
    };
    for (places) |place| {
        var dir = Io.Dir.cwd().openDir(io, place[0], .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer dir.close(io);
        var iterator = dir.iterate();
        while (try iterator.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            const name = try arena.dupe(u8, entry.name[0 .. entry.name.len - ".md".len]);
            const dash = std.mem.findScalar(u8, name, '-') orelse continue;
            const id = std.fmt.parseInt(u32, name[0..dash], 10) catch continue;
            const content = try dir.readFileAlloc(io, entry.name, arena, .limited(16 << 20));
            const stat = try dir.statFile(io, entry.name, .{});
            const parts = try issue_files.splitAuto(arena, content);
            const text = try history.splitComments(arena, parts.text);
            const title = issue_files.frontmatterField(content, "title") orelse "";
            try list.append(arena, .{
                .id = id,
                .status = place[1],
                .slug = name[dash + 1 ..],
                .title = if (title.len > 0) title else name,
                .body = descriptionOf(text.head),
                .branch = issue_files.frontmatterField(content, "branch") orelse "",
                .base = issue_files.frontmatterField(content, "base") orelse "",
                .depends = issue_files.frontmatterField(content, "depends") orelse "",
                .created = issue_files.frontmatterField(content, "created"),
                .updated = try arena.dupe(u8, &date.utc(stat.mtime.toSeconds())),
                .events = try history.read(arena, io, name[0..dash]),
                .comments = text.comments,
                .edited_files = parts.files,
            });
        }
    }
    std.mem.sort(OldIssue, list.items, {}, struct {
        fn isBefore(_: void, a: OldIssue, b: OldIssue) bool {
            return a.id < b.id;
        }
    }.isBefore);
    for (list.items, 0..) |issue, i| {
        if (i > 0 and list.items[i - 1].id == issue.id) {
            cli.fail(io, "two files have the issue number {d}: {s} and {s}", .{ issue.id, list.items[i - 1].slug, issue.slug });
        }
    }
    return list.items;
}

/// The text under "## Description", or else all after the frontmatter.
fn descriptionOf(head: []const u8) []const u8 {
    const heading = "\n## Description\n";
    const placeholder = "(describe the issue here)";
    const start = if (std.mem.find(u8, head, heading)) |found|
        found + heading.len
    else if (std.mem.startsWith(u8, head, "---\n"))
        if (std.mem.find(u8, head, "\n---\n")) |end| end + "\n---\n".len else 0
    else
        0;
    const text = std.mem.trim(u8, head[start..], " \t\r\n");
    return if (std.mem.eql(u8, text, placeholder)) "" else text;
}

// ---- Reviews ----

/// The reviews that become one proposal, oldest first.
const Group = struct {
    branch: ?[]const u8,
    reviews: std.ArrayList(Review),

    fn last(group: Group) Review {
        return group.reviews.items[group.reviews.items.len - 1];
    }
};

/// Reviews of a branch belong together until one is merged. One without a branch
/// is alone.
fn groupReviews(arena: Allocator, reviews: []const Review) ![]Group {
    var groups: std.ArrayList(Group) = .empty;
    for (reviews) |review| {
        const group = for (groups.items) |*group| {
            if (group.last().merged != null) continue;
            if (std.mem.eql(u8, group.branch orelse continue, review.branch orelse continue)) break group;
        } else blk: {
            try groups.append(arena, .{ .branch = review.branch, .reviews = .empty });
            break :blk &groups.items[groups.items.len - 1];
        };
        try group.reviews.append(arena, review);
    }
    return groups.items;
}

const Migration = struct {
    arena: Allocator,
    io: Io,
    db: *Db,
    user: db_mod.Author,
    base_branch: []const u8,
    issues: []const OldIssue,
    /// Keeps neither commits nor attached files.
    is_trial: bool,
    comment_count: usize = 0,

    fn byUser(m: *Migration, at: []const u8) By {
        return .{ .author = m.user, .at = at };
    }

    fn byAgent(_: *Migration, at: []const u8) By {
        return .{ .author = .{ .kind = .agent, .name = "claude-code" }, .at = at };
    }

    /// Local time as UTC, or null if it is not a time.
    fn utc(m: *Migration, local: []const u8) !?[]const u8 {
        const time = date.utcFromLocal(m.arena, m.io, local) orelse return null;
        return try m.arena.dupe(u8, &time);
    }

    fn addIssue(m: *Migration, issue: OldIssue) !void {
        var created = if (issue.created) |local| try m.utc(local) orelse issue.updated else issue.updated;
        var closed_at: ?[]const u8 = null;
        var reason: ?[]const u8 = null;
        var has_branch_event = false;
        for (issue.events) |event| {
            const at = try m.utc(event.at) orelse continue;
            switch (event.kind) {
                .created => created = at,
                .closed => closed_at = at,
                .blocked => reason = event.detail,
                .started, .linked => has_branch_event = true,
                else => {},
            }
        }
        const is_blocked = issue.status == .blocked;
        const is_closed = issue.status == .closed;
        try import.addIssue(m.db, issue.id, .{
            .title = issue.title,
            .body = issue.body,
            .status = issue.status,
            .blocked_reason = if (is_blocked) reason orelse "No reason recorded" else null,
            .slug = issue.slug,
            .closed_at = if (is_closed) closed_at orelse issue.updated else null,
        }, m.byUser(created));

        if (issue.branch.len > 0) {
            const base = if (issue.base.len > 0) issue.base else m.base_branch;
            try import.addBranch(m.db, issue.id, .{ .name = issue.branch, .base = base }, created);
            if (!has_branch_event) {
                try items.addEvent(m.db, issue.id, .{ .kind = .branch_started, .detail = issue.branch }, m.byUser(created));
            }
        }
        for (issue.events) |event| {
            const at = try m.utc(event.at) orelse continue;
            const new: items.NewEvent = switch (event.kind) {
                .started, .linked => .{ .kind = .branch_started, .detail = event.detail },
                .blocked => .{ .kind = .blocked, .detail = event.detail },
                .unblocked => .{ .kind = .unblocked },
                .closed => .{ .kind = .closed, .detail = "open" },
                else => continue,
            };
            try items.addEvent(m.db, issue.id, new, m.byUser(at));
        }
        if (is_closed and closed_at == null) {
            try items.addEvent(m.db, issue.id, .{ .kind = .closed, .detail = "open" }, m.byUser(issue.updated));
        }
        for (issue.comments) |comment| {
            _ = try m.addComment(issue.id, .{ .body = comment.text }, m.byUser(try m.utc(comment.at) orelse created));
        }
        for (issue.edited_files) |path| try db_mod.issues.recordEdit(m.db, issue.id, path, issue.updated);
    }

    fn addComment(m: *Migration, item: u32, new: db_mod.comments.New, by: By) !u32 {
        var comment = new;
        if (std.mem.trim(u8, new.body, " \t\r\n").len == 0) comment.body = "(empty)";
        m.comment_count += 1;
        return db_mod.comments.add(m.db, m.arena, item, comment, by);
    }

    fn addDependencies(m: *Migration, issue: OldIssue) !void {
        var ids: std.ArrayList(u32) = .empty;
        var parts = std.mem.tokenizeAny(u8, issue.depends, ", ");
        while (parts.next()) |part| {
            const id = std.fmt.parseInt(u32, part, 10) catch continue;
            if (m.hasIssue(id) and id != issue.id) try ids.append(m.arena, id);
        }
        if (ids.items.len > 0) {
            try db_mod.issues.setDependencies(m.db, m.arena, issue.id, ids.items, m.byUser(issue.updated));
        }
    }

    fn hasIssue(m: *Migration, id: u32) bool {
        return for (m.issues) |issue| {
            if (issue.id == id) break true;
        } else false;
    }

    /// Numbers the proposals from `first_id`.
    fn addProposals(m: *Migration, reviews: []const Review, first_id: u32) !void {
        var next_id = first_id;
        for (try groupReviews(m.arena, reviews)) |group| {
            try m.addProposal(next_id, group);
            next_id += 1;
        }
        try import.reserveNumbers(m.db, m.arena, next_id - 1);
    }

    fn addProposal(m: *Migration, id: u32, group: Group) !void {
        const last = group.last();
        const base_branch = last.base orelse m.base_branch;
        const state: items.State = if (last.merged != null)
            .merged
        else if (isCancelled(last) or !try m.hasOwnCommits(group.branch, base_branch)) .closed else .open;

        var linked: std.ArrayList(u32) = .empty;
        var review_ids: std.ArrayList(u32) = .empty;
        var body: std.ArrayList(u8) = .empty;
        for (group.reviews.items) |review| {
            try review_ids.append(m.arena, try std.fmt.parseInt(u32, review.id, 10));
            for (review.issues) |text| {
                const issue = std.fmt.parseInt(u32, text, 10) catch continue;
                if (m.hasIssue(issue) and std.mem.findScalar(u32, linked.items, issue) == null) try linked.append(m.arena, issue);
            }
            // A verdict needs the commit it is about.
            if (review.head == null) if (review.verdict) |verdict| try body.print(m.arena, "Verdict: {s}", .{verdict});
        }
        const updated = date.utc(last.updated);
        const finished_at: ?[]const u8 = switch (state) {
            .merged => try m.loggedAt(last.id, .merged, null) orelse &updated,
            .closed => try m.loggedAt(last.id, .review_verdict, "cancelled") orelse &updated,
            else => null,
        };
        try import.addProposal(m.db, id, .{
            .title = try m.titleOf(group, linked.items),
            .body = body.items,
            .state = state,
            .branch = group.branch,
            .base_branch = base_branch,
            .commits = if (state.isFinished()) try m.commitsOf(last, base_branch) else null,
            .merge_commit = last.merged,
            .finished_at = finished_at,
            .issues = linked.items,
            .reviews = review_ids.items,
        }, m.byAgent(try m.startOf(group.reviews.items[0])));

        for (group.reviews.items) |review| try m.addReview(id, review);
        if (finished_at) |at| {
            const event: items.NewEvent = if (state == .merged)
                .{ .kind = .merged, .commit = last.head }
            else
                .{ .kind = .closed, .detail = "open" };
            try items.addEvent(m.db, id, event, m.byAgent(at));
        }
    }

    /// Whether the branch exists and has commits that its base does not have.
    fn hasOwnCommits(m: *Migration, branch: ?[]const u8, base_branch: []const u8) !bool {
        const head = try branches.tip(m.arena, m.io, branch orelse return false) orelse return false;
        const base = try branches.tip(m.arena, m.io, base_branch) orelse return true;
        const common = try branches.mergeBase(m.arena, m.io, base, head) orelse return true;
        return !std.mem.eql(u8, common, head);
    }

    fn commitsOf(m: *Migration, review: Review, base_branch: []const u8) !?items.Commits {
        const head = review.head orelse return null;
        // After a merge, the base branch has the commits of the branch too.
        const base = if (review.merged) |commit| try std.fmt.allocPrint(m.arena, "{s}^1", .{commit}) else base_branch;
        return .{ .base = try branches.mergeBase(m.arena, m.io, base, head) orelse return null, .head = head };
    }

    fn titleOf(m: *Migration, group: Group, linked: []const u32) ![]const u8 {
        if (linked.len > 0) {
            for (m.issues) |issue| if (issue.id == linked[0]) return issue.title;
        }
        return group.branch orelse std.fmt.allocPrint(m.arena, "Review {d}", .{try std.fmt.parseInt(u32, group.last().id, 10)});
    }

    fn startOf(m: *Migration, review: Review) ![]const u8 {
        if (try m.loggedAt(review.id, .review_started, null)) |at| return at;
        if (review.created) |local| if (try m.utc(local)) |at| return at;
        return m.arena.dupe(u8, &date.utc(review.updated));
    }

    /// When the logs of the issues say that something happened to a review.
    /// `word` is the second one of the detail.
    fn loggedAt(m: *Migration, review: []const u8, kind: history.Kind, word: ?[]const u8) !?[]const u8 {
        for (m.issues) |issue| for (issue.events) |event| {
            if (event.kind != kind) continue;
            var words = std.mem.tokenizeScalar(u8, event.detail, ' ');
            if (!std.mem.eql(u8, words.next() orelse continue, review)) continue;
            if (word) |expected| if (!std.mem.eql(u8, words.next() orelse "", expected)) continue;
            return m.utc(event.at);
        };
        return null;
    }

    fn addReview(m: *Migration, proposal: u32, review: Review) !void {
        const started = try m.startOf(review);
        if (review.head) |head| {
            if (!m.is_trial and try m.hasCommit(head)) try branches.keepCommit(m.arena, m.io, proposal, head);
            try m.addVerdicts(proposal, review, head, started);
        }
        for (review.findings) |finding| {
            const is_human = std.mem.eql(u8, finding.perspective, "human");
            const new = try newComment(m.arena, finding, review.head);
            const number = try m.addComment(proposal, new, if (is_human) m.byUser(started) else m.byAgent(started));
            for (finding.replies) |reply| {
                const at = try m.utc(reply.at) orelse started;
                _ = try m.addComment(proposal, .{ .body = reply.text, .parent = number, .commit = review.head }, m.byUser(at));
            }
            if (finding.resolved) |resolution| {
                const day = try m.utc(resolution.date) orelse started;
                // Only the day is recorded: not before the comment itself.
                const at = if (std.mem.order(u8, day, started) == .lt) started else day;
                try db_mod.comments.setResolved(m.db, m.arena, proposal, number, true, null, m.byAgent(at));
            }
        }
        try m.addPatch(proposal, review, started);
    }

    fn hasCommit(m: *Migration, commit: []const u8) !bool {
        const name = try std.fmt.allocPrint(m.arena, "{s}^{{commit}}", .{commit});
        return (try git.run(m.arena, m.io, &.{ "rev-parse", "--verify", "--quiet", name })).success();
    }

    fn addVerdicts(m: *Migration, proposal: u32, review: Review, head: []const u8, started: []const u8) !void {
        const verdict = review.verdict orelse return;
        const pairs = [_]struct { []const u8, items.EventKind }{
            .{ "request-changes", .changes_requested }, .{ "approve", .approved },
        };
        for (pairs) |pair| {
            const is_last = std.mem.eql(u8, verdict, pair[0]);
            const at = try m.loggedAt(review.id, .review_verdict, pair[0]) orelse if (is_last) started else continue;
            try items.addEvent(m.db, proposal, .{ .kind = pair[1], .commit = head }, m.byAgent(at));
        }
    }

    /// Attaches the diff that was reviewed.
    fn addPatch(m: *Migration, proposal: u32, review: Review, at: []const u8) !void {
        const state = if (review.done) "done" else "active";
        const path = try std.fmt.allocPrint(m.arena, "{s}/{s}/{s}/diff.patch", .{ reviews_dir, state, review.id });
        const patch = try files.readOptional(m.io, m.arena, path, max_patch_size) orelse return;
        if (patch.len == 0) return;
        const name = try std.fmt.allocPrint(m.arena, "review-{d}.patch", .{try std.fmt.parseInt(u32, review.id, 10)});
        const sha256 = if (m.is_trial) files.sha256(patch) else try files.store(m.arena, m.io, patch);
        _ = try db_mod.attachments.add(m.db, m.arena, proposal, .{
            .name = name,
            .media_type = "text/plain",
            .size = patch.len,
            .sha256 = &sha256,
        }, m.byAgent(at));
    }
};

fn isCancelled(review: Review) bool {
    return std.mem.eql(u8, review.verdict orelse "", "cancelled");
}

/// Without a commit, the place is only text.
fn newComment(arena: Allocator, finding: reviews_mod.Finding, head: ?[]const u8) !db_mod.comments.New {
    const line: ?u32 = if (finding.line > 0) finding.line else null;
    const path = finding.path orelse return .{ .body = finding.text, .category = finding.perspective, .commit = head };
    if (head == null) {
        const place = if (line) |n| try std.fmt.allocPrint(arena, "{s}:{d}", .{ path, n }) else path;
        return .{ .body = try std.fmt.allocPrint(arena, "`{s}`\n\n{s}", .{ place, finding.text }), .category = finding.perspective };
    }
    return .{ .body = finding.text, .category = finding.perspective, .commit = head, .path = path, .line = line };
}

const testing = std.testing;

test descriptionOf {
    try testing.expectEqualStrings("x\n### Notes", descriptionOf("---\nid: 1\n---\n\n# T\n\n## Description\n\nx\n### Notes\n"));
    try testing.expectEqualStrings("", descriptionOf("---\nid: 1\n---\n\n# T\n\n## Description\n\n(describe the issue here)\n"));
    try testing.expectEqualStrings("only text", descriptionOf("---\nid: 1\n---\n\nonly text\n"));
}

test groupReviews {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blank: Review = .{
        .id = "",
        .done = true,
        .verdict = null,
        .issues = &.{},
        .merged = null,
        .branch = null,
        .head = null,
        .base = null,
        .created = null,
        .updated = 0,
        .files = &.{},
        .findings = &.{},
        .places = &.{},
    };
    const rows = [_]struct { []const u8, ?[]const u8, ?[]const u8 }{
        .{ "001", "a", null }, .{ "002", "b", null },  .{ "003", "a", "c0ffee" },
        .{ "004", "a", null }, .{ "005", null, null }, .{ "006", null, null },
    };
    var reviews: [rows.len]Review = @splat(blank);
    for (rows, &reviews) |row, *review| {
        review.id = row[0];
        review.branch = row[1];
        review.merged = row[2];
    }
    const groups = try groupReviews(arena.allocator(), &reviews);
    const last_ids = [_][]const u8{ "003", "002", "004", "005", "006" };
    try testing.expectEqual(last_ids.len, groups.len);
    for (last_ids, groups) |id, group| try testing.expectEqualStrings(id, group.last().id);
}
