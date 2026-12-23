//! Creates issues and proposals, sets the branch and the base branch of a proposal
//! and reopens it, for the commands and the pages.

const std = @import("std");
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const db_mod = @import("db.zig");

const Allocator = std.mem.Allocator;
const issues = db_mod.issues;
const items = db_mod.items;
const proposals = db_mod.proposals;

const max_slug = 60;

pub const NewIssue = struct {
    title: []const u8,
    body: []const u8 = "",
    /// The part of its branch names after the number. Null: made from the title.
    slug: ?[]const u8 = null,
    depends_on: []const u32 = &.{},
    issue_type: ?issues.IssueType = null,
    parent: ?u32 = null,
};

pub fn createIssue(app: *App, new: NewIssue) !u32 {
    return issues.create(&app.db, app.arena, .{
        .title = new.title,
        .body = new.body,
        .slug = try slugOf(app, new),
        .depends_on = new.depends_on,
        .issue_type = new.issue_type,
        .parent = new.parent,
    }, app.by);
}

pub fn slugOf(app: *App, new: NewIssue) ![]const u8 {
    const slug = new.slug orelse return toSlug(app.arena, new.title);
    if (isValidSlug(slug)) return slug;
    return app.db.refuse(error.InvalidRequest, "invalid slug \"{s}\": use a-z, 0-9 and - (up to {d})", .{ slug, max_slug });
}

pub const NewProposal = struct {
    /// Null: that of the first issue, else the subject of the first commit.
    title: ?[]const u8 = null,
    body: []const u8 = "",
    /// Null only for a draft.
    branch: ?[]const u8,
    base_branch: []const u8,
    /// Null: the issue of the branch, if it has one.
    issues: ?[]const u32 = null,
    is_draft: bool = false,
};

pub fn createProposal(app: *App, new: NewProposal) !u32 {
    const linked = new.issues orelse if (try ownerOf(app, new.branch)) |id| try app.arena.dupe(u32, &.{id}) else &.{};
    const first_subject = if (new.branch) |name| try firstSubject(app, name, new.base_branch, new.is_draft) else null;
    const issue_title = if (linked.len > 0) (try items.get(&app.db, app.arena, linked[0])).title else null;
    const id = try proposals.create(&app.db, app.arena, .{
        .title = new.title orelse issue_title orelse first_subject orelse
            return app.db.refuse(error.InvalidRequest, "the proposal needs a title", .{}),
        .body = new.body,
        .branch = new.branch,
        .base_branch = new.base_branch,
        .is_draft = new.is_draft,
        .issues = linked,
    }, app.by);
    // Keeps its newest commit from being deleted by git.
    _ = try app.commitsOf(id);
    return id;
}

/// Gives an open proposal its branch, or another one, such as after a rename. The
/// branch has to fit as it does for a new proposal. Belongs in a transaction.
pub fn setBranch(app: *App, id: u32, branch: []const u8) !void {
    const item = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const proposal = try proposals.get(&app.db, app.arena, id);
    if (std.mem.eql(u8, branch, proposal.base_branch)) {
        return app.db.refuse(error.InvalidRequest, "#{d} merges into {s}", .{ id, branch });
    }
    _ = try firstSubject(app, branch, proposal.base_branch, item.mark == .draft);
    try proposals.setBranch(&app.db, app.arena, id, branch, app.by);
    // Keeps its newest commit from being deleted by git.
    _ = try app.commitsOf(id);
}

/// Makes an open proposal merge into another branch, one that exists. Belongs in
/// a transaction.
pub fn setBase(app: *App, id: u32, base: []const u8) !void {
    if (try branches.tip(app.arena, app.io, base) == null) {
        return app.db.refuse(error.InvalidRequest, "branch {s} does not exist", .{base});
    }
    try proposals.setBase(&app.db, app.arena, id, base, app.by);
}

/// Refuses if the branch is gone: reopening clears the recorded commits, and
/// without the branch there are no others. Belongs in a transaction.
pub fn reopenProposal(app: *App, id: u32) !void {
    const closed = try proposals.get(&app.db, app.arena, id);
    try proposals.reopen(&app.db, app.arena, id, app.by);
    const branch = closed.branch orelse return;
    if (try branches.tip(app.arena, app.io, branch) != null) return;
    const head = closed.head_commit orelse
        return app.db.refuse(error.InvalidState, "the branch {s} is gone", .{branch});
    return app.db.refuse(error.InvalidState, "the branch {s} is gone: bring it back with `git branch {s} {s}`", .{ branch, branch, head[0..10] });
}

/// The base of a branch as its issue has it, or else the base branch of the project.
pub fn baseOf(app: *App, branch: ?[]const u8) ![]const u8 {
    if (try ownerOf(app, branch)) |id| for (try issues.listBranches(&app.db, app.arena, id)) |recorded| {
        if (std.mem.eql(u8, recorded.name, branch orelse "")) return recorded.base;
    };
    return app.baseBranch();
}

fn ownerOf(app: *App, branch: ?[]const u8) !?u32 {
    return if (branch) |name| try issues.findByBranch(&app.db, app.arena, name) else null;
}

/// Subject of the oldest commit that only the branch has.
fn firstSubject(app: *App, branch: []const u8, base: []const u8, is_draft: bool) !?[]const u8 {
    const head = try branches.tip(app.arena, app.io, branch) orelse
        return app.db.refuse(error.InvalidRequest, "branch {s} does not exist", .{branch});
    const base_tip = try branches.tip(app.arena, app.io, base) orelse
        return app.db.refuse(error.InvalidRequest, "base branch {s} does not exist", .{base});
    const commits = try branches.listCommits(app.arena, app.io, 0, base_tip, head);
    if (commits.len > 0) return commits[0].info.subject;
    if (is_draft) return null;
    return app.db.refuse(error.InvalidRequest, "{s} has no commits that {s} does not have", .{ branch, base });
}

fn isValidSlug(text: []const u8) bool {
    if (text.len == 0 or text.len > max_slug or text[0] == '-' or text[text.len - 1] == '-') return false;
    for (text) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) return false;
    return true;
}

fn toSlug(arena: Allocator, title: []const u8) ![]const u8 {
    var slug: std.ArrayList(u8) = .empty;
    for (title) |c| {
        if (slug.items.len == max_slug) break;
        if (std.ascii.isAlphanumeric(c)) {
            try slug.append(arena, std.ascii.toLower(c));
        } else if (slug.items.len > 0 and slug.items[slug.items.len - 1] != '-') {
            try slug.append(arena, '-');
        }
    }
    const trimmed = std.mem.trimEnd(u8, slug.items, "-");
    return if (trimmed.len > 0) trimmed else "untitled";
}

const testing = std.testing;

test isValidSlug {
    try testing.expect(isValidSlug("email-topic-limit"));
    for ([_][]const u8{ "Email", "-x", "a/b", "" }) |slug| try testing.expect(!isValidSlug(slug));
}

test toSlug {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("add-login-page", try toSlug(arena.allocator(), "Add login page!"));
    try testing.expectEqualStrings("untitled", try toSlug(arena.allocator(), "ログイン"));
}
