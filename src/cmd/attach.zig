//! `lh attach`: copies files into `.localhub/files/` and adds them to an item.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const attachments = @import("../lib/db.zig").attachments;
const files = @import("../lib/files.zig");
const media_types = @import("../lib/media_types.zig");
const paths = @import("../lib/paths.zig");

const files_dir = paths.localhub_dir ++ "/files";
const max_size = 100 << 20;
const webp_quality = "85";

pub const usage =
    \\Usage: lh attach <id> <file>... [--original]
    \\
    \\Attach files to an issue or a proposal and print the Markdown that shows them.
    \\A PNG or JPEG is stored as WebP if `cwebp` is installed and makes it smaller;
    \\--original keeps it as it is. A file can be 100 MB at most.
    \\
;

const File = struct { name: []const u8, content: []const u8 };

pub fn run(app: *App, list: []const [:0]const u8) anyerror!void {
    var args: args_mod.Args = .{ .io = app.io, .list = list, .usage = "lh attach <id> <file>... [--original]" };
    const id_text = args.next() orelse args.fail();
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
        const sha256 = std.fmt.bytesToHex(hash(file.content), .lower);
        try store(app, &sha256, file.content);
        const id = try attachments.add(&app.db, app.arena, target.item, .{
            .name = file.name,
            .media_type = media_types.ofName(file.name),
            .size = file.content.len,
            .sha256 = &sha256,
        }, app.by);
        const mark = if (std.mem.startsWith(u8, media_types.ofName(file.name), "image/")) "!" else "";
        try app.print("{s}[{s}](/files/{d}/{s})\n", .{ mark, file.name, id, file.name });
    }
    try app.commit();
}

fn read(app: *App, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(app.io, path, app.arena, .limited(max_size + 1)) catch |err| switch (err) {
        error.StreamTooLong => app.fail("{s} is larger than 100 MB", .{path}),
        else => app.fail("cannot read {s}: {t}", .{ path, err }),
    };
}

fn hash(content: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(content, &digest, .{});
    return digest;
}

fn store(app: *App, sha256: []const u8, content: []const u8) !void {
    const path = try std.fs.path.join(app.arena, &.{ files_dir, sha256 });
    if (files.exists(app.io, path)) return;
    try std.Io.Dir.cwd().createDirPath(app.io, files_dir);
    try files.writeAtomic(app.io, path, content);
}

/// The image as WebP if that is smaller, else the file as it is.
fn shrink(app: *App, path: []const u8, original: File) !File {
    const media_type = media_types.ofName(original.name);
    if (!std.mem.eql(u8, media_type, "image/png") and !std.mem.eql(u8, media_type, "image/jpeg")) return original;
    const result = std.process.run(app.arena, app.io, .{
        .argv = &.{ "cwebp", "-quiet", "-metadata", "icc", "-q", webp_quality, "-o", "-", "--", path },
        .stdout_limit = .limited(max_size),
    }) catch return original;
    if (result.term != .exited or result.term.exited != 0) return original;
    if (result.stdout.len == 0 or result.stdout.len >= original.content.len) return original;
    const stem = std.fs.path.stem(original.name);
    return .{ .name = try std.fmt.allocPrint(app.arena, "{s}.webp", .{stem}), .content = result.stdout };
}
