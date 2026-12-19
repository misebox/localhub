//! The labels of the project, under /api/labels.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const db_mod = @import("../lib/db.zig");
const json = @import("../lib/json.zig");

const labels = db_mod.labels;

pub fn list(app: *App) ![]const u8 {
    return json.text(app.arena, .{
        .labels = try labels.list(&app.db, app.arena),
        .colors = std.enums.values(labels.Color),
        .max_count = labels.max_count,
        .max_name = labels.max_name,
    });
}

/// The name of a new label, and its color; without one it gets the color that the fewest labels have.
pub const NewLabel = struct { name: []const u8, color: ?[]const u8 = null };

pub fn create(app: *App, body: NewLabel) ![]const u8 {
    try app.begin();
    const label = try labels.create(&app.db, app.arena, body.name, app.by);
    if (body.color) |color| _ = try labels.setColor(&app.db, app.arena, label.name, try labels.parseColor(&app.db, color));
    try app.commit();
    return list(app);
}

/// A new name, a new color, or both.
pub const Body = struct { name: ?[]const u8 = null, color: ?[]const u8 = null };

pub fn change(app: *App, name: []const u8, body: Body) ![]const u8 {
    try app.begin();
    var current = name;
    if (body.color) |color| current = (try labels.setColor(&app.db, app.arena, current, try labels.parseColor(&app.db, color))).name;
    if (body.name) |new_name| _ = try labels.rename(&app.db, app.arena, current, new_name);
    try app.commit();
    return list(app);
}

pub fn delete(app: *App, name: []const u8) ![]const u8 {
    try app.begin();
    try labels.delete(&app.db, app.arena, name);
    try app.commit();
    return list(app);
}
