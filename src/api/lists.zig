//! Lists of issues and proposals: filtered, sorted and in pages.

const std = @import("std");
const Context = @import("context.zig").Context;
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const items_view = @import("items.zig");
const json = @import("../lib/json.zig");
const query_mod = @import("query.zig");

const Allocator = std.mem.Allocator;
const State = db_mod.items.State;
const StateFilter = db_mod.items.StateFilter;
const issues = db_mod.issues;
const proposals = db_mod.proposals;

pub const Options = struct {
    state: StateFilter = .all,
    /// A part of the title.
    title: []const u8 = "",
    /// A verdict or "none"; empty for all.
    verdict: []const u8 = "",
    /// Only proposals for this issue.
    issue: ?u32 = null,
    /// An issue type or "none"; empty for all.
    issue_type: []const u8 = "",
    /// Only issues that have all these labels, in any case.
    labels: []const []const u8 = &.{},
    /// The name of a field in the JSON.
    sort: []const u8 = "id",
    is_ascending: bool = false,
    /// Null: all on one page.
    page: ?query_mod.Page = null,
};

const IssueRow = struct {
    id: u32,
    kind: db_mod.items.Kind,
    title: []const u8,
    state: State,
    blocked_reason: ?[]const u8,
    /// The blocked issues it waits for, directly or through others.
    blocked_by: []const u32,
    issue_type: ?issues.IssueType,
    /// The issue it is a sub-issue of.
    parent_id: ?u32,
    labels: []const items_view.LabelView,
    branches: []const []const u8,
    depends_on: []const u32,
    /// Those of `depends_on` that are not closed.
    waits_for: []const u32,
    comment_count: u32,
    unresolved_count: u32,
    created_at: []const u8,
    updated_at: []const u8,
};

const ProposalRow = struct {
    id: u32,
    kind: db_mod.items.Kind,
    title: []const u8,
    state: State,
    is_draft: bool,
    is_merged: bool,
    published_url: ?[]const u8,
    branch: ?[]const u8,
    issues: []const u32,
    verdict: ?proposals.Verdict,
    mergeability: items_view.Mergeability,
    comment_count: u32,
    unresolved_count: u32,
    created_at: []const u8,
    updated_at: []const u8,
};

pub fn answer(context: Context, query: query_mod.Query) ![]const u8 {
    const db = &context.app.db;
    const arena = context.app.arena;
    const state = try query.get(db, arena, "state") orelse "all";
    const options: Options = .{
        .state = std.meta.stringToEnum(StateFilter, state) orelse
            return db.refuse(error.InvalidRequest, "state must be open, closed or all", .{}),
        .title = try query.get(db, arena, "q") orelse "",
        .verdict = try query.get(db, arena, "verdict") orelse "",
        .issue = try query.getNumber(db, arena, "issue"),
        .issue_type = try query.get(db, arena, "type") orelse "",
        .labels = try query.getAll(db, arena, "label"),
        .sort = try query.get(db, arena, "sort") orelse "id",
        .is_ascending = std.mem.eql(u8, try query.get(db, arena, "dir") orelse "", "asc"),
        .page = if (std.mem.eql(u8, try query.get(db, arena, "perPage") orelse "", "all")) null else try .of(query, db, arena),
    };
    const kind = try query.get(db, arena, "kind") orelse "";
    if (std.mem.eql(u8, kind, "issue")) return listIssues(context, options);
    if (std.mem.eql(u8, kind, "proposal")) return listProposals(context, options);
    return db.refuse(error.InvalidRequest, "kind must be issue or proposal", .{});
}

pub fn listIssues(context: Context, options: Options) anyerror![]const u8 {
    const db = &context.app.db;
    const arena = context.app.arena;
    const summaries = try issues.list(db, arena);
    const rows = try arena.alloc(IssueRow, summaries.len);
    const all_labels = try db_mod.labels.ofIssues(db, arena);
    const waits = try issues.listWaits(db, arena);
    for (summaries, rows) |summary, *row| {
        var labels: std.ArrayList(items_view.LabelView) = .empty;
        for (all_labels) |label| {
            if (label.issue_id == summary.id) try labels.append(arena, .{ .name = label.name, .color = label.color });
        }
        var branches: std.ArrayList([]const u8) = .empty;
        for (try issues.listBranches(db, arena, summary.id)) |branch| try branches.append(arena, branch.name);
        var depends_on: std.ArrayList(u32) = .empty;
        var waits_for: std.ArrayList(u32) = .empty;
        for (try issues.listDependencies(db, arena, summary.id)) |other| {
            try depends_on.append(arena, other.id);
            if (other.state != .closed) try waits_for.append(arena, other.id);
        }
        row.* = .{
            .id = summary.id,
            .kind = .issue,
            .title = summary.title,
            .state = summary.state,
            .blocked_reason = summary.blocked_reason,
            .blocked_by = try issues.blockersOf(arena, waits, summary.id),
            .issue_type = summary.issue_type,
            .parent_id = summary.parent_id,
            .labels = labels.items,
            .branches = branches.items,
            .depends_on = depends_on.items,
            .waits_for = waits_for.items,
            .comment_count = summary.comment_count,
            .unresolved_count = summary.unresolved_count,
            .created_at = summary.created_at,
            .updated_at = summary.updated_at,
        };
    }
    return select(arena, IssueRow, rows, options);
}

pub fn listProposals(context: Context, options: Options) anyerror![]const u8 {
    const db = &context.app.db;
    const arena = context.app.arena;
    const summaries = try proposals.list(db, arena);
    const rows = try arena.alloc(ProposalRow, summaries.len);
    const tips = try readTips(context);
    for (summaries, rows) |summary, *row| {
        var issue_ids: std.ArrayList(u32) = .empty;
        for (try proposals.listIssues(db, arena, summary.id)) |issue| try issue_ids.append(arena, issue.id);
        const head = summary.head_commit orelse if (summary.branch) |branch| tips.get(branch) else null;
        row.* = .{
            .id = summary.id,
            .kind = .proposal,
            .title = summary.title,
            .state = summary.state,
            .is_draft = summary.mark == .draft,
            .is_merged = summary.mark == .merged,
            .published_url = summary.published_url,
            .branch = summary.branch,
            .issues = issue_ids.items,
            .verdict = if (head) |commit| try proposals.verdictAt(db, arena, summary.id, commit) else null,
            .mergeability = if (summary.state == .closed)
                .unknown
            else
                (try items_view.checkMerge(context, tips.get(summary.base_branch), head)).status,
            .comment_count = summary.comment_count,
            .unresolved_count = summary.unresolved_count,
            .created_at = summary.created_at,
            .updated_at = summary.updated_at,
        };
    }
    return select(arena, ProposalRow, rows, options);
}

/// The newest commit of each branch.
fn readTips(context: Context) !std.StringHashMapUnmanaged([]const u8) {
    const app = context.app;
    const listed = try git.runOrFail(app.arena, app.io, &.{ "for-each-ref", "--format=%(objectname) %(refname:lstrip=2)", "refs/heads" });
    var tips: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, listed, '\n');
    while (lines.next()) |line| {
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        try tips.put(app.arena, line[space + 1 ..], line[0..space]);
    }
    return tips;
}

// ---- Filter, sort and page ----

/// `rows` are newest first.
fn select(arena: Allocator, comptime Row: type, rows: []const Row, options: Options) ![]const u8 {
    var counts: struct { open: usize = 0, closed: usize = 0, all: usize = 0 } = .{};
    var selected: std.ArrayList(Sortable(Row)) = .empty;
    for (rows) |row| {
        if (!matches(row, options)) continue;
        counts.all += 1;
        switch (row.state) {
            .open => counts.open += 1,
            .closed => counts.closed += 1,
        }
        if (options.state.matches(row.state)) try selected.append(arena, .{ .row = row, .key = keyOf(row, options.sort) });
    }
    // Stable: equal rows stay newest first.
    std.mem.sort(Sortable(Row), selected.items, options.is_ascending, Sortable(Row).isBefore);

    const total = selected.items.len;
    const page: query_mod.Page = options.page orelse .{ .number = 1, .size = @intCast(@max(total, 1)) };
    const start = @min(page.start(), total);
    const shown = try arena.alloc(Row, @min(page.size, total - start));
    for (selected.items[start..][0..shown.len], shown) |entry, *row| row.* = entry.row;
    return json.text(arena, .{
        .items = @as([]const Row, shown),
        .page = page.number,
        .per_page = page.size,
        .total = total,
        .counts = counts,
    });
}

fn matches(row: anytype, options: Options) bool {
    if (std.ascii.findIgnoreCase(row.title, options.title) == null) return false;
    if (@TypeOf(row) == IssueRow) {
        const issue_type = if (row.issue_type) |kind| @tagName(kind) else "none";
        if (options.issue_type.len > 0 and !std.mem.eql(u8, options.issue_type, issue_type)) return false;
        return hasAll(row.labels, options.labels);
    }
    if (options.issue) |issue| if (std.mem.findScalar(u32, row.issues, issue) == null) return false;
    const verdict = if (row.verdict) |verdict| @tagName(verdict) else "none";
    return options.verdict.len == 0 or std.mem.eql(u8, options.verdict, verdict);
}

/// Whether `labels` has every name of `wanted`, in any case and without the
/// spaces around it.
fn hasAll(labels: []const items_view.LabelView, wanted: []const []const u8) bool {
    for (wanted) |name| {
        const clean = std.mem.trim(u8, name, " \t");
        for (labels) |label| {
            if (std.ascii.eqlIgnoreCase(label.name, clean)) break;
        } else return false;
    }
    return true;
}

const Key = union(enum) { number: u64, text: []const u8 };

fn Sortable(comptime Row: type) type {
    return struct {
        row: Row,
        /// Null goes last in both directions.
        key: ?Key,

        fn isBefore(is_ascending: bool, a: @This(), b: @This()) bool {
            const x = a.key orelse return false;
            const y = b.key orelse return true;
            const order = switch (x) {
                .number => |number| std.math.order(number, y.number),
                .text => |text| std.ascii.orderIgnoreCase(text, y.text),
            };
            return order == if (is_ascending) std.math.Order.lt else .gt;
        }
    };
}

fn keyOf(row: anytype, column: []const u8) ?Key {
    inline for (comptime std.meta.fieldNames(@TypeOf(row))) |name| {
        if (std.mem.eql(u8, column, comptime &json.camelCase(name))) return toKey(@field(row, name));
    }
    return null;
}

fn toKey(value: anytype) ?Key {
    return switch (@typeInfo(@TypeOf(value))) {
        .optional => if (value) |some| toKey(some) else null,
        .int => .{ .number = value },
        .bool => .{ .number = @intFromBool(value) },
        .@"enum" => .{ .text = @tagName(value) },
        // A label sorts by its name.
        .@"struct" => .{ .text = value.name },
        else => if (@TypeOf(value) == []const u8)
            .{ .text = value }
        else
        // A list sorts by its first element.
        if (value.len > 0) toKey(value[0]) else null,
    };
}

const testing = std.testing;

test select {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blank: ProposalRow = .{
        .id = 0,
        .kind = .proposal,
        .title = "",
        .state = .open,
        .is_draft = false,
        .is_merged = false,
        .published_url = null,
        .branch = null,
        .issues = &.{},
        .verdict = null,
        .mergeability = .unknown,
        .comment_count = 0,
        .unresolved_count = 0,
        .created_at = "",
        .updated_at = "",
    };
    const Source = struct { u32, []const u8, State, ?proposals.Verdict, []const u32 };
    const sources = [_]Source{
        .{ 5, "beta", .open, .approved, &.{2} },
        .{ 4, "Alpha", .closed, null, &.{1} },
        .{ 3, "gamma", .open, null, &.{} },
        .{ 2, "alpha 2", .open, .changes_requested, &.{ 1, 2 } },
    };
    var rows: [sources.len]ProposalRow = @splat(blank);
    for (sources, &rows) |source, *row| row.id, row.title, row.state, row.verdict, row.issues = source;
    rows[1].is_merged = true;
    rows[3].is_draft = true;

    const cases = [_]struct { Options, []const u8 }{
        .{ .{}, "5 4 3 2" },
        .{ .{ .is_ascending = true }, "2 3 4 5" },
        .{ .{ .sort = "title", .is_ascending = true }, "4 2 5 3" },
        .{ .{ .sort = "verdict", .is_ascending = true }, "5 2 4 3" },
        .{ .{ .sort = "verdict" }, "2 5 4 3" },
        .{ .{ .sort = "unknown" }, "5 4 3 2" },
        .{ .{ .state = .open }, "5 3 2" },
        .{ .{ .state = .closed }, "4" },
        .{ .{ .title = "ALPHA" }, "4 2" },
        .{ .{ .verdict = "none" }, "4 3" },
        .{ .{ .issue = 1 }, "4 2" },
        .{ .{ .page = .{ .number = 2, .size = 3 } }, "2" },
        .{ .{ .page = .{ .number = 9, .size = 3 } }, "" },
    };
    for (cases) |case| {
        const text = try select(arena.allocator(), ProposalRow, &rows, case[0]);
        const list = try std.json.parseFromSliceLeaky(struct { items: []const struct { id: u32 } }, arena.allocator(), text, .{ .ignore_unknown_fields = true });
        var ids: std.ArrayList(u8) = .empty;
        for (list.items, 0..) |item, i| try ids.print(arena.allocator(), "{s}{d}", .{ if (i > 0) " " else "", item.id });
        try testing.expectEqualStrings(case[1], ids.items);
    }
    const open = try select(arena.allocator(), ProposalRow, &rows, .{ .state = .open, .title = "beta", .page = .{ .number = 1, .size = 1 } });
    try testing.expect(std.mem.endsWith(u8, open, "\"page\":1,\"perPage\":1,\"total\":1,\"counts\":{\"open\":1,\"closed\":0,\"all\":1}}"));
    const drafts = try select(arena.allocator(), ProposalRow, &rows, .{ .state = .open, .title = "alpha" });
    try testing.expect(std.mem.find(u8, drafts, "\"isDraft\":true") != null);
    try testing.expect(std.mem.endsWith(u8, drafts, "\"counts\":{\"open\":1,\"closed\":1,\"all\":2}}"));
}

test "issues by type" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const blank: IssueRow = .{
        .id = 0,
        .kind = .issue,
        .title = "",
        .state = .open,
        .blocked_reason = null,
        .blocked_by = &.{},
        .issue_type = null,
        .parent_id = null,
        .labels = &.{},
        .branches = &.{},
        .depends_on = &.{},
        .waits_for = &.{},
        .comment_count = 0,
        .unresolved_count = 0,
        .created_at = "",
        .updated_at = "",
    };
    var rows: [3]IssueRow = @splat(blank);
    for (&rows, [_]?issues.IssueType{ .bug, null, .@"test" }, 1..) |*row, issue_type, id| {
        row.id = @intCast(id);
        row.issue_type = issue_type;
    }
    const cases = [_]struct { []const u8, []const u8 }{ .{ "", "3 2 1" }, .{ "bug", "1" }, .{ "none", "2" }, .{ "test", "3" }, .{ "docs", "" } };
    for (cases) |case| {
        const text = try select(arena.allocator(), IssueRow, &rows, .{ .issue_type = case[0] });
        const list = try std.json.parseFromSliceLeaky(struct { items: []const struct { id: u32 } }, arena.allocator(), text, .{ .ignore_unknown_fields = true });
        var ids: std.ArrayList(u8) = .empty;
        for (list.items, 0..) |item, i| try ids.print(arena.allocator(), "{s}{d}", .{ if (i > 0) " " else "", item.id });
        try testing.expectEqualStrings(case[1], ids.items);
    }
    try testing.expect(std.mem.find(u8, try select(arena.allocator(), IssueRow, rows[1..2], .{}), "\"issueType\":null,\"parentId\":null") != null);
    rows[0].parent_id = 3;
    try testing.expect(std.mem.find(u8, try select(arena.allocator(), IssueRow, rows[0..1], .{}), "\"parentId\":3") != null);
}

test hasAll {
    const labels = [_]items_view.LabelView{ .{ .name = "UI", .color = .red }, .{ .name = "設計", .color = .blue } };
    try testing.expect(hasAll(&labels, &.{}));
    try testing.expect(hasAll(&labels, &.{ "ui", "設計" }));
    try testing.expect(!hasAll(&labels, &.{ "ui", "docs" }));
    try testing.expect(!hasAll(&.{}, &.{"ui"}));
}
