const std = @import("std");
const App = @import("../lib/app.zig").App;
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const issue_cmd = @import("issue.zig");
const paths = @import("../lib/paths.zig");
const proposal_cmd = @import("proposal.zig");
const web = @import("web.zig");

const State = db_mod.items.State;

const patterns_path = paths.localhub_dir ++ "/memory/patterns.jsonl";

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    const parsed = try web.takeOptions(app.arena, app.io, args);
    if (parsed.rest.len > 0) app.fail("unknown argument: {s} (usage: lh status [--web])", .{parsed.rest[0]});
    if (parsed.options.web) return web.open(app.gpa, app.io, .home, parsed.options.no_open);

    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    const w = &stdout.interface;
    try w.print("Repository: {s}\n", .{app.config.repository_name});
    if (app.config.base_branch.len > 0) try w.print("Base branch: {s}\n", .{app.config.base_branch});
    const branch = git.currentBranch(app.arena, app.io) catch null;
    try w.print("Branch: {s}\n", .{branch orelse "none (detached HEAD)"});

    const issues = try db_mod.issues.list(&app.db, app.arena);
    const proposals = try db_mod.proposals.list(&app.db, app.arena);
    try w.print("\nIssues: {d} open, {d} blocked, {d} closed\n", .{
        countState(issues, .open), countState(issues, .blocked), countState(issues, .closed),
    });
    try w.print("Proposals: {d} open, {d} draft, {d} merged, {d} closed\n", .{
        countState(proposals, .open), countState(proposals, .draft), countState(proposals, .merged), countState(proposals, .closed),
    });
    try w.print("Memory: {d} patterns\n", .{try countPatterns(app)});

    if (countState(issues, .open) + countState(issues, .blocked) > 0) {
        try w.writeAll("\nIssues:\n");
        try issue_cmd.writeList(app, w, &.{ .open, .blocked });
    }
    if (countState(proposals, .open) + countState(proposals, .draft) > 0) {
        try w.writeAll("\nProposals:\n");
        try proposal_cmd.writeList(app, w, false);
    }
    try w.flush();
}

fn countState(summaries: anytype, state: State) usize {
    var count: usize = 0;
    for (summaries) |summary| count += @intFromBool(summary.state == state);
    return count;
}

fn countPatterns(app: *App) !usize {
    const content = try files.readOptional(app.io, app.arena, patterns_path, 16 << 20) orelse return 0;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| count += @intFromBool(std.mem.trim(u8, line, " \r").len > 0);
    return count;
}
