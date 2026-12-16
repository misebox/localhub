//! `--json`: prints what the API answers.

const App = @import("../lib/app.zig").App;
const Context = @import("../api/context.zig").Context;
const GitCache = @import("../lib/git_cache.zig").GitCache;
const items_view = @import("../api/items.zig");
const lists = @import("../api/lists.zig");
const Visit = @import("../lib/visit.zig").Visit;

/// Adds the fields of `visit`.
pub fn item(app: *App, id: u32, visit: Visit) !void {
    var cache: GitCache = .init(app.gpa);
    defer cache.deinit();
    try app.print("{s}\n", .{try items_view.view(.{ .app = app, .cache = &cache }, id, visit)});
}

/// `list` is one of the functions of lists.zig. `state` is as in the API.
pub fn all(app: *App, list: *const fn (Context, lists.Options) anyerror![]const u8, state: []const u8) !void {
    var cache: GitCache = .init(app.gpa);
    defer cache.deinit();
    try app.print("{s}\n", .{try list(.{ .app = app, .cache = &cache }, .{ .state = state })});
}
