const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const disk_usage = @import("../lib/disk_usage.zig");
const git = @import("../lib/git.zig");
const issue_cmd = @import("issue.zig");
const json = @import("../lib/json.zig");
const paths = @import("../lib/paths.zig");
const patterns = @import("../lib/patterns.zig");
const print_json = @import("print_json.zig");
const proposal_cmd = @import("proposal.zig");
const web = @import("../lib/web.zig");

const Mark = db_mod.items.Mark;
const State = db_mod.items.State;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    var page: web.Options = .{};
    var is_json = false;
    for (args) |arg| {
        if (args_mod.isFlag(arg, "--json")) {
            is_json = true;
        } else if (!page.take(arg)) app.fail("unknown argument: {s} (usage: lh status [--json | --web])", .{arg});
    }
    page.check(app.io);
    if (page.web) return web.open(app, "/", page);

    const branch = git.currentBranch(app.arena, app.io) catch null;
    var issue_counts: Counts = .{};
    const waits = try db_mod.issues.listWaits(&app.db, app.arena);
    for (try db_mod.issues.list(&app.db, app.arena)) |issue| {
        const is_blocked = issue.blocked_reason != null or (try db_mod.issues.blockersOf(app.arena, waits, issue.id)).len > 0;
        issue_counts.add(issue.state, if (is_blocked) .blocked else null);
    }
    var proposal_counts: Counts = .{};
    for (try db_mod.proposals.list(&app.db, app.arena)) |proposal| proposal_counts.add(proposal.state, proposal.mark);
    const pattern_count = try countPatterns(app);
    const usage = disk_usage.ofProject(app.arena, app.io, ".");
    if (is_json) {
        return print_json.answer(app, try json.text(app.arena, .{
            .repository_name = app.config.repository_name,
            .base_branch = app.config.base_branch,
            .branch = branch,
            .issues = .{ .open = issue_counts.open, .blocked = issue_counts.marks.get(.blocked), .closed = issue_counts.closed },
            .proposals = .{
                .open = proposal_counts.open,
                .draft = proposal_counts.marks.get(.draft),
                .closed = proposal_counts.closed,
                .merged = proposal_counts.marks.get(.merged),
            },
            .patterns = pattern_count,
            .worktree_bytes = usage.worktree_bytes,
            .cache_bytes = usage.cache_bytes,
        }));
    }

    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    const w = &stdout.interface;
    try w.print("Repository: {s}\n", .{app.config.repository_name});
    if (app.config.base_branch.len > 0) try w.print("Base branch: {s}\n", .{app.config.base_branch});
    try w.print("Branch: {s}\n", .{branch orelse "none (detached HEAD)"});

    try w.print("\nIssues: {d} open ({d} blocked), {d} closed\n", .{ issue_counts.open, issue_counts.marks.get(.blocked), issue_counts.closed });
    try w.print("Proposals: {d} open ({d} draft), {d} closed ({d} merged)\n", .{
        proposal_counts.open, proposal_counts.marks.get(.draft), proposal_counts.closed, proposal_counts.marks.get(.merged),
    });
    try w.print("Memory: {d} patterns\n", .{pattern_count});
    try w.print("Worktrees: {f} in {s}/, cache {f} in {s}/\n", .{
        disk_usage.fmtBytes(usage.worktree_bytes), paths.worktrees_dir, disk_usage.fmtBytes(usage.cache_bytes), paths.cache_dir,
    });

    if (issue_counts.open > 0) {
        try w.writeAll("\nIssues:\n");
        try issue_cmd.writeList(app, w, .open, .{});
    }
    if (proposal_counts.open > 0) {
        try w.writeAll("\nProposals:\n");
        try proposal_cmd.writeList(app, w, .open);
    }
    try w.flush();
}

const Counts = struct {
    open: usize = 0,
    closed: usize = 0,
    marks: std.enums.EnumArray(Mark, usize) = .initFill(0),

    fn add(counts: *Counts, state: State, mark: ?Mark) void {
        switch (state) {
            .open => counts.open += 1,
            .closed => counts.closed += 1,
        }
        if (mark) |found| counts.marks.getPtr(found).* += 1;
    }
};

fn countPatterns(app: *App) !usize {
    const content = try patterns.read(app.arena, app.io);
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| count += @intFromBool(std.mem.trim(u8, line, " \r").len > 0);
    return count;
}
