//! Answers the requests under `/api/`.

const std = @import("std");
const attachments = @import("attachments.zig");
const commands_api = @import("commands.zig");
const conflicts = @import("conflicts.zig");
const Context = @import("context.zig").Context;
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const diffs = @import("diffs.zig");
const items_view = @import("items.zig");
const json = @import("../lib/json.zig");
const labels_api = @import("labels.zig");
const lists = @import("lists.zig");
const merging = @import("../lib/merging.zig");
const publishing = @import("../lib/publishing.zig");
const project = @import("project.zig");
const query_mod = @import("query.zig");
const refs = @import("../lib/refs.zig");
const repository = @import("repository.zig");
const desk_api = @import("desk.zig");
const templates = @import("../lib/templates.zig");
const triggering = @import("../lib/triggering.zig");
const updating = @import("../lib/updating.zig");

const Allocator = std.mem.Allocator;
const App = @import("../lib/app.zig").App;
const Status = std.http.Status;
const comments = db_mod.comments;
const items = db_mod.items;
const issues = db_mod.issues;
const proposals = db_mod.proposals;

pub const Request = struct {
    method: std.http.Method,
    /// Without the query: "/api/issues/13".
    path: []const u8,
    query: query_mod.Query = .{},
    body: []const u8 = "",
};

pub const Answer = struct { status: Status, body: []const u8 };

pub fn answer(context: Context, request: Request) !Answer {
    const body = route(context, request) catch |err| {
        const failure = describe(err) orelse {
            std.log.err("{t} {s}: {t}", .{ request.method, request.path, err });
            return refusal(context.app.arena, .internal_server_error, "internal_error", @errorName(err));
        };
        return refusal(context.app.arena, failure.status, failure.code, context.app.db.refusal);
    };
    return .{ .status = .ok, .body = body };
}

pub fn refusal(arena: Allocator, status: Status, code: []const u8, message: []const u8) !Answer {
    return .{ .status = status, .body = try json.text(arena, .{ .@"error" = .{ .code = code, .message = message } }) };
}

const Failure = struct { status: Status, code: []const u8 };

/// Null if it is not a rule of lh that stopped the request.
fn describe(err: anyerror) ?Failure {
    return switch (err) {
        error.InvalidRequest => .{ .status = .bad_request, .code = "invalid_request" },
        error.NotFound => .{ .status = .not_found, .code = "not_found" },
        error.NotAuthor => .{ .status = .forbidden, .code = "not_author" },
        error.FileTooLarge => .{ .status = .payload_too_large, .code = "file_too_large" },
        error.EditConflict => .{ .status = .conflict, .code = "edit_conflict" },
        error.InvalidState => .{ .status = .conflict, .code = "invalid_state" },
        error.BranchHasProposal => .{ .status = .conflict, .code = "branch_has_proposal" },
        error.HasDependents => .{ .status = .conflict, .code = "has_dependents" },
        error.NotApproved => .{ .status = .conflict, .code = "not_approved" },
        error.UnresolvedComments => .{ .status = .conflict, .code = "unresolved_comments" },
        error.StaleCommit => .{ .status = .conflict, .code = "stale_commit" },
        error.MergeConflict => .{ .status = .conflict, .code = "merge_conflict" },
        error.UncommittedChanges => .{ .status = .conflict, .code = "uncommitted_changes" },
        error.CommandInUse => .{ .status = .conflict, .code = "command_in_use" },
        error.CheckNotPassed => .{ .status = .conflict, .code = "check_not_passed" },
        error.PublishFailed => .{ .status = .bad_gateway, .code = "publish_failed" },
        else => null,
    };
}

// ---- Routes ----

/// The parts of a path after "/api/".
const Parts = struct {
    all: [max][]const u8 = @splat(""),
    count: usize = 0,

    const max = 6;

    fn of(arena: Allocator, path: []const u8) !?Parts {
        var parts: Parts = .{};
        const prefix = "/api/";
        if (!std.mem.startsWith(u8, path, prefix)) return null;
        var rest = std.mem.splitScalar(u8, path[prefix.len..], '/');
        while (rest.next()) |part| {
            if (parts.count == max) return null;
            parts.all[parts.count] = try refs.decode(arena, part) orelse return null;
            parts.count += 1;
        }
        return parts;
    }

    /// The kind of item that the first part names, if it does.
    fn kind(parts: Parts) ?items.Kind {
        return kindOf(parts.all[0]);
    }

    fn kindOf(part: []const u8) ?items.Kind {
        if (std.mem.eql(u8, part, "issues")) return .issue;
        if (std.mem.eql(u8, part, "proposals")) return .proposal;
        return null;
    }

    /// Whether they are `pattern`, where "#" is a number, "*" anything and
    /// "<kind>" either "issues" or "proposals".
    fn match(parts: Parts, pattern: []const u8) bool {
        var wanted = std.mem.splitScalar(u8, pattern, '/');
        for (parts.all[0..parts.count]) |part| {
            const name = wanted.next() orelse return false;
            const is_match = if (std.mem.eql(u8, name, "#"))
                toNumber(part) != null
            else if (std.mem.eql(u8, name, "*"))
                part.len > 0
            else if (std.mem.eql(u8, name, "<kind>"))
                kindOf(part) != null
            else
                std.mem.eql(u8, name, part);
            if (!is_match) return false;
        }
        return wanted.next() == null;
    }

    /// The number at `index`, which `match` has checked.
    fn number(parts: Parts, index: usize) u32 {
        return toNumber(parts.all[index]) orelse 0;
    }

    fn toNumber(part: []const u8) ?u32 {
        for (part) |c| if (!std.ascii.isDigit(c)) return null;
        return std.fmt.parseInt(u32, part, 10) catch null;
    }
};

fn route(context: Context, request: Request) ![]const u8 {
    const parts = try Parts.of(context.app.arena, request.path) orelse return noSuchPage(context, request);
    try checkKind(context, parts);
    const result = switch (request.method) {
        .GET, .HEAD => try read(context, parts, request.query),
        .POST, .PUT, .PATCH, .DELETE => try change(context, parts, request),
        else => null,
    };
    return result orelse noSuchPage(context, request);
}

/// Refuses the id of a proposal under "issues", and that of an issue under
/// "proposals". An id that no item has is left to the route.
fn checkKind(context: Context, parts: Parts) !void {
    const app = context.app;
    const wanted = parts.kind() orelse return;
    const id = Parts.toNumber(parts.all[1]) orelse return;
    const found = try items.findKind(&app.db, app.arena, id) orelse return;
    if (found == wanted) return;
    return switch (found) {
        .issue => app.db.refuse(error.NotFound, "#{d} is an issue, not a proposal", .{id}),
        .proposal => app.db.refuse(error.NotFound, "#{d} is a proposal, not an issue", .{id}),
    };
}

fn noSuchPage(context: Context, request: Request) error{ OutOfMemory, NotFound } {
    return context.app.db.refuse(error.NotFound, "no such page: {t} {s}", .{ request.method, request.path });
}

fn read(context: Context, parts: Parts, query: query_mod.Query) !?[]const u8 {
    const app = context.app;
    if (parts.match("repository")) return try project.viewRepository(app);
    if (parts.match("branches")) return try project.listBranches(app);
    if (parts.match("proposals/#/remote-branches")) return try project.listRemoteBranches(app, parts.number(1));
    if (parts.match("policy")) return try project.viewPolicy(app);
    if (parts.match("templates/*")) {
        return try project.viewTemplate(app, std.meta.stringToEnum(templates.Kind, parts.all[1]) orelse return null);
    }
    if (parts.match("patterns")) return try project.listPatterns(app);
    if (parts.match("issues")) return try lists.answer(context, .issue, query);
    if (parts.match("proposals")) return try lists.answer(context, .proposal, query);
    if (parts.match("<kind>/#")) return try items_view.view(context, parts.number(1), .{});
    if (parts.match("<kind>/#/revisions")) {
        return try items_view.listRevisions(app, parts.number(1), try query.getNumber(&app.db, app.arena, "comment"));
    }
    if (parts.match("attachments/#/preview")) return try attachments.preview(context, parts.number(1));
    if (parts.match("proposals/#/diff")) return try viewDiff(context, parts.number(1), query);
    if (parts.match("proposals/#/conflicts")) return try conflicts.view(context, parts.number(1));
    if (parts.match("commits")) return try repository.listCommits(context, query);
    if (parts.match("commits/*")) return try repository.viewCommit(context, parts.all[1], query);
    if (parts.match("tree")) return try repository.viewTree(context, query);
    if (parts.match("blob")) return try repository.viewFile(context, query);
    if (parts.match("commands")) return try commands_api.list(app);
    if (parts.match("commands/*")) return try commands_api.view(app, parts.all[1]);
    if (parts.match("runs/#")) return try commands_api.viewRunWithLog(app, parts.number(1));
    if (parts.match("triggers")) return try commands_api.viewTriggers(app);
    if (parts.match("labels")) return try labels_api.list(app);
    if (parts.match("desk")) return try desk_api.viewList(app, try query.get(&app.db, app.arena, "path") orelse "");
    if (parts.match("desk/file")) return try desk_api.viewFile(app, try query.get(&app.db, app.arena, "path") orelse "");
    if (parts.match("desk/search")) return try desk_api.viewSearch(app, try query.get(&app.db, app.arena, "q") orelse "");
    return null;
}

/// PUT /api/desk/file, POST /api/desk/folder and DELETE /api/desk take
/// the path in the query; POST /api/desk/move takes both in the body.
fn changeDesk(context: Context, parts: Parts, request: Request) !?[]const u8 {
    const app = context.app;
    const method = request.method;
    if (parts.count == 0 or !std.mem.eql(u8, parts.all[0], "desk")) return null;
    if (method == .POST and parts.match("desk/move")) {
        const body = try parse(context, struct { from: []const u8, to: []const u8 }, request);
        return try desk_api.viewPath(app, try desk_api.move(app, body.from, body.to));
    }
    const path = try request.query.get(&app.db, app.arena, "path") orelse "";
    if (method == .PUT and parts.match("desk/file")) {
        return try desk_api.write(app, path, try parse(context, desk_api.FileBody, request));
    }
    if (method == .POST and parts.match("desk/folder")) return try desk_api.viewPath(app, try desk_api.makeFolder(app, path));
    if (method == .DELETE and parts.match("desk")) {
        return try desk_api.viewPath(app, try desk_api.delete(app, path, request.query.has("recursive")));
    }
    return null;
}

/// POST /api/labels makes one. PATCH and DELETE /api/labels?name=: the name is
/// in the query, as it may have any characters.
fn changeLabels(context: Context, parts: Parts, request: Request) !?[]const u8 {
    const app = context.app;
    if (!parts.match("labels")) return null;
    if (request.method == .POST) return try labels_api.create(app, try parse(context, labels_api.NewLabel, request));
    if (request.method != .PATCH and request.method != .DELETE) return null;
    const name = try request.query.get(&app.db, app.arena, "name") orelse
        return app.db.refuse(error.InvalidRequest, "the name of the label is missing", .{});
    if (request.method == .DELETE) return try labels_api.delete(app, name);
    return try labels_api.change(app, name, try parse(context, labels_api.Body, request));
}

/// Commands, runs, triggers and branches. Null if it is none of them.
fn changeCommands(context: Context, parts: Parts, request: Request) !?[]const u8 {
    const app = context.app;
    const method = request.method;
    if (method == .POST and parts.match("branches")) return try project.createBranch(app, try parse(context, project.NewBranch, request));
    if (method == .DELETE and parts.match("branches")) {
        const name = try request.query.get(&app.db, app.arena, "name") orelse
            return app.db.refuse(error.InvalidRequest, "the name of the branch is missing", .{});
        return try project.deleteBranch(app, name);
    }
    if (method == .POST and parts.match("commands")) return try commands_api.create(app, try parse(context, commands_api.Body, request));
    if (method == .PATCH and parts.match("commands/*")) {
        return try commands_api.change(app, parts.all[1], try parse(context, commands_api.Body, request));
    }
    if (method == .DELETE and parts.match("commands/*")) return try commands_api.delete(app, parts.all[1]);
    if (method == .POST and parts.match("commands/*/runs")) {
        return try commands_api.start(app, parts.all[1], try parse(context, commands_api.StartBody, request));
    }
    if (method == .POST and parts.match("runs/#/cancel")) return try commands_api.cancel(app, parts.number(1));
    if (method == .POST and parts.match("triggers")) {
        return try commands_api.createTrigger(app, try parse(context, commands_api.TriggerBody, request));
    }
    if (method == .PATCH and parts.match("triggers/*")) {
        return try commands_api.changeTrigger(app, parts.all[1], try parse(context, commands_api.TriggerBody, request));
    }
    if (method == .DELETE and parts.match("triggers/*")) return try commands_api.deleteTrigger(app, parts.all[1]);
    if (method == .POST and parts.match("proposals/#/check")) {
        _ = try triggering.startOfProposal(app, parts.number(1), .proposal, null, .forced);
        return try items_view.view(context, parts.number(1), .{});
    }
    return null;
}

fn viewDiff(context: Context, id: u32, query: query_mod.Query) ![]const u8 {
    const app = context.app;
    const commits = try app.commitsOf(id);
    const from = try refOr(context, query, "from", if (commits) |found| found.base else null);
    const to = try refOr(context, query, "to", if (commits) |found| found.head else null);
    const files = try diffs.read(context, from, to, &.{});
    const path = try query.get(&app.db, app.arena, "path");
    return json.text(app.arena, .{ .from = from, .to = to, .files = try diffs.view(context, files, to, path) });
}

fn refOr(context: Context, query: query_mod.Query, name: []const u8, default: ?[]const u8) ![]const u8 {
    const app = context.app;
    if (try query.get(&app.db, app.arena, name)) |ref| return context.getCommit(ref);
    return default orelse app.db.refuse(error.NotFound, "the proposal has no commits", .{});
}

// ---- Changes ----

fn change(context: Context, parts: Parts, request: Request) !?[]const u8 {
    const app = context.app;
    if (request.method == .DELETE and parts.match("attachments/#")) {
        return try items_view.view(context, try attachments.delete(app, parts.number(1)), .{});
    }
    if (request.method == .POST and parts.match("proposals/#/conflicts/preview")) {
        return try conflicts.preview(context, parts.number(1), try parse(context, conflicts.Body, request));
    }
    if (request.method == .PATCH and parts.match("settings")) {
        return try project.changeSettings(app, try parse(context, project.SettingsBody, request));
    }
    if (request.method == .PUT and parts.match("policy")) {
        return try project.changePolicy(app, try parse(context, project.TextBody, request));
    }
    if (request.method == .PUT and parts.match("templates/*")) {
        const kind = std.meta.stringToEnum(templates.Kind, parts.all[1]) orelse return null;
        return try project.changeTemplate(app, kind, try parse(context, project.TextBody, request));
    }
    if (request.method == .POST and parts.match("patterns")) {
        return try project.addPattern(app, try parse(context, project.PatternBody, request));
    }
    if (request.method == .PATCH and parts.match("patterns/*")) {
        return try project.editPattern(app, parts.all[1], try parse(context, project.PatternBody, request));
    }
    if (request.method == .DELETE and parts.match("patterns/*")) return try project.forgetPattern(app, parts.all[1]);
    if (request.method == .POST and parts.match("issues")) return try createIssue(context, request);
    if (request.method == .POST and parts.match("proposals")) return try createProposal(context, request);
    if (try changeCommands(context, parts, request)) |body| return body;
    if (try changeLabels(context, parts, request)) |body| return body;
    if (try changeDesk(context, parts, request)) |body| return body;
    if (parts.count < 2 or Parts.toNumber(parts.all[1]) == null) return null;
    const id = parts.number(1);

    if (request.method == .POST and parts.match("proposals/#/publish")) {
        const body = try parse(context, struct { commit: []const u8, base: ?[]const u8 = null, isDraft: bool = false }, request);
        _ = try publishing.publish(app, id, body.commit, .{ .base = body.base, .is_draft = body.isDraft });
        return try items_view.view(context, id, .{});
    }
    try app.begin();
    if (request.method == .POST and parts.match("proposals/#/merge")) {
        const result = try merge(context, id, request);
        try app.commit();
        startTriggers(app, id, .merged, result.commit);
        return try items_view.view(context, id, .{ .kept_branch_reason = result.kept_branch_reason });
    }
    if (request.method == .POST and parts.match("proposals/#/update")) return try update(context, id, request);
    var event = try changeItem(context, id, parts, request);
    if (event == .unknown) event = try changeProposal(context, id, parts, request);
    if (event == .unknown) return null;
    try app.commit();
    switch (event) {
        .branch => startTriggers(app, id, .proposal, null),
        .base => startTriggersAs(app, id, .proposal, null, .again),
        .approved => startTriggers(app, id, .approved, null),
        .closed => startTriggers(app, id, .closed, null),
        else => {},
    }
    return try items_view.view(context, id, .{});
}

/// What a change of an item was, for the triggers that follow it.
const Change = enum { unknown, other, branch, base, approved, closed };

fn startTriggers(app: *App, id: u32, event: db_mod.triggers.Event, commit: ?[]const u8) void {
    startTriggersAs(app, id, event, commit, .new);
}

/// Starts the triggers on `event` that match a proposal. A failure is only logged,
/// as the change they follow is done.
fn startTriggersAs(app: *App, id: u32, event: db_mod.triggers.Event, commit: ?[]const u8, start: triggering.Start) void {
    _ = triggering.startOfProposal(app, id, event, commit, start) catch |err| {
        std.log.warn("the triggers on {t} of #{d} did not start: {s}", .{ event, id, app.db.explain(err) orelse @errorName(err) });
    };
}

fn createIssue(context: Context, request: Request) ![]const u8 {
    const app = context.app;
    const body = try parse(context, struct {
        title: []const u8,
        body: []const u8 = "",
        dependsOn: []const u32 = &.{},
        related: []const u32 = &.{},
        issueType: ?[]const u8 = null,
        labels: []const []const u8 = &.{},
    }, request);
    try app.begin();
    const id = try creating.createIssue(app, .{
        .title = body.title,
        .body = body.body,
        .depends_on = body.dependsOn,
        .issue_type = try issues.IssueType.parse(&app.db, body.issueType orelse ""),
    });
    for (body.related) |other| try issues.relate(&app.db, app.arena, id, other, app.by);
    _ = try db_mod.labels.add(&app.db, app.arena, id, body.labels, app.by);
    try app.commit();
    return items_view.view(context, id, .{});
}

fn createProposal(context: Context, request: Request) ![]const u8 {
    const app = context.app;
    const body = try parse(context, struct {
        title: ?[]const u8 = null,
        body: []const u8 = "",
        branch: ?[]const u8 = null,
        baseBranch: ?[]const u8 = null,
        issues: ?[]const u32 = null,
        isDraft: bool = false,
    }, request);
    try app.begin();
    const id = try creating.createProposal(app, .{
        .title = body.title,
        .body = body.body,
        .branch = body.branch,
        .base_branch = body.baseBranch orelse try creating.baseOf(app, body.branch),
        .issues = body.issues,
        .is_draft = body.isDraft,
    });
    try app.commit();
    startTriggers(app, id, .proposal, null);
    return items_view.view(context, id, .{});
}

/// `unknown` if there is no such request.
fn changeItem(context: Context, id: u32, parts: Parts, request: Request) !Change {
    const app = context.app;
    const db = &app.db;
    const arena = app.arena;
    const by = app.by;
    const comment: ?u32 = if (parts.count > 3 and std.mem.eql(u8, parts.all[2], "comments")) parts.number(3) else null;
    switch (request.method) {
        .PATCH => {
            if (parts.match("<kind>/#")) {
                const body = try parse(context, struct { title: ?[]const u8 = null, body: ?[]const u8 = null, revision: u32 }, request);
                try items.edit(db, arena, id, .{ .title = body.title, .body = body.body, .revision = body.revision }, by);
            } else if (parts.match("<kind>/#/comments/#")) {
                const body = try parse(context, struct { body: []const u8, revision: u32 }, request);
                try comments.edit(db, arena, id, parts.number(3), body.body, body.revision, by);
            } else return .unknown;
        },
        .DELETE => {
            if (parts.match("<kind>/#")) {
                const item = try items.getLive(db, arena, id);
                try items.delete(db, arena, id, try app.commitsOfItem(id), by);
                if (item.kind == .proposal and item.state == .open) return .closed;
            } else if (parts.match("<kind>/#/ask")) {
                try items.cancelAsk(db, arena, id, by);
            } else if (parts.match("<kind>/#/comments/#")) {
                try comments.delete(db, arena, id, parts.number(3), by);
            } else if (parts.match("<kind>/#/reactions/*") or parts.match("<kind>/#/comments/#/reactions/*")) {
                _ = try items.unreact(db, arena, id, comment, try readReaction(context, parts), by);
            } else if (parts.match("issues/#/dependencies/#")) {
                _ = try issues.removeDependency(db, arena, id, parts.number(3), by);
            } else if (parts.match("issues/#/related/#")) {
                _ = try issues.unrelate(db, arena, id, parts.number(3), by);
            } else if (parts.match("issues/#/parent/#")) {
                _ = try issues.removeSubIssue(db, arena, parts.number(3), id, by);
            } else if (parts.match("issues/#/sub-issues/#")) {
                _ = try issues.removeSubIssue(db, arena, id, parts.number(3), by);
            } else if (parts.match("proposals/#/issues/#")) {
                _ = try proposals.unlink(db, arena, id, parts.number(3), by);
            } else return .unknown;
        },
        .PUT => {
            if (parts.match("<kind>/#/state")) {
                return try setState(context, id, request);
            } else if (parts.match("issues/#/blocked")) {
                // null unblocks.
                const body = try parse(context, struct { blockedReason: ?[]const u8 }, request);
                try if (body.blockedReason) |reason| issues.block(db, arena, id, reason, by) else issues.unblock(db, arena, id, by);
            } else if (parts.match("proposals/#/draft")) {
                const body = try parse(context, struct { isDraft: bool }, request);
                try proposals.setDraft(db, arena, id, body.isDraft, by);
            } else if (parts.match("proposals/#/branch")) {
                const body = try parse(context, struct { branch: []const u8 }, request);
                try creating.setBranch(app, id, body.branch);
                return .branch;
            } else if (parts.match("proposals/#/base")) {
                const body = try parse(context, struct { baseBranch: []const u8 }, request);
                try creating.setBase(app, id, body.baseBranch);
                return .base;
            } else if (parts.match("issues/#/type")) {
                // null clears it.
                const body = try parse(context, struct { issueType: ?[]const u8 }, request);
                try issues.setType(db, arena, id, try issues.IssueType.parse(db, body.issueType orelse ""), by);
            } else if (parts.match("issues/#/labels")) {
                const body = try parse(context, struct { labels: []const []const u8 }, request);
                try db_mod.labels.set(db, arena, id, body.labels, by);
            } else if (parts.match("<kind>/#/comments/#/resolved")) {
                const body = try parse(context, struct { resolved: bool }, request);
                try comments.setResolved(db, arena, id, parts.number(3), body.resolved, try app.headOf(id), by);
            } else if (parts.match("<kind>/#/reactions/*") or parts.match("<kind>/#/comments/#/reactions/*")) {
                try items.react(db, arena, id, comment, try readReaction(context, parts), by);
            } else if (parts.match("issues/#/dependencies/#")) {
                try issues.addDependency(db, arena, id, parts.number(3), by);
            } else if (parts.match("issues/#/related/#")) {
                try issues.relate(db, arena, id, parts.number(3), by);
            } else if (parts.match("issues/#/parent/#")) {
                _ = try issues.setParent(db, arena, id, parts.number(3), by);
            } else if (parts.match("issues/#/sub-issues/#")) {
                _ = try issues.setParent(db, arena, parts.number(3), id, by);
            } else if (parts.match("proposals/#/issues/#")) {
                try proposals.link(db, arena, id, parts.number(3), by);
            } else return .unknown;
        },
        .POST => {
            if (parts.match("<kind>/#/comments")) {
                try addComment(context, id, request);
            } else if (parts.match("<kind>/#/ask")) {
                const body = try parse(context, struct { note: []const u8 = "" }, request);
                try items.ask(db, arena, id, body.note, by);
            } else if (parts.match("<kind>/#/attachments")) {
                try attachments.add(app, id, try request.query.get(db, arena, "name") orelse "", request.body);
            } else return .unknown;
        },
        else => return .unknown,
    }
    return .other;
}

fn readReaction(context: Context, parts: Parts) !items.ReactionKind {
    const name = parts.all[parts.count - 1];
    return std.meta.stringToEnum(items.ReactionKind, name) orelse
        context.app.db.refuse(error.InvalidRequest, "there is no reaction {s}", .{name});
}

fn setState(context: Context, id: u32, request: Request) !Change {
    const app = context.app;
    const db = &app.db;
    const body = try parse(context, struct { state: items.State }, request);
    const item = try items.getLive(db, app.arena, id);
    switch (body.state) {
        .closed => {
            try items.close(db, app.arena, id, try app.commitsOfItem(id), app.by);
            return if (item.kind == .proposal) .closed else .other;
        },
        .open => try switch (item.kind) {
            .issue => issues.reopen(db, app.arena, id, app.by),
            .proposal => creating.reopenProposal(app, id),
        },
    }
    return .other;
}

fn addComment(context: Context, id: u32, request: Request) !void {
    const app = context.app;
    const Position = struct { path: []const u8, line: ?u32 = null };
    const body = try parse(context, struct {
        body: []const u8,
        parent: ?u32 = null,
        commit: ?[]const u8 = null,
        position: ?Position = null,
    }, request);
    const head = try app.headOf(id);
    var new: comments.New = .{ .body = body.body, .parent = body.parent, .commit = head };
    if (body.position) |position| {
        const commit = head orelse return app.db.refuse(error.InvalidRequest, "#{d} has no commits", .{id});
        const seen = body.commit orelse return app.db.refuse(error.InvalidRequest, "the commit is missing", .{});
        try merging.checkSeen(app, "the branch", seen, commit);
        try app.checkPlace(commit, position.path, position.line);
        new.path = position.path;
        new.line = position.line;
    }
    _ = try comments.add(&app.db, app.arena, id, new, app.by);
}

fn changeProposal(context: Context, id: u32, parts: Parts, request: Request) !Change {
    const app = context.app;
    if (request.method != .POST) return .unknown;
    if (parts.match("proposals/#/conflicts/resolution")) {
        try conflicts.resolve(context, id, try parse(context, conflicts.Body, request));
        return .other;
    }
    if (!parts.match("proposals/#/verdicts")) return .unknown;
    const body = try parse(context, struct { verdict: ?proposals.Verdict, commit: []const u8 }, request);
    const commits = try app.commitsOf(id) orelse return app.db.refuse(error.InvalidState, "#{d} has no commits", .{id});
    try merging.checkSeen(app, "the branch", body.commit, commits.head);
    const verdict = body.verdict orelse {
        try proposals.withdrawVerdict(&app.db, app.arena, id, commits.head, app.by);
        return .other;
    };
    try proposals.judge(&app.db, app.arena, id, .{
        .verdict = verdict,
        .head = commits.head,
        .requires_resolved = app.config.require_resolved,
    }, app.by);
    return if (verdict == .approved) .approved else .other;
}

fn merge(context: Context, id: u32, request: Request) !merging.Result {
    const body = try parse(context, struct {
        commit: []const u8,
        squash: bool = false,
        keepOpen: bool = false,
        deleteBranch: bool,
    }, request);
    return merging.merge(context.app, id, .{
        .seen = body.commit,
        .is_squash = body.squash,
        .keeps_issues = body.keepOpen,
        .deletes_branch = body.deleteBranch,
    });
}

/// Merges the base branch into the branch, unless they conflict. Commits the
/// transaction.
fn update(context: Context, id: u32, request: Request) ![]const u8 {
    const app = context.app;
    const body = try parse(context, struct { commit: []const u8 }, request);
    const result = try updating.update(app, id, body.commit);
    try app.commit();
    const commit: ?[]const u8 = switch (result.outcome) {
        .merged => |new| new,
        else => null,
    };
    if (commit != null) startTriggers(app, id, .proposal, null);
    return json.text(app.arena, .{
        .outcome = std.meta.activeTag(result.outcome),
        .commit = commit,
        .paths = switch (result.outcome) {
            .conflicts => |paths| paths,
            else => &.{},
        },
    });
}

fn parse(context: Context, comptime T: type, request: Request) !T {
    return std.json.parseFromSliceLeaky(T, context.app.arena, request.body, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => context.app.db.refuse(error.InvalidRequest, "invalid body: {t}", .{err}),
    };
}

const testing = std.testing;

test "Parts.match" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const parts = (try Parts.of(arena.allocator(), "/api/issues/13/comments/2")) orelse return error.TestUnexpectedResult;
    try testing.expect(parts.match("issues/#/comments/#"));
    try testing.expect(parts.match("<kind>/#/comments/#"));
    try testing.expect(!parts.match("proposals/#/comments/#"));
    try testing.expect(!parts.match("issues/#/comments"));
    try testing.expect(!parts.match("issues/#/comments/#/resolved"));
    try testing.expectEqual(13, parts.number(1));
    try testing.expectEqual(.issue, parts.kind());
    const named = (try Parts.of(arena.allocator(), "/api/commands/x")) orelse return error.TestUnexpectedResult;
    try testing.expect(!named.match("commands/#"));
    try testing.expect(named.match("commands/*"));
    try testing.expect(!named.match("<kind>/*"));
    try testing.expectEqual(null, named.kind());
    try testing.expectEqual(null, try Parts.of(arena.allocator(), "/api/a/b/c/d/e/f/g"));
}

test "every rule has a code" {
    inline for (comptime std.meta.fieldNames(db_mod.RuleError)) |name| {
        try testing.expect(describe(@field(anyerror, name)) != null);
    }
}
