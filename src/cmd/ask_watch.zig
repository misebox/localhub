//! `lh hook ask-watch`: the hook that tells a Claude Code session about requests.
//!
//! After a tool (PostToolUse), only about items the session worked on; after a
//! prompt of the user (UserPromptSubmit), about all of them. Errors are ignored,
//! so a failure never blocks Claude Code.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const files = @import("../lib/files.zig");
const Session = @import("../lib/sessions.zig").Session;

const Allocator = std.mem.Allocator;
const Request = db_mod.items.Request;

pub const usage =
    \\Usage: lh hook ask-watch
    \\
    \\PostToolUse and UserPromptSubmit hook: tell the Claude Code session which
    \\requests of `lh agent ask` wait. After a tool, only those for issues and proposals
    \\it worked on. Each request is told once per session. Reads the hook JSON
    \\from stdin.
    \\
;

const Event = enum { PostToolUse, UserPromptSubmit };
const Input = struct { session_id: []const u8, hook_event_name: Event };

pub fn run(gpa: Allocator, arena: Allocator, io: Io, text: []const u8) void {
    tell(gpa, arena, io, text) catch return;
}

fn tell(gpa: Allocator, arena: Allocator, io: Io, text: []const u8) !void {
    const input = try std.json.parseFromSliceLeaky(Input, arena, text, .{ .ignore_unknown_fields = true });
    const session = Session.init(arena, io, input.session_id) orelse return;
    const only_own_items = input.hook_event_name == .PostToolUse;
    if (only_own_items and !try session.hasItems()) return;
    if (!files.exists(io, db_mod.db_path)) return;

    var db: db_mod.Db = try .open(gpa, db_mod.db_path);
    defer db.close();
    const requests = try db_mod.items.listRequests(&db, arena);
    if (requests.len == 0) return;
    const candidates = try arena.alloc(Session.Candidate, requests.len);
    for (requests, candidates) |request, *candidate| candidate.* = .{ .request = request.id, .item = request.item };

    var message: std.Io.Writer.Allocating = .init(arena);
    for (requests, try session.take(candidates, only_own_items)) |request, is_new| {
        if (!is_new) continue;
        // `lh hook session-start` tells agents that requests start with this.
        try message.writer.writeAll("lh hook ask-watch: ");
        try writeRequest(&message.writer, request);
    }
    if (message.written().len == 0) return;
    const output = .{ .hookSpecificOutput = .{
        .hookEventName = input.hook_event_name,
        .additionalContext = message.written(),
    } };
    try cli.write(io, try std.json.Stringify.valueAlloc(arena, output, .{}));
    try cli.write(io, "\n");
}

pub fn writeRequest(w: *std.Io.Writer, request: Request) !void {
    try w.print("{s} asks an agent to look at #{d} ({s})", .{ request.author.name, request.item, request.title });
    if (request.note) |note| try w.print(": {s}", .{note});
    try w.print("\nRun `lh {s} show {d}` to see what changed, and answer there.\n", .{ request.kind.command(), request.item });
}
