//! One issue or proposal with all that its page shows.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const Context = @import("context.zig").Context;
const Commit = @import("repository.zig").Commit;
const branches = @import("../lib/branches.zig");
const commands_api = @import("commands.zig");
const db_mod = @import("../lib/db.zig");
const diff = @import("../lib/diff.zig");
const diffs = @import("diffs.zig");
const highlight = @import("../lib/highlight.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const merging = @import("../lib/merging.zig");
const refs = @import("../lib/refs.zig");
const running = @import("../lib/running.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const items = db_mod.items;
const issues = db_mod.issues;
const jobs = db_mod.jobs;
const proposals = db_mod.proposals;

/// How many lines a comment on a line shows.
const excerpt_lines = 3;

/// `{ "revisions": [...] }`: the texts of an item, or of its comment, before each edit.
pub fn listRevisions(app: *App, id: u32, comment: ?u32) ![]const u8 {
    const revisions = if (comment) |number|
        try db_mod.comments.listRevisions(&app.db, app.arena, id, number)
    else blk: {
        _ = try items.get(&app.db, app.arena, id);
        break :blk try items.listRevisions(&app.db, app.arena, id);
    };
    return json.text(app.arena, .{ .revisions = @as([]const items.Revision, revisions) });
}

/// The item as JSON, with the fields of `more`.
pub fn view(context: Context, id: u32, more: anytype) ![]const u8 {
    const app = context.app;
    const db = &app.db;
    const arena = app.arena;
    const item = try items.get(db, arena, id);
    const commits = if (item.kind == .proposal) try app.commitsOf(id) else null;
    const reactions = try items.listReactions(db, arena, id);
    const text: markdown.Context = .{ .at = try items.findGitRef(db, arena, id), .db = db, .base = app.base };
    const comments = try viewComments(context, id, .{
        .head = if (commits) |found| found.head else null,
        .reactions = reactions,
        .text = text,
    });
    const common = .{
        .id = id,
        .kind = item.kind,
        .state = item.state,
        .title = item.title,
        .body = if (item.is_deleted) null else item.body,
        .body_html = if (item.is_deleted) null else try markdown.render(arena, item.body, text),
        .reactions = try reactionsOn(arena, reactions, null),
        .comments = comments,
        .events = try items.listEvents(db, arena, id),
        .attachments = try viewAttachments(context, id),
        .author = item.author,
        .revision = item.revision,
        .is_deleted = item.is_deleted,
        .created_at = item.created_at,
        .updated_at = item.updated_at,
    };
    return switch (item.kind) {
        .issue => json.text(arena, .{ common, try issuePart(context, id), more }),
        .proposal => json.text(arena, .{ common, try proposalPart(context, item, commits), more }),
    };
}

/// A label as the API shows it.
pub const LabelView = struct { name: []const u8, color: db_mod.labels.Color };

pub fn labelViews(arena: Allocator, found: []const db_mod.labels.Label) ![]const LabelView {
    const views = try arena.alloc(LabelView, found.len);
    for (found, views) |label, *label_view| label_view.* = .{ .name = label.name, .color = label.color };
    return views;
}

const IssuePart = struct {
    issue_type: ?issues.IssueType,
    labels: []const LabelView,
    blocked_reason: ?[]const u8,
    blocked_by: []const u32,
    branches: []const struct { name: []const u8, base_branch: []const u8 },
    proposals: []const items.Ref,
    depends_on: []const items.Ref,
    dependents: []const items.Ref,
    related: []const items.Ref,
    parent: ?items.Ref,
    sub_issues: []const items.Ref,
};

fn issuePart(context: Context, id: u32) !IssuePart {
    const app = context.app;
    const db = &app.db;
    const recorded = try issues.listBranches(db, app.arena, id);
    const branch_views = try app.arena.alloc(std.meta.Elem(@FieldType(IssuePart, "branches")), recorded.len);
    for (recorded, branch_views) |branch, *branch_view| branch_view.* = .{ .name = branch.name, .base_branch = branch.base };
    const issue = try issues.get(db, app.arena, id);
    return .{
        .issue_type = issue.issue_type,
        .labels = try labelViews(app.arena, try db_mod.labels.ofIssue(db, app.arena, id)),
        .blocked_reason = issue.blocked_reason,
        .blocked_by = try issues.blockersOf(app.arena, try issues.listWaits(db, app.arena), id),
        .branches = branch_views,
        .proposals = try issues.listProposals(db, app.arena, id),
        .depends_on = try issues.listDependencies(db, app.arena, id),
        .dependents = try issues.listDependents(db, app.arena, id),
        .related = try issues.listRelated(db, app.arena, id),
        .parent = try issues.findParent(db, app.arena, id),
        .sub_issues = try issues.listSubIssues(db, app.arena, id),
    };
}

// ---- Proposals ----

pub const Mergeability = enum { mergeable, conflicting, unknown };

const MergeView = struct {
    status: Mergeability,
    /// The files with conflicts.
    paths: []const []const u8 = &.{},
};

const ProposalPart = struct {
    is_draft: bool,
    is_merged: bool,
    /// The pull request it was published as.
    published_url: ?[]const u8,
    branch: ?[]const u8,
    base_branch: []const u8,
    head_commit: ?[]const u8,
    merge_commit: ?[]const u8,
    issues: []const items.Ref,
    commits: []const Commit,
    verdict: ?proposals.Verdict,
    approve_blockers: []const []const u8,
    merge_blockers: []const merging.Blocker,
    mergeability: MergeView,
    /// Whether the base branch has commits that the branch does not; false once closed.
    is_behind_base: bool,
    /// The newest job of each trigger.
    jobs: []const commands_api.JobView,
};

fn proposalPart(context: Context, item: items.Item, commits: ?items.Commits) !ProposalPart {
    const app = context.app;
    const db = &app.db;
    const proposal = try proposals.get(db, app.arena, item.id);
    const is_unresolved = app.config.require_resolved and (try proposals.listUnresolved(db, app.arena, item.id)).len > 0;
    try running.refreshStale(app);
    const latest = try jobs.listLatestOf(db, app.arena, item.id);
    const job_views = try app.arena.alloc(commands_api.JobView, latest.len);
    for (latest, job_views) |job, *job_view| job_view.* = try commands_api.viewJob(app, job);
    const base = if (item.state == .open) try branches.tip(app.arena, app.io, proposal.base_branch) else null;
    return .{
        .jobs = job_views,
        .is_draft = item.mark == .draft,
        .is_merged = item.mark == .merged,
        .published_url = proposal.published_url,
        .branch = proposal.branch,
        .base_branch = proposal.base_branch,
        .head_commit = if (commits) |found| found.head else null,
        .merge_commit = proposal.merge_commit,
        .issues = try proposals.listIssues(db, app.arena, item.id),
        .commits = if (commits) |found| try viewCommits(context, item.id, found) else &.{},
        .verdict = if (commits) |found| try proposals.verdictAt(db, app.arena, item.id, found.head) else null,
        .approve_blockers = if (is_unresolved) &.{"unresolved_comments"} else &.{},
        .merge_blockers = if (commits != null and !item.is_deleted and proposals.isReady(item))
            try merging.listBlockers(app, item.id, commits.?)
        else
            &.{},
        .mergeability = try checkMerge(context, base, if (commits) |found| found.head else null),
        .is_behind_base = if (commits) |found| found.isBehind(base) else false,
    };
}

/// `base` and `head` are the newest commits; null if a branch is missing.
pub fn checkMerge(context: Context, base: ?[]const u8, head: ?[]const u8) !MergeView {
    const args = branches.mergeArgs(base orelse return .{ .status = .unknown }, head orelse return .{ .status = .unknown });
    return switch (try branches.parseMerge(context.app.arena, try context.git(&args))) {
        .clean => .{ .status = .mergeable },
        .conflicts => |paths| .{ .status = .conflicting, .paths = paths },
    };
}

fn viewCommits(context: Context, id: u32, range: items.Commits) ![]const Commit {
    const app = context.app;
    const listed = try branches.listCommits(app.arena, app.io, id, range.base, range.head);
    const views = try app.arena.alloc(Commit, listed.len);
    for (listed, views) |commit, *commit_view| commit_view.* = try .of(app.arena, commit.info, commit.is_replaced);
    return views;
}

// ---- Comments ----

const Comment = struct {
    number: u32,
    parent: ?u32,
    category: ?[]const u8,
    body: ?[]const u8,
    body_html: ?[]const u8,
    commit: ?[]const u8,
    position: ?Position,
    reactions: []const Reaction,
    is_resolved: bool,
    author: Author,
    revision: u32,
    is_deleted: bool,
    created_at: []const u8,
};

const Position = struct {
    path: []const u8,
    line: ?u32,
    /// The same place in the newest commit.
    current_path: ?[]const u8,
    current_line: ?u32,
    is_outdated: bool,
    /// The lines up to `line` as they were in the comment's commit.
    excerpt: []const struct { number: u32, html: []const u8 },
};

const CommentOptions = struct {
    /// The newest commit of the proposal.
    head: ?[]const u8,
    reactions: []const items.Reaction,
    text: markdown.Context,
};

fn viewComments(context: Context, id: u32, options: CommentOptions) ![]const Comment {
    const arena = context.app.arena;
    const list = try db_mod.comments.list(&context.app.db, arena, id);
    const views = try arena.alloc(Comment, list.len);
    for (list, views) |comment, *comment_view| comment_view.* = .{
        .number = comment.number,
        .parent = comment.parent,
        .category = comment.category,
        .body = if (comment.is_deleted) null else comment.body,
        .body_html = if (comment.is_deleted) null else try markdown.render(arena, comment.body, options.text),
        .commit = comment.commit,
        .position = try positionOf(context, comment, options.head),
        .reactions = try reactionsOn(arena, options.reactions, comment.number),
        .is_resolved = comment.is_resolved,
        .author = comment.author,
        .revision = comment.revision,
        .is_deleted = comment.is_deleted,
        .created_at = comment.created_at,
    };
    return views;
}

fn positionOf(context: Context, comment: db_mod.comments.Comment, head: ?[]const u8) !?Position {
    const path = comment.path orelse return null;
    const made = comment.commit orelse return null;
    const current = try followLine(context, made, head orelse made, .{ .path = path, .line = comment.line });
    return .{
        .path = path,
        .line = comment.line,
        .current_path = if (current) |place| place.path else null,
        .current_line = if (current) |place| place.line else null,
        .is_outdated = current == null,
        .excerpt = if (comment.line) |line| try readExcerpt(context, made, path, line) else &.{},
    };
}

fn followLine(context: Context, from: []const u8, to: []const u8, place: branches.Place) !?branches.Place {
    if (std.mem.eql(u8, from, to)) return place;
    const files = diffs.read(context, from, to, &.{"-U0"}) catch |err| switch (err) {
        // The commit of the comment is gone.
        error.GitCommandFailed => return null,
        else => return err,
    };
    return branches.placeAfter(files, place);
}

fn readExcerpt(context: Context, commit: []const u8, path: []const u8, last: u32) !@FieldType(Position, "excerpt") {
    const arena = context.app.arena;
    var list: std.ArrayList(std.meta.Elem(@FieldType(Position, "excerpt"))) = .empty;
    const text = try context.readFile(commit, path) orelse return list.items;
    const language = highlight.languageOfPath(path);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: u32 = 1;
    while (lines.next()) |line| : (number += 1) {
        if (number > last) break;
        if (number + excerpt_lines <= last) continue;
        try list.append(arena, .{ .number = number, .html = try diffs.lineHtml(arena, std.mem.trimEnd(u8, line, "\r"), language) });
    }
    return list.items;
}

// ---- Reactions and attachments ----

const Reaction = struct { kind: items.ReactionKind, authors: []const Author };

fn reactionsOn(arena: Allocator, all: []const items.Reaction, comment: ?u32) ![]const Reaction {
    var list: std.ArrayList(Reaction) = .empty;
    for (std.enums.values(items.ReactionKind)) |kind| {
        var authors: std.ArrayList(Author) = .empty;
        for (all) |reaction| {
            if (reaction.kind == kind and reaction.comment == comment) try authors.append(arena, reaction.author);
        }
        if (authors.items.len > 0) try list.append(arena, .{ .kind = kind, .authors = authors.items });
    }
    return list.items;
}

const Attachment = struct {
    id: u32,
    name: []const u8,
    media_type: []const u8,
    size: u64,
    url: []const u8,
    author: Author,
};

fn viewAttachments(context: Context, id: u32) ![]const Attachment {
    const arena = context.app.arena;
    const list = try db_mod.attachments.list(&context.app.db, arena, id);
    const views = try arena.alloc(Attachment, list.len);
    for (list, views) |file, *file_view| file_view.* = .{
        .id = file.id,
        .name = file.name,
        .media_type = file.media_type,
        .size = file.size,
        .url = try std.mem.concat(arena, u8, &.{ context.app.base, try refs.fileUrl(arena, file.id, file.name) }),
        .author = file.author,
    };
    return views;
}
