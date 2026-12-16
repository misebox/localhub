//! Diffs with highlighted lines.

const std = @import("std");
const Context = @import("context.zig").Context;
const diff = @import("../lib/diff.zig");
const highlight = @import("../lib/highlight.zig");

const Allocator = std.mem.Allocator;

pub const FileDiff = struct {
    path: []const u8,
    old_path: ?[]const u8,
    change: diff.Status,
    /// The hash of the file after the change; null if it was deleted.
    blob: ?[]const u8,
    is_binary: bool,
    added_count: u32,
    removed_count: u32,
    hunks: []const Hunk,
};

const Hunk = struct { lines: []const Line };

const Line = struct {
    kind: enum { context, added, removed },
    old_number: ?u32,
    new_number: ?u32,
    html: []const u8,
};

/// The changes between two commits or trees, given by their hashes. Without
/// `from`: all files of `to`, which is a commit without a parent.
pub fn read(context: Context, from: ?[]const u8, to: []const u8, options: []const []const u8) ![]const diff.File {
    const common = [_][]const u8{
        "diff-tree",     "--no-commit-id", "-r",              "-p",              "-M", "--full-index", "--no-ext-diff",
        "--no-textconv", "--no-color",     "--src-prefix=a/", "--dst-prefix=b/",
    };
    const range: []const []const u8 = if (from) |commit| &.{ commit, to } else &.{ "--root", to };
    const result = try context.git(try std.mem.concat(context.app.arena, []const u8, &.{ &common, options, range }));
    if (!result.success()) return error.GitCommandFailed;
    return diff.parse(context.app.arena, result.stdout);
}

pub fn view(context: Context, files: []const diff.File, to: []const u8) ![]const FileDiff {
    const views = try context.app.arena.alloc(FileDiff, files.len);
    for (files, views) |file, *file_view| file_view.* = try viewFile(context, file, to);
    return views;
}

fn viewFile(context: Context, file: diff.File, to: []const u8) !FileDiff {
    const arena = context.app.arena;
    const language = highlight.languageOfPath(file.path);
    var added_count: u32 = 0;
    var removed_count: u32 = 0;
    const hunks = try arena.alloc(Hunk, file.hunks.len);
    for (file.hunks, hunks) |hunk, *hunk_view| {
        var lines: std.ArrayList(Line) = try .initCapacity(arena, hunk.lines.len);
        for (hunk.lines) |line| {
            if (line.kind == .note) continue;
            added_count += @intFromBool(line.kind == .add);
            removed_count += @intFromBool(line.kind == .del);
            lines.appendAssumeCapacity(.{
                .kind = switch (line.kind) {
                    .add => .added,
                    .del => .removed,
                    else => .context,
                },
                .old_number = if (line.kind == .add) null else line.old,
                .new_number = if (line.kind == .del) null else line.new,
                .html = try lineHtml(arena, line.text, language),
            });
        }
        hunk_view.* = .{ .lines = lines.items };
    }
    return .{
        .path = file.path,
        .old_path = file.old_path,
        .change = file.status,
        .blob = if (file.status == .deleted) null else file.blob orelse try blobOf(context, to, file.path),
        .is_binary = file.binary,
        .added_count = added_count,
        .removed_count = removed_count,
        .hunks = hunks,
    };
}

pub fn lineHtml(arena: Allocator, line: []const u8, language: ?*const highlight.Language) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    highlight.writeLine(&out.writer, line, language) catch return error.OutOfMemory;
    return out.written();
}

fn blobOf(context: Context, commit: []const u8, path: []const u8) !?[]const u8 {
    const name = try std.fmt.allocPrint(context.app.arena, "{s}:{s}", .{ commit, path });
    const result = try context.git(&.{ "rev-parse", "--verify", "--quiet", name });
    return if (result.success()) std.mem.trim(u8, result.stdout, " \r\n") else null;
}
