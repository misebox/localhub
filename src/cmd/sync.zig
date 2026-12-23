//! `lh sync`: what became of the published proposals on GitHub.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const publishing = @import("../lib/publishing.zig");

pub const usage =
    \\Usage: lh sync
    \\
    \\Ask GitHub with `gh pr view` about each open proposal that `lh pr publish`
    \\made a pull request. A merged one is closed with the merge commit, and its
    \\issues that no other proposal needs are closed, as after `lh pr merge`; the
    \\branch is kept. A closed one is closed. Nothing is fetched.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    if (args.len > 0) app.fail("unknown argument: {s} (usage: lh sync)", .{args[0]});
    const published = try db_mod.proposals.listPublishedOpen(&app.db, app.arena);
    if (published.len == 0) return app.print("No published proposals are open.\n", .{});
    var failed: usize = 0;
    for (published) |proposal| {
        const synced = publishing.sync(app, proposal) catch |err| switch (err) {
            error.FileNotFound => app.fail("gh is not installed: https://cli.github.com", .{}),
            else => return err,
        };
        switch (synced) {
            .merged => |merged| {
                try app.print("#{d} merged on GitHub ({s})\n", .{ proposal.id, merged.commit[0..@min(merged.commit.len, 7)] });
                for (merged.closed_issues) |issue| try app.print("Closed #{d}\n", .{issue});
            },
            .closed => try app.print("#{d} closed on GitHub\n", .{proposal.id}),
            .open => try app.print("#{d} still open\n", .{proposal.id}),
            .failure => |text| {
                cli.warn(app.io, "#{d}: {s}", .{ proposal.id, text });
                failed += 1;
            },
        }
    }
    if (failed > 0) app.fail("gh failed for {d} of {d} proposals", .{ failed, published.len });
}
