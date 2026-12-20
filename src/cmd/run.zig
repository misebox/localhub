//! `lh run`: runs a command here, and lists, shows and cancels runs.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cleaning = @import("../lib/cleaning.zig");
const cli = @import("../lib/cli.zig");
const commands_api = @import("../api/commands.zig");
const db_mod = @import("../lib/db.zig");
const disk_usage = @import("../lib/disk_usage.zig");
const print_json = @import("print_json.zig");
const running = @import("../lib/running.zig");
const show_mod = @import("show.zig");

const Args = args_mod.Args;
const commands = db_mod.commands;
const jobs = db_mod.jobs;

/// Runs listed without --all.
const listed_runs = 20;

pub const usage =
    \\Usage: lh run <name>
    \\       lh run list [<name>] [--all] [--json]
    \\       lh run show <run> [--json]
    \\       lh run cancel <run>
    \\       lh run clean [--cache]
    \\
    \\  <name>         Run a command in this worktree, as its files are now,
    \\                 uncommitted changes included. The output goes to the
    \\                 terminal and to its log; lh exits with its exit code
    \\  list [<name>]  The newest runs, of one command or of all. --all: every run
    \\  show <run>     A run with its log (the last 1000 lines)
    \\  cancel <run>   Stop a run, and the commands after it in its trigger
    \\  clean          Remove the files git ignores (build output, caches,
    \\                 installed packages) from the run worktrees that no job
    \\                 uses. Tracked files, untracked files that git does not
    \\                 ignore, and the issue worktrees stay. --cache: also empty
    \\                 .localhub/cache/ when no job runs or waits
    \\
    \\--json: list gives {"runs": [...]} with the runs of GET /api/commands/<name>
    \\of `lh serve`; show gives GET /api/runs/<run>.
    \\
    \\Add commands with `lh command add`. Runs that the pages or the triggers start
    \\run in a worktree of lh under .localhub/worktrees/, on the newest commit.
    \\
    \\Every command gets LH_ROOT, the project's root, and LH_CACHE_DIR, the
    \\absolute path of .localhub/cache/, the same in every worktree. Point caches
    \\there to share them: ZIG_LOCAL_CACHE_DIR=$LH_CACHE_DIR/zig zig build
    \\
;

const Subcommand = enum { list, show, cancel, clean };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse return runHere(app, list_args);
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .list => "lh run list [<name>] [--all] [--json]",
        .show => "lh run show <run> [--json]",
        .cancel => "lh run cancel <run>",
        .clean => "lh run clean [--cache]",
    } };
    switch (sub) {
        .list => try list(app, &args),
        .show => {
            const id = parseRun(&args);
            if (args.restIsJson()) return print_json.answer(app, try commands_api.viewRunWithLog(app, id));
            try show(app, id);
        },
        .cancel => {
            const id = onlyRun(&args);
            try running.cancelRun(app, id);
            try app.print("Cancelled run {d}\n", .{id});
        },
        .clean => try clean(app, &args),
    }
}

fn clean(app: *App, args: *Args) !void {
    var with_cache = false;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--cache")) with_cache = true else args.unexpected(arg);
    }
    var plan = try cleaning.plan(app, with_cache);
    const result = result: {
        defer plan.release();
        break :result try cleaning.run(app.arena, app.io, plan);
    };
    for (result.cleaned) |entry| try app.print("Cleaned {s}: {f}\n", .{ entry.path, disk_usage.fmtBytes(entry.freed_bytes) });
    for (result.busy) |path| try app.print("Skipped {s}: a job uses it\n", .{path});
    for (result.failed) |entry| cli.warn(app.io, "could not clean {s}: {s}", .{ entry.path, entry.problem });
    try app.print("Freed {f}\n", .{disk_usage.fmtBytes(result.freed_bytes)});
    if (result.failed.len > 0) {
        app.close();
        std.process.exit(1);
    }
}

fn onlyRun(args: *Args) u32 {
    const id = parseRun(args);
    if (args.next()) |extra| args.unexpected(extra);
    return id;
}

fn parseRun(args: *Args) u32 {
    const text = args.next() orelse args.fail();
    return args_mod.parseNumber(std.mem.trimStart(u8, text, "#")) orelse args.unexpected(text);
}

fn runHere(app: *App, list_args: []const [:0]const u8) !void {
    if (list_args.len > 1) app.fail("unexpected argument: {s} (usage: lh run <name>)", .{list_args[1]});
    const command = try commands.get(&app.db, app.arena, list_args[0]);
    const code = try running.runHere(app, command);
    if (code != 0) {
        cli.warn(app.io, "{s} exited with {d}", .{ command.name, code });
        app.close();
        std.process.exit(code);
    }
}

fn list(app: *App, args: *Args) !void {
    var name: ?[]const u8 = null;
    var limit: u32 = listed_runs;
    var is_json = false;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--all")) {
            limit = std.math.maxInt(u32);
        } else if (args_mod.isFlag(arg, "--json")) {
            is_json = true;
        } else if (args_mod.isOption(arg) or name != null) {
            args.unexpected(arg);
        } else name = arg;
    }
    const command_id = if (name) |wanted| (try commands.get(&app.db, app.arena, wanted)).id else null;
    if (is_json) return print_json.answer(app, try commands_api.listRuns(app, command_id, limit));
    try running.refreshStale(app);
    const entries = try jobs.listRunsOf(&app.db, app.arena, command_id, limit);
    if (entries.len == 0) return app.print("No runs\n", .{});
    for (entries) |entry| {
        try app.print("{d: <5} {t: <11} {s}  {s}  {s}\n", .{
            entry.run.id,
            entry.run.state,
            entry.run.name,
            try describeWhere(app, entry),
            &show_mod.localTime(app, entry.run.started_at),
        });
    }
}

/// "on main at a1b2c3d4e5", "trigger check of #3 at a1b2c3d4e5", ...
pub fn describeWhere(app: *App, entry: jobs.RunEntry) ![]const u8 {
    const commit = if (entry.commit) |hash| hash[0..@min(hash.len, 10)] else "";
    return switch (entry.origin) {
        .cli => std.fmt.allocPrint(app.arena, "here on {s}", .{entry.branch orelse "a detached HEAD"}),
        .shortcut, .branch => std.fmt.allocPrint(app.arena, "on {s} at {s}", .{ entry.branch orelse "", commit }),
        .trigger => if (entry.proposal_id) |id|
            std.fmt.allocPrint(app.arena, "trigger {s} of #{d} at {s}", .{ entry.trigger_name orelse "", id, commit })
        else
            std.fmt.allocPrint(app.arena, "trigger {s} on {s} at {s}", .{ entry.trigger_name orelse "", entry.branch orelse "", commit }),
    };
}

fn show(app: *App, id: u32) !void {
    try running.refreshStale(app);
    const entry = try jobs.getRunEntry(&app.db, app.arena, id);
    try app.print("Run {d}: {s} ({t})\n$ {s}\n{s}, started {s}", .{
        id,
        entry.run.name,
        entry.run.state,
        entry.run.line,
        try describeWhere(app, entry),
        &show_mod.localTime(app, entry.run.started_at),
    });
    if (entry.run.exit_code) |code| try app.print(", exit code {d}", .{code});
    try app.print("\n\n", .{});
    try cli.write(app.io, try running.readLog(app, entry.run));
}

/// `lh hook run-job <id>`: what lh starts in the background, not by hand.
pub fn runJob(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len != 1) app.fail("usage: lh hook run-job <id>", .{});
    const id = args_mod.parseNumber(list_args[0]) orelse app.fail("usage: lh hook run-job <id>", .{});
    try running.runJob(app, id);
}
