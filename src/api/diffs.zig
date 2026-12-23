//! Diffs with highlighted lines. Large and generated files come without their
//! lines, so that a diff of thousands of files stays small enough for a page.

const std = @import("std");
const Context = @import("context.zig").Context;
const diff = @import("../lib/diff.zig");
const glob = @import("../lib/glob.zig");
const highlight = @import("../lib/highlight.zig");

const Allocator = std.mem.Allocator;

/// A file with more changed lines or more text is folded as large.
const max_file_changes = 1000;
const max_file_bytes = 100 * 1024;
/// The files of one diff show at most this many lines in all.
const max_total_lines = 20_000;
/// A file asked for by its path shows at most this much.
const max_loaded_lines = 20_000;
const max_loaded_bytes = 2 * 1024 * 1024;

/// Generated, vendored and lock files, as `glob` patterns.
const generated_patterns = [_][]const u8{
    "**/__generated__/**", "**/dist/**",           "**/vendor/**",      "**/node_modules/**",
    "**/*.lock",           "**/package-lock.json", "**/pnpm-lock.yaml", "**/go.sum",
    "**/*_pb.js",          "**/*_pb.d.ts",         "**/*.pb.go",        "**/*.min.js",
    "**/*.min.css",        "**/*.map",
};

/// Why a file comes without its lines.
pub const Fold = enum {
    /// Generated, vendored or a lock file.
    generated,
    /// Over the limits of one file; it can be asked for by its path.
    large,
    /// Over the limit of the whole diff; it can be asked for by its path.
    total,
    /// Over the limit even when asked for by its path.
    huge,
};

pub const FileDiff = struct {
    path: []const u8,
    old_path: ?[]const u8,
    change: diff.Status,
    /// The hash of the file after the change; null if it was deleted.
    blob: ?[]const u8,
    is_binary: bool,
    added_count: u32,
    removed_count: u32,
    /// Null if the hunks are there.
    folded: ?Fold,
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

/// Without `path`: all files, folded where the limits say. With it: only that
/// file, folded only if it is huge.
pub fn view(context: Context, files: []const diff.File, to: []const u8, path: ?[]const u8) ![]const FileDiff {
    if (path) |wanted| {
        for (files) |file| {
            if (std.mem.eql(u8, file.path, wanted)) return viewLoaded(context, &.{file}, to);
        }
        return context.app.db.refuse(error.NotFound, "the diff has no file {s}", .{wanted});
    }
    const arena = context.app.arena;
    const patterns = try generatedPatterns(context, to);
    const views = try arena.alloc(FileDiff, files.len);
    var shown: usize = 0;
    for (files, views) |file, *file_view| {
        const size: Size = .of(file);
        const fold = foldOf(size, try glob.matches(arena, patterns, file.path), shown);
        if (fold == null) shown += size.lines;
        file_view.* = try viewFile(context, file, to, fold);
    }
    return views;
}

/// All of `files`, folded only if huge.
pub fn viewLoaded(context: Context, files: []const diff.File, to: []const u8) ![]const FileDiff {
    const views = try context.app.arena.alloc(FileDiff, files.len);
    for (files, views) |file, *file_view| {
        file_view.* = try viewFile(context, file, to, if (Size.of(file).isHuge()) .huge else null);
    }
    return views;
}

const Size = struct {
    lines: usize = 0,
    changes: usize = 0,
    bytes: usize = 0,

    fn of(file: diff.File) Size {
        var size: Size = .{};
        for (file.hunks) |hunk| for (hunk.lines) |line| {
            if (line.kind == .note) continue;
            size.lines += 1;
            size.changes += @intFromBool(line.kind != .context);
            size.bytes += line.text.len;
        };
        return size;
    }

    fn isHuge(size: Size) bool {
        return size.lines > max_loaded_lines or size.bytes > max_loaded_bytes;
    }
};

/// Why a file of `size` is folded when `shown` lines of the diff come before it.
fn foldOf(size: Size, is_generated: bool, shown: usize) ?Fold {
    if (size.lines == 0) return null;
    if (size.isHuge()) return .huge;
    if (is_generated) return .generated;
    if (size.changes > max_file_changes or size.bytes > max_file_bytes) return .large;
    if (shown + size.lines > max_total_lines) return .total;
    return null;
}

/// The generated patterns, then the `linguist-generated` lines of the
/// `.gitattributes` at the top of `commit`.
fn generatedPatterns(context: Context, commit: []const u8) ![]const []const u8 {
    const text = try context.readFile(commit, ".gitattributes") orelse return &generated_patterns;
    return parseAttributes(context.app.arena, text);
}

fn parseAttributes(arena: Allocator, text: []const u8) ![]const []const u8 {
    var patterns: std.ArrayList([]const u8) = .empty;
    try patterns.appendSlice(arena, &generated_patterns);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        const pattern = words.next() orelse continue;
        if (pattern[0] == '#' or pattern[0] == '"') continue;
        while (words.next()) |word| {
            const is_set = std.mem.eql(u8, word, "linguist-generated") or std.mem.eql(u8, word, "linguist-generated=true");
            const is_unset = std.mem.eql(u8, word, "-linguist-generated") or std.mem.eql(u8, word, "!linguist-generated") or
                std.mem.eql(u8, word, "linguist-generated=false");
            if (!is_set and !is_unset) continue;
            // As in .gitattributes, a name without a slash matches in any directory.
            const anywhere = std.mem.indexOfScalar(u8, pattern, '/') == null;
            const body = if (anywhere) pattern else std.mem.trimStart(u8, pattern, "/");
            try patterns.append(arena, try std.mem.concat(arena, u8, &.{ if (is_unset) "!" else "", if (anywhere) "**/" else "", body }));
        }
    }
    return patterns.items;
}

fn viewFile(context: Context, file: diff.File, to: []const u8, folded: ?Fold) !FileDiff {
    const arena = context.app.arena;
    const language = highlight.languageOfPath(file.path);
    var added_count: u32 = 0;
    var removed_count: u32 = 0;
    for (file.hunks) |hunk| for (hunk.lines) |line| {
        added_count += @intFromBool(line.kind == .add);
        removed_count += @intFromBool(line.kind == .del);
    };
    const hunks = try arena.alloc(Hunk, if (folded == null) file.hunks.len else 0);
    for (file.hunks[0..hunks.len], hunks) |hunk, *hunk_view| {
        var lines: std.ArrayList(Line) = try .initCapacity(arena, hunk.lines.len);
        for (hunk.lines) |line| {
            if (line.kind == .note) continue;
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
        .folded = folded,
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

const testing = std.testing;

test "foldOf" {
    const small: Size = .{ .lines = 10, .changes = 4, .bytes = 300 };
    try testing.expectEqual(null, foldOf(small, false, 0));
    try testing.expectEqual(Fold.generated, foldOf(small, true, 0));
    try testing.expectEqual(null, foldOf(.{}, true, 0));
    try testing.expectEqual(Fold.large, foldOf(.{ .lines = 1001, .changes = 1001, .bytes = 1000 }, false, 0));
    try testing.expectEqual(Fold.large, foldOf(.{ .lines = 10, .changes = 10, .bytes = max_file_bytes + 1 }, false, 0));
    try testing.expectEqual(null, foldOf(small, false, max_total_lines - 10));
    try testing.expectEqual(Fold.total, foldOf(small, false, max_total_lines - 9));
    try testing.expectEqual(Fold.huge, foldOf(.{ .lines = max_loaded_lines + 1 }, true, 0));
}

test "generated files" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const patterns = try parseAttributes(arena.allocator(),
        \\# Comment
        \\*.gen.ts linguist-generated
        \\/api/schema.ts linguist-generated=true text
        \\vendor/own/** -linguist-generated
        \\*.ts diff
    );
    const cases = [_]struct { []const u8, bool }{
        .{ "web/src/__generated__/graphql.ts", true },
        .{ "bun.lock", true },
        .{ "a/Cargo.lock", true },
        .{ "package-lock.json", true },
        .{ "proto/user_pb.d.ts", true },
        .{ "server/user.pb.go", true },
        .{ "public/app.min.js", true },
        .{ "dist/index.js", true },
        .{ "src/lib/a.gen.ts", true },
        .{ "api/schema.ts", true },
        .{ "src/api/schema.ts", false },
        .{ "vendor/own/main.go", false },
        .{ "vendor/other/main.go", true },
        .{ "src/main.ts", false },
        .{ "src/distance.ts", false },
    };
    for (cases) |case| {
        const got = try glob.matches(arena.allocator(), patterns, case[0]);
        if (got != case[1]) {
            std.debug.print("{s}: expected {}, got {}\n", .{ case[0], case[1], got });
            return error.TestUnexpectedResult;
        }
    }
}
