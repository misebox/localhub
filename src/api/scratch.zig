//! The scratch files of a project, for the API and `lh scratch`.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const highlight = @import("../lib/highlight.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const media_types = @import("../lib/media_types.zig");
const repository = @import("repository.zig");
const scratch = @import("../lib/scratch.zig");
const text_file = @import("../lib/text_file.zig");

const Io = std.Io;

pub fn resolve(app: *App, path: []const u8) !scratch.Place {
    return scratch.resolve(app.arena, app.io, path) catch |err| return refuse(app, err, path);
}

/// The folders and files in `path`. The top folder is empty before the first file.
pub fn list(app: *App, path: []const u8) !struct { path: []const u8, entries: []const scratch.Entry } {
    const place = try resolve(app, path);
    const entries: []const scratch.Entry = scratch.list(app.arena, app.io, place) catch |err| switch (err) {
        error.FileNotFound => if (place.isTop()) &.{} else return refuse(app, err, place.path),
        else => return refuse(app, err, place.path),
    };
    return .{ .path = place.path, .entries = entries };
}

/// GET /api/scratch?path=
pub fn viewList(app: *App, path: []const u8) ![]const u8 {
    return json.text(app.arena, try list(app, path));
}

/// The bytes of a file.
pub fn read(app: *App, place: scratch.Place) ![]const u8 {
    if (place.isTop()) return refuse(app, error.IsDir, place.path);
    return scratch.read(app.arena, app.io, place) catch |err| return refuse(app, err, place.path);
}

/// GET /api/scratch/file?path=: the text, formatted if it is Markdown. Other files
/// have only their size: the page shows images from GET /api/scratch/raw.
pub fn viewFile(app: *App, path: []const u8) ![]const u8 {
    const arena = app.arena;
    const place = try resolve(app, path);
    const bytes = try read(app, place);
    const stat = Io.Dir.cwd().statFile(app.io, place.full, .{}) catch |err| return refuse(app, err, place.path);
    const is_text = scratch.isText(bytes);
    const text = if (is_text) bytes else "";
    return json.text(arena, .{
        .path = place.path,
        .size = bytes.len,
        .modified_at = try scratch.timeOf(arena, stat),
        .media_type = media_types.ofName(place.path),
        .is_text = is_text,
        .body = text,
        .revision = try arena.dupe(u8, &text_file.revisionOf(bytes)),
        .lines = try repository.highlightLines(arena, text, highlight.languageOfPath(place.path)),
        .body_html = if (is_text and repository.isMarkdown(place.path)) try markdown.render(arena, text, .{ .db = &app.db, .base = app.base }) else null,
    });
}

/// `revision` null makes a new file; else it replaces the file with that revision.
pub const FileBody = struct { body: []const u8, revision: ?[]const u8 = null };

/// PUT /api/scratch/file?path=
pub fn write(app: *App, path: []const u8, body: FileBody) ![]const u8 {
    const place = try resolve(app, path);
    if (body.revision) |revision| {
        try replace(app, place, body.body, revision);
    } else {
        try create(app, place, body.body);
    }
    return viewFile(app, place.path);
}

pub fn create(app: *App, place: scratch.Place, bytes: []const u8) !void {
    scratch.create(app.io, place, bytes) catch |err| return refuse(app, err, place.path);
}

/// `seen` null replaces any file.
pub fn replace(app: *App, place: scratch.Place, bytes: []const u8, seen: ?[]const u8) !void {
    scratch.replace(app.arena, app.io, place, bytes, seen) catch |err| return refuse(app, err, place.path);
}

pub fn makeFolder(app: *App, path: []const u8) ![]const u8 {
    const place = try resolve(app, path);
    scratch.makeFolder(app.io, place) catch |err| return refuse(app, err, place.path);
    return place.path;
}

/// Gives back where it is now.
pub fn move(app: *App, from: []const u8, to: []const u8) ![]const u8 {
    const source = try resolve(app, from);
    const target = try resolve(app, to);
    scratch.move(app.io, source, target) catch |err| return refuse(app, err, if (err == error.PathAlreadyExists) target.path else source.path);
    return target.path;
}

pub fn delete(app: *App, path: []const u8, is_recursive: bool) ![]const u8 {
    const place = try resolve(app, path);
    scratch.delete(app.io, place, is_recursive) catch |err| return refuse(app, err, place.path);
    return place.path;
}

/// What a change leaves: `{"path": ...}`.
pub fn viewPath(app: *App, path: []const u8) ![]const u8 {
    return json.text(app.arena, .{ .path = path });
}

pub fn search(app: *App, text: []const u8) !struct { query: []const u8, hits: []const scratch.Hit } {
    if (text.len == 0) return app.db.refuse(error.InvalidRequest, "the text to search for is missing", .{});
    return .{ .query = text, .hits = try scratch.search(app.arena, app.io, text) };
}

/// GET /api/scratch/search?q=
pub fn viewSearch(app: *App, text: []const u8) ![]const u8 {
    return json.text(app.arena, try search(app, text));
}

/// Turns what the file system says about `path` into a refusal; gives back any other error.
fn refuse(app: *App, err: anyerror, path: []const u8) anyerror {
    const db = &app.db;
    const name = if (path.len == 0) "the scratch folder" else path;
    return switch (err) {
        error.InvalidPath => db.refuse(error.InvalidRequest, "invalid path: {s} (give one inside .localhub/scratch/, such as notes/plan.md)", .{path}),
        error.TopFolder => db.refuse(error.InvalidRequest, "give a path inside .localhub/scratch/, not the folder itself", .{}),
        error.IntoItself => db.refuse(error.InvalidRequest, "{s} cannot go inside itself", .{path}),
        error.OutsideScratch => db.refuse(error.InvalidRequest, "{s} leads outside .localhub/scratch/", .{path}),
        error.FileNotFound => db.refuse(error.NotFound, "there is no {s} in .localhub/scratch/", .{name}),
        error.PathAlreadyExists => db.refuse(error.InvalidState, "{s} exists already", .{name}),
        error.DirNotEmpty => db.refuse(error.InvalidState, "{s} is not empty", .{name}),
        error.IsDir => db.refuse(error.InvalidRequest, "{s} is a folder", .{name}),
        error.NotDir => db.refuse(error.InvalidRequest, "a part of {s} is a file, not a folder", .{name}),
        error.FileTooBig => db.refuse(error.FileTooLarge, "a scratch file can have {d} MiB at most", .{scratch.max_size >> 20}),
        error.EditConflict => db.refuse(error.EditConflict, "{s} was changed after you opened it", .{name}),
        else => err,
    };
}
