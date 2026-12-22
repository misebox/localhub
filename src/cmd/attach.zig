//! `lh attach`: copies files into the database and adds them to an item, or
//! deletes attached ones.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const attachments = @import("../lib/db.zig").attachments;
const media_types = @import("../lib/media_types.zig");
const paths = @import("../lib/paths.zig");
const refs = @import("../lib/refs.zig");

const max_size = attachments.max_size;
/// A PNG keeps every pixel, as a screenshot is sharper and smaller so; a JPEG stays lossy.
const png_options: []const []const u8 = &.{"-lossless"};
const jpeg_options: []const []const u8 = &.{ "-q", "85" };

pub const usage =
    \\Usage: lh attach <id> <file>... [--original]
    \\       lh attach --delete <number>...
    \\
    \\Attach files to an issue or a proposal and print the Markdown that shows them.
    \\A PNG or JPEG is stored as WebP if `cwebp` is installed and makes it smaller
    \\(lossless for a PNG); --original keeps it as it is. A file can be 100 MB at most.
    \\
    \\--delete removes files you attached, for good. The number is the one in the
    \\file's address: 5 for /files/5/screen.png. `lh show <id>` lists them.
    \\
;

const File = struct { name: []const u8, content: []const u8 };

pub fn run(app: *App, list: []const [:0]const u8) anyerror!void {
    var args: args_mod.Args = .{ .io = app.io, .list = list, .usage = "lh attach <id> <file>... [--original] | --delete <number>..." };
    const id_text = args.next() orelse args.fail();
    if (args_mod.isFlag(id_text, "--delete")) return delete(app, &args);
    const target = args_mod.parseTarget(id_text) orelse args.unexpected(id_text);
    if (target.comment != null) args.unexpected(id_text);
    var keeps_original = false;
    var sources: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--original")) {
            keeps_original = true;
        } else if (args_mod.isOption(arg)) {
            args.unexpected(arg);
        } else try sources.append(app.arena, arg);
    }
    if (sources.items.len == 0) args.fail();

    const contents = try app.arena.alloc(File, sources.items.len);
    for (sources.items, contents) |source, *file| {
        const path = try paths.fromInvocation(app.arena, source);
        const original: File = .{ .name = std.fs.path.basename(path), .content = try read(app, path) };
        file.* = if (keeps_original) original else try shrink(app, path, original);
    }
    try app.begin();
    for (contents) |file| {
        const media_type = media_types.ofName(file.name);
        const id = try attachments.add(&app.db, app.arena, target.item, .{
            .name = file.name,
            .media_type = media_type,
            .content = file.content,
        }, app.by);
        const mark = if (std.mem.startsWith(u8, media_type, "image/")) "!" else "";
        try app.print("{s}[{s}]({s})\n", .{ mark, file.name, try refs.fileUrl(app.arena, id, file.name) });
    }
    try app.commit();
}

fn delete(app: *App, args: *args_mod.Args) !void {
    var numbers: std.ArrayList(u32) = .empty;
    while (args.next()) |text| try numbers.append(app.arena, args_mod.parseNumber(text) orelse args.unexpected(text));
    if (numbers.items.len == 0) args.fail();
    try app.begin();
    const deleted = try app.arena.alloc(attachments.Attachment, numbers.items.len);
    for (numbers.items, deleted) |number, *attachment| {
        attachment.* = try attachments.get(&app.db, app.arena, number);
        try attachments.delete(&app.db, app.arena, number, app.by);
    }
    try app.commit();
    for (deleted) |attachment| try app.print("Deleted {s} from #{d}\n", .{ attachment.name, attachment.item });
}

fn read(app: *App, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(app.io, path, app.arena, .limited(max_size + 1)) catch |err| switch (err) {
        error.StreamTooLong => app.fail("{s} is larger than 100 MB", .{path}),
        else => app.fail("cannot read {s}: {t}", .{ path, err }),
    };
}

/// The image as WebP if that is smaller, else the file as it is.
fn shrink(app: *App, path: []const u8, original: File) !File {
    const media_type = media_types.ofName(original.name);
    const options = if (std.mem.eql(u8, media_type, "image/png"))
        png_options
    else if (std.mem.eql(u8, media_type, "image/jpeg"))
        jpeg_options
    else
        return original;
    const argv = try std.mem.concat(app.arena, []const u8, &.{ &.{ "cwebp", "-quiet", "-metadata", "icc" }, options, &.{ "-o", "-", "--", path } });
    const result = std.process.run(app.arena, app.io, .{
        .argv = argv,
        .stdout_limit = .limited(max_size),
    }) catch return original;
    if (result.term != .exited or result.term.exited != 0) return original;
    if (result.stdout.len == 0 or result.stdout.len >= original.content.len) return original;
    const stem = std.fs.path.stem(original.name);
    return .{ .name = try std.fmt.allocPrint(app.arena, "{s}.webp", .{stem}), .content = result.stdout };
}
