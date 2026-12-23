const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const date = @import("../lib/date.zig");
const paths = @import("../lib/paths.zig");
const print_json = @import("print_json.zig");
const desk = @import("../lib/desk.zig");
const desk_api = @import("../api/desk.zig");

const Io = std.Io;

pub const usage =
    \\Usage: lh desk <subcommand> [args]
    \\
    \\Subcommands:
    \\  list [<folder>] [--json]          Folders, then files, with size and time
    \\  show <path> [--json]              Print a text file
    \\  add <path> --file <from> | --body <text>
    \\                                    Make a file; fails if there is one
    \\  edit <path> --file <from> | --body <text>
    \\                                    Replace the text of a file
    \\  mkdir <folder>                    Make a folder
    \\  mv <from> <to>                    Move or rename; never over another
    \\  delete <path> [--recursive]       Delete a file, or a folder: an empty one
    \\                                    unless --recursive
    \\  search <text> [--json]            Search names and lines of text files, in
    \\                                    any case: "path:line: text", or "path"
    \\
    \\The files of the project that are not committed: notes, logs, research, data.
    \\They are plain files in .localhub/desk/, which any editor opens too. Paths
    \\are inside it, such as notes/plan.md; missing folders are made on the way.
    \\--json: as GET /api/desk, /api/desk/file and /api/desk/search of
    \\`lh serve` answer.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    if (args.len == 0) return cli.write(app.io, usage);
    const sub = args[0];
    const rest = args[1..];
    if (std.mem.eql(u8, sub, "list")) return list(app, rest);
    if (std.mem.eql(u8, sub, "show")) return show(app, rest);
    if (std.mem.eql(u8, sub, "add")) return write(app, rest, .add);
    if (std.mem.eql(u8, sub, "edit")) return write(app, rest, .edit);
    if (std.mem.eql(u8, sub, "mkdir")) return makeFolder(app, rest);
    if (std.mem.eql(u8, sub, "mv")) return move(app, rest);
    if (std.mem.eql(u8, sub, "delete")) return delete(app, rest);
    if (std.mem.eql(u8, sub, "search")) return search(app, rest);
    cli.fail(app.io, "unknown desk subcommand: {s} (run `lh desk --help`)", .{sub});
}

/// The one argument that is not an option, and whether `--json` follows or comes before it.
const Single = struct { value: ?[]const u8 = null, is_json: bool = false };

fn readSingle(app: *App, args: []const [:0]const u8, line: []const u8) Single {
    var found: Single = .{};
    for (args) |arg| {
        if (args_mod.isFlag(arg, "--json")) {
            found.is_json = true;
        } else if (found.value == null and !args_mod.isOption(arg)) {
            found.value = arg;
        } else {
            cli.fail(app.io, "unexpected argument: {s} (usage: {s})", .{ arg, line });
        }
    }
    return found;
}

fn list(app: *App, args: []const [:0]const u8) !void {
    const found = readSingle(app, args, "lh desk list [<folder>] [--json]");
    const folder = found.value orelse "";
    if (found.is_json) return print_json.answer(app, try desk_api.viewList(app, folder));
    const listed = try desk_api.list(app, folder);
    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(app.io, &buf);
    try writeEntries(app, &fw.interface, listed.path, listed.entries);
    try fw.interface.flush();
}

/// "2026-12-23 17:50   1234  notes.md", a folder with "-" and a slash.
fn writeEntries(app: *App, w: *Io.Writer, folder: []const u8, entries: []const desk.Entry) !void {
    if (entries.len == 0) {
        if (folder.len > 0) return w.print("{s}/ is empty.\n", .{folder});
        return w.writeAll("No desk files. Add one with `lh desk add <path> --body <text>`.\n");
    }
    var width: usize = 1;
    for (entries) |entry| width = @max(width, std.fmt.count("{d}", .{entry.size}));
    for (entries) |entry| {
        const local = date.minute(app.arena, app.io, date.parseUtc(entry.modified_at) orelse 0);
        const is_folder = entry.kind == .directory;
        try w.print("{s}  ", .{local});
        try w.splatByteAll(' ', width - if (is_folder) 1 else std.fmt.count("{d}", .{entry.size}));
        if (is_folder) {
            try w.print("-  {s}/\n", .{entry.name});
        } else {
            try w.print("{d}  {s}\n", .{ entry.size, entry.name });
        }
    }
}

fn show(app: *App, args: []const [:0]const u8) !void {
    const line = "lh desk show <path> [--json]";
    const found = readSingle(app, args, line);
    const path = found.value orelse cli.fail(app.io, "usage: {s}", .{line});
    if (found.is_json) return print_json.answer(app, try desk_api.viewFile(app, path));
    const place = try desk_api.resolve(app, path);
    const bytes = try desk_api.read(app, place);
    if (!desk.isText(bytes)) cli.fail(app.io, "{s} is not a text file: open it in {s}/", .{ place.path, desk.dir });
    try cli.write(app.io, bytes);
}

fn write(app: *App, args: []const [:0]const u8, comptime action: enum { add, edit }) !void {
    const line = "lh desk " ++ @tagName(action) ++ " <path> --file <from> | --body <text>";
    var parsed: args_mod.Args = .{ .io = app.io, .list = args, .usage = line };
    var path: ?[]const u8 = null;
    var text: ?[]const u8 = null;
    while (parsed.next()) |arg| {
        if (parsed.option(arg, "--body")) |body| {
            if (text != null) parsed.fail();
            text = body;
        } else if (parsed.option(arg, "--file")) |from| {
            if (text != null) parsed.fail();
            text = try readFile(app, from);
        } else if (path == null and !args_mod.isOption(arg)) {
            path = arg;
        } else parsed.unexpected(arg);
    }
    const place = try desk_api.resolve(app, path orelse parsed.fail());
    const bytes = text orelse parsed.fail();
    switch (action) {
        .add => {
            try desk_api.create(app, place, bytes);
            try app.print("Added {s}\n", .{place.path});
        },
        .edit => {
            try desk_api.replace(app, place, bytes, null);
            try app.print("Saved {s}\n", .{place.path});
        },
    }
}

fn readFile(app: *App, path: []const u8) ![]const u8 {
    const full = try paths.fromInvocation(app.arena, path);
    return Io.Dir.cwd().readFileAlloc(app.io, full, app.arena, .limited(desk.max_size + 1)) catch |err| switch (err) {
        error.StreamTooLong => cli.fail(app.io, "a desk file can have {d} MiB at most", .{desk.max_size >> 20}),
        else => cli.fail(app.io, "cannot read {s}: {t}", .{ path, err }),
    };
}

fn makeFolder(app: *App, args: []const [:0]const u8) !void {
    if (args.len != 1 or args_mod.isOption(args[0])) cli.fail(app.io, "usage: lh desk mkdir <folder>", .{});
    try app.print("Made {s}/\n", .{try desk_api.makeFolder(app, args[0])});
}

fn move(app: *App, args: []const [:0]const u8) !void {
    if (args.len != 2 or args_mod.isOption(args[0]) or args_mod.isOption(args[1])) cli.fail(app.io, "usage: lh desk mv <from> <to>", .{});
    const to = try desk_api.move(app, args[0], args[1]);
    try app.print("Moved {s} to {s}\n", .{ args[0], to });
}

fn delete(app: *App, args: []const [:0]const u8) !void {
    const line = "lh desk delete <path> [--recursive]";
    var path: ?[]const u8 = null;
    var is_recursive = false;
    for (args) |arg| {
        if (args_mod.isFlag(arg, "--recursive")) {
            is_recursive = true;
        } else if (path == null and !args_mod.isOption(arg)) {
            path = arg;
        } else {
            cli.fail(app.io, "unexpected argument: {s} (usage: {s})", .{ arg, line });
        }
    }
    const deleted = try desk_api.delete(app, path orelse cli.fail(app.io, "usage: {s}", .{line}), is_recursive);
    try app.print("Deleted {s}\n", .{deleted});
}

fn search(app: *App, args: []const [:0]const u8) !void {
    const line = "lh desk search <text> [--json]";
    const found = readSingle(app, args, line);
    const text = found.value orelse cli.fail(app.io, "usage: {s}", .{line});
    if (found.is_json) return print_json.answer(app, try desk_api.viewSearch(app, text));
    const result = try desk_api.search(app, text);
    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(app.io, &buf);
    const w = &fw.interface;
    if (result.hits.len == 0) try w.writeAll("No matches.\n");
    for (result.hits) |hit| {
        if (hit.line) |number| {
            try w.print("{s}:{d}: {s}\n", .{ hit.path, number, hit.text orelse "" });
        } else {
            try w.print("{s}\n", .{hit.path});
        }
    }
    try w.flush();
}
