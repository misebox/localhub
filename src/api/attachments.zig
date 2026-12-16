//! Adds, deletes and previews attached files.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const Context = @import("context.zig").Context;
const attachments = @import("../lib/db.zig").attachments;
const files = @import("../lib/files.zig");
const highlight = @import("../lib/highlight.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const media_types = @import("../lib/media_types.zig");
const repository = @import("repository.zig");

/// Belongs in a transaction.
pub fn add(app: *App, item: u32, sent_name: []const u8, content: []const u8) !void {
    if (content.len > files.max_attached_size) return app.db.refuse(error.FileTooLarge, "a file can be 100 MB at most", .{});
    const name = std.fs.path.basename(sent_name);
    for (name) |c| if (std.ascii.isControl(c)) return app.db.refuse(error.InvalidRequest, "invalid file name", .{});
    if (name.len == 0) return app.db.refuse(error.InvalidRequest, "the file has no name", .{});
    const sha256 = try files.store(app.arena, app.io, content);
    _ = try attachments.add(&app.db, app.arena, item, .{
        .name = name,
        .media_type = media_types.ofName(name),
        .size = content.len,
        .sha256 = &sha256,
    }, app.by);
}

/// Returns the item it was attached to.
pub fn delete(app: *App, id: u32) !u32 {
    try app.begin();
    const attachment = try attachments.get(&app.db, app.arena, id);
    const unused = try attachments.delete(&app.db, app.arena, id, app.by);
    try app.db.commit();
    defer app.releaseLock();
    // Still under the lock, so that nobody attaches the same content meanwhile.
    if (unused) |sha256| try files.deleteAttached(app.arena, app.io, sha256);
    return attachment.item;
}

/// The highlighted text, and the formatted one of a Markdown file.
pub fn preview(context: Context, id: u32) ![]const u8 {
    const app = context.app;
    const attachment = try attachments.get(&app.db, app.arena, id);
    const path = try files.attachedPath(app.arena, attachment.sha256);
    const text = try files.readOptional(app.io, app.arena, path, files.max_attached_size + 1) orelse
        return app.db.refuse(error.NotFound, "the content of {s} is missing", .{attachment.name});
    const lines = try repository.highlightLines(app.arena, text, highlight.languageOfPath(attachment.name));
    const is_markdown = std.mem.eql(u8, attachment.media_type, "text/markdown");
    return json.text(app.arena, .{
        .source_html = try std.mem.join(app.arena, "\n", lines),
        .body_html = if (is_markdown) try markdown.render(app.arena, text, .{ .at = null, .db = &app.db }) else null,
    });
}
