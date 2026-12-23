//! Commits, directories and files of the repository.

const std = @import("std");
const Context = @import("context.zig").Context;
const branches = @import("../lib/branches.zig");
const commits = @import("../lib/commits.zig");
const date = @import("../lib/date.zig");
const diffs = @import("diffs.zig");
const git = @import("../lib/git.zig");
const highlight = @import("../lib/highlight.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const media_types = @import("../lib/media_types.zig");
const query_mod = @import("query.zig");

const Allocator = std.mem.Allocator;

/// Where git looks for a NUL to tell that a file is binary.
const binary_check_size = 8000;

pub const Commit = struct {
    hash: []const u8,
    subject: []const u8,
    committed_at: []const u8,
    /// Whether a rebase or an amend took it out of the branch.
    is_replaced: bool = false,
    /// Whether it has two or more parents.
    is_merge: bool,

    pub fn of(arena: Allocator, commit: commits.Commit, is_replaced: bool) !Commit {
        return .{
            .hash = commit.hash,
            .subject = commit.subject,
            .committed_at = try arena.dupe(u8, &date.utc(commit.time)),
            .is_replaced = is_replaced,
            .is_merge = commit.is_merge,
        };
    }

    pub fn all(arena: Allocator, list: []const commits.Commit) ![]const Commit {
        const views = try arena.alloc(Commit, list.len);
        for (list, views) |commit, *view| view.* = try .of(arena, commit, false);
        return views;
    }
};

/// With `path` in the query, only that file of the diff.
pub fn viewCommit(context: Context, ref: []const u8, query: query_mod.Query) ![]const u8 {
    const arena = context.app.arena;
    const path = try query.get(&context.app.db, arena, "path");
    const hash = try context.getCommit(ref);
    const result = try context.git(&.{ "show", "-s", "--no-show-signature", "--no-color", "--format=%ct%x00%s%x00%an%x00%P%x00%b", hash });
    if (!result.success()) return error.GitCommandFailed;
    var fields = std.mem.splitScalar(u8, result.stdout, 0);
    const time = std.fmt.parseInt(i64, fields.first(), 10) catch return error.GitCommandFailed;
    const subject = fields.next() orelse return error.GitCommandFailed;
    const author = fields.next() orelse return error.GitCommandFailed;
    var parents: std.ArrayList([]const u8) = .empty;
    var parent_hashes = std.mem.tokenizeScalar(u8, fields.next() orelse "", ' ');
    while (parent_hashes.next()) |parent| try parents.append(arena, parent);

    const files = try diffs.read(context, if (parents.items.len > 0) parents.items[0] else null, hash, &.{});
    return json.text(arena, .{
        try Commit.of(arena, .{ .hash = hash, .time = time, .subject = subject, .is_merge = parents.items.len >= 2 }, false),
        .{
            .body = std.mem.trim(u8, fields.rest(), "\r\n"),
            .author = author,
            .parents = parents.items,
            .files = try diffs.view(context, files, hash, path),
        },
    });
}

/// The commits that the base branch does not have, and a page of the others.
pub fn listCommits(context: Context, query: query_mod.Query) ![]const u8 {
    const app = context.app;
    const base_branch = try app.baseBranch();
    const ref = try query.get(&app.db, app.arena, "ref") orelse base_branch;
    const page: query_mod.Page = try .of(query, &app.db, app.arena);
    const head = try context.getCommit(ref);
    const base = try context.getCommit(base_branch);

    const own = try commits.log(app.arena, app.io, &.{ head, "--not", base }, &.{});
    var shared: []const commits.Commit = &.{};
    var total: u32 = 0;
    const forks = try context.git(&.{ "merge-base", "--all", base, head });
    if (forks.success()) {
        var args: std.ArrayList([]const u8) = .empty;
        var hashes = std.mem.tokenizeAny(u8, forks.stdout, " \r\n");
        while (hashes.next()) |hash| try args.append(app.arena, hash);
        const count = try context.git(try std.mem.concat(app.arena, []const u8, &.{ &.{ "rev-list", "--count" }, args.items }));
        total = std.fmt.parseInt(u32, std.mem.trim(u8, count.stdout, " \r\n"), 10) catch 0;
        try args.append(app.arena, try std.fmt.allocPrint(app.arena, "--skip={d}", .{page.start()}));
        try args.append(app.arena, try std.fmt.allocPrint(app.arena, "--max-count={d}", .{page.size}));
        shared = try commits.log(app.arena, app.io, args.items, &.{});
    }
    return json.text(app.arena, .{
        .ref = ref,
        .base_branch = base_branch,
        .own_commits = try Commit.all(app.arena, own),
        .shared_commits = try Commit.all(app.arena, shared),
        .page = page.number,
        .per_page = page.size,
        .total = total,
    });
}

const Place = struct { ref: []const u8, commit: []const u8, path: []const u8 };

/// Splits "<branch or commit>/<path>". No branch name can start another one.
fn splitPlace(context: Context, query: query_mod.Query) !Place {
    const app = context.app;
    const at = std.mem.trim(u8, try query.get(&app.db, app.arena, "at") orelse "", "/");
    const listed = try git.runOrFail(app.arena, app.io, &.{ "for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads" });
    var names = std.mem.tokenizeScalar(u8, listed, '\n');
    while (names.next()) |name| {
        if (!std.mem.startsWith(u8, at, name) or (at.len > name.len and at[name.len] != '/')) continue;
        const commit = try branches.tip(app.arena, app.io, name) orelse continue;
        return .{ .ref = name, .commit = commit, .path = std.mem.trimStart(u8, at[name.len..], "/") };
    }
    const slash = std.mem.findScalar(u8, at, '/') orelse at.len;
    return .{
        .ref = at[0..slash],
        .commit = try context.getCommit(at[0..slash]),
        .path = std.mem.trimStart(u8, at[slash..], "/"),
    };
}

const Entry = struct {
    name: []const u8,
    kind: enum { directory, file },

    fn isBefore(_: void, a: Entry, b: Entry) bool {
        if (a.kind != b.kind) return a.kind == .directory;
        return std.ascii.lessThanIgnoreCase(a.name, b.name);
    }
};

pub fn viewTree(context: Context, query: query_mod.Query) ![]const u8 {
    const app = context.app;
    const place = try splitPlace(context, query);
    const name = try std.fmt.allocPrint(app.arena, "{s}:{s}", .{ place.commit, place.path });
    const result = try context.git(&.{ "ls-tree", "-z", "--full-tree", name });
    if (!result.success()) return refuseMissing(context, place);
    var entries: std.ArrayList(Entry) = .empty;
    var records = std.mem.tokenizeScalar(u8, result.stdout, 0);
    while (records.next()) |record| {
        const tab = std.mem.findScalar(u8, record, '\t') orelse continue;
        const is_directory = std.mem.find(u8, record[0..tab], " tree ") != null;
        try entries.append(app.arena, .{ .name = record[tab + 1 ..], .kind = if (is_directory) .directory else .file });
    }
    std.mem.sort(Entry, entries.items, {}, Entry.isBefore);
    return json.text(app.arena, .{ .ref = place.ref, .path = place.path, .entries = entries.items });
}

pub fn viewFile(context: Context, query: query_mod.Query) ![]const u8 {
    const arena = context.app.arena;
    const place = try splitPlace(context, query);
    const text = try context.readFile(place.commit, place.path) orelse return refuseMissing(context, place);
    const is_binary = std.mem.findScalar(u8, text[0..@min(text.len, binary_check_size)], 0) != null;
    const is_markdown = !is_binary and isMarkdown(place.path);
    return json.text(arena, .{
        .ref = place.ref,
        .path = place.path,
        .size = text.len,
        .media_type = media_types.ofName(place.path),
        .is_binary = is_binary,
        .lines = try highlightLines(arena, if (is_binary) "" else text, highlight.languageOfPath(place.path)),
        .html = if (is_markdown) try markdown.render(arena, text, .{ .at = place.ref, .db = &context.app.db, .base = context.app.base }) else null,
    });
}

pub const RawFile = struct { path: []const u8, bytes: []const u8 };

/// The bytes of the file at "<branch or commit>/<path>", for GET /api/raw.
pub fn readRaw(context: Context, query: query_mod.Query) !RawFile {
    const place = try splitPlace(context, query);
    const bytes = try context.readFile(place.commit, place.path) orelse return refuseMissing(context, place);
    return .{ .path = place.path, .bytes = bytes };
}

/// Whether the file at `path` is Markdown, which the pages show formatted.
pub fn isMarkdown(path: []const u8) bool {
    const extension = std.fs.path.extension(path);
    return std.ascii.eqlIgnoreCase(extension, ".md") or std.ascii.eqlIgnoreCase(extension, ".markdown");
}

fn refuseMissing(context: Context, place: Place) error{ OutOfMemory, NotFound } {
    return context.app.db.refuse(error.NotFound, "{s} has no {s}", .{ place.ref, place.path });
}

pub fn highlightLines(arena: Allocator, text: []const u8, language: ?*const highlight.Language) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    if (text.len == 0) return list.items;
    const without_last_break = if (text[text.len - 1] == '\n') text[0 .. text.len - 1] else text;
    var lines = std.mem.splitScalar(u8, without_last_break, '\n');
    while (lines.next()) |line| {
        try list.append(arena, try diffs.lineHtml(arena, std.mem.trimEnd(u8, line, "\r"), language));
    }
    return list.items;
}
