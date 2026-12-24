//! `lh issue show` and `lh pr show`: an issue or a proposal as text.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const branches = @import("../lib/branches.zig");
const cli = @import("../lib/cli.zig");
const date = @import("../lib/date.zig");
const db_mod = @import("../lib/db.zig");
const fileUrl = @import("../lib/refs.zig").fileUrl;
const visit_mod = @import("../lib/visit.zig");

const Changes = visit_mod.Changes;
const Visit = visit_mod.Visit;
const Writer = std.Io.Writer;
const attachments = db_mod.attachments;
const comments = db_mod.comments;
const items = db_mod.items;
const issues = db_mod.issues;
const jobs = db_mod.jobs;
const proposals = db_mod.proposals;
const running = @import("../lib/running.zig");

const short_hash = 7;

/// A stored UTC time as local "2026-01-31 18:15".
pub fn localTime(app: *App, at: []const u8) [16]u8 {
    return date.minute(app.gpa, app.io, date.parseUtc(at) orelse 0);
}

pub fn show(app: *App, id: u32, visit: Visit) !void {
    const item = try items.get(&app.db, app.arena, id);
    var buffer: [8192]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    const w = &stdout.interface;
    if (visit.request) |request| {
        try w.print("{s} asks an agent to look", .{request.author.name});
        if (request.note) |note| try w.print(": {s}", .{note});
        try w.writeAll("\n\n");
    }
    if (visit.changes) |changes| if (!changes.isEmpty()) try writeChanges(app, w, id, changes);

    const blocked_by: []const u32 = if (item.kind == .issue) try issues.blockersOf(app.arena, try issues.listWaits(&app.db, app.arena), id) else &.{};
    try w.print("#{d} {s}\n", .{ id, item.title });
    try w.print("{s} {t}, by {s}, {s}{s}\n", .{
        if (item.is_deleted) "deleted" else items.describe(item.state, if (blocked_by.len > 0) .blocked else item.mark),
        item.kind,
        item.author.name,
        &localTime(app, item.created_at),
        if (item.revision > 0 and !item.is_deleted) " (edited)" else "",
    });
    var entries: std.ArrayList(Entry) = .empty;
    switch (item.kind) {
        .issue => try writeIssue(app, w, item, blocked_by),
        .proposal => try writeProposal(app, w, item, &entries),
    }
    for (try attachments.list(&app.db, app.arena, id)) |attachment| {
        const url = try fileUrl(app.arena, attachment.id, attachment.name);
        try w.print("Attachment: {s} ({d} bytes) {s}\n", .{ attachment.name, attachment.size, url });
    }
    if (!item.is_deleted and item.body.len > 0) try w.print("\n{s}\n", .{item.body});

    const reactions = try items.listReactions(&app.db, app.arena, id);
    try writeReactions(w, "", reactions, null);
    const all_comments = try comments.list(&app.db, app.arena, id);
    for (all_comments) |comment| if (comment.parent == null) try entries.append(app.arena, .{ .comment = comment });
    for (try items.listEvents(&app.db, app.arena, id)) |event| try entries.append(app.arena, .{ .event = event });
    std.mem.sort(Entry, entries.items, {}, Entry.isBefore);

    if (entries.items.len > 0) try w.writeAll("\nActivity:\n");
    const head = if (item.kind == .proposal) (if (try app.commitsOf(id)) |commits| commits.head else null) else null;
    for (entries.items) |entry| switch (entry) {
        .commit => |commit| try w.print("  {s}  {s} {s}{s}\n", .{
            &date.minute(app.gpa, app.io, commit.info.time),
            commit.info.hash[0..short_hash],
            commit.info.subject,
            if (commit.is_replaced) " (replaced)" else "",
        }),
        .event => |event| try writeEvent(app, w, id, event),
        .comment => |comment| try writeThread(app, w, id, comment, all_comments, reactions, head),
    };
    try w.flush();
}

fn writeChanges(app: *App, w: *Writer, id: u32, changes: Changes) !void {
    try w.print("Changed since you last looked, {s}:\n", .{&localTime(app, changes.since)});
    if (changes.old_title) |title| try w.print("  The title was: {s}\n", .{title});
    if (changes.body_diff) |diff| {
        try w.writeAll("  The text:\n");
        var lines = std.mem.splitScalar(u8, diff, '\n');
        while (lines.next()) |line| try w.print("    {s}\n", .{line});
    }
    try writeNumbers(w, "New comments", id, changes.new_comments);
    try writeNumbers(w, "Edited comments", id, changes.edited_comments);
    for (changes.commits) |commit| try w.print("  New commit: {s} {s}\n", .{ commit.hash[0..short_hash], commit.subject });
    for (changes.events) |event| try writeEvent(app, w, id, event);
    try w.writeAll("\n");
}

fn writeNumbers(w: *Writer, label: []const u8, id: u32, numbers: []const u32) !void {
    if (numbers.len == 0) return;
    try w.print("  {s}:", .{label});
    for (numbers) |number| try w.print(" #{d}.{d}", .{ id, number });
    try w.writeAll("\n");
}

const Entry = union(enum) {
    commit: branches.Commit,
    comment: comments.Comment,
    event: items.Event,

    fn time(entry: Entry) i64 {
        return switch (entry) {
            .commit => |commit| commit.info.time,
            inline .comment, .event => |record| date.parseUtc(record.created_at) orelse 0,
        };
    }

    fn isBefore(_: void, a: Entry, b: Entry) bool {
        return a.time() < b.time();
    }
};

fn writeIssue(app: *App, w: *Writer, item: items.Item, blocked_by: []const u32) !void {
    const issue = try issues.get(&app.db, app.arena, item.id);
    try w.print("Type: {s}\n", .{if (issue.issue_type) |kind| @tagName(kind) else "none"});
    const found = try db_mod.labels.ofIssue(&app.db, app.arena, item.id);
    if (found.len > 0) {
        try w.writeAll("Labels: ");
        for (found, 0..) |label, i| try w.print("{s}{s}", .{ if (i > 0) ", " else "", label.name });
        try w.writeAll("\n");
    }
    if (issue.blocked_reason) |reason| try w.print("Blocked: {s}\n", .{reason});
    for (blocked_by) |other| try w.print("Blocked: #{d} is blocked\n", .{other});
    for (try issues.listBranches(&app.db, app.arena, item.id)) |branch| {
        try w.print("Branch: {s} (from {s})\n", .{ branch.name, branch.base });
    }
    try writeRefs(w, "Proposals", try issues.listProposals(&app.db, app.arena, item.id));
    try writeRefs(w, "Depends on", try issues.listDependencies(&app.db, app.arena, item.id));
    try writeRefs(w, "Needed by", try issues.listDependents(&app.db, app.arena, item.id));
    try writeRefs(w, "Related", try issues.listRelated(&app.db, app.arena, item.id));
    if (try issues.findParent(&app.db, app.arena, item.id)) |parent| try writeRefs(w, "Parent", &.{parent});
    const sub_issues = try issues.listSubIssues(&app.db, app.arena, item.id);
    if (sub_issues.len > 0) try w.print("Sub-issues: {d}/{d} closed\n", .{ issues.countClosed(sub_issues), sub_issues.len });
    try writeRefs(w, "Sub-issue", sub_issues);
    const edited_count = try issues.countEditedFiles(&app.db, app.arena, item.id);
    if (edited_count > 0) try w.print("Edited files: {d}\n", .{edited_count});
}

fn writeRefs(w: *Writer, label: []const u8, refs: []const items.Ref) !void {
    for (refs) |ref| try w.print("{s}: #{d} {s} ({s})\n", .{ label, ref.id, ref.title, items.describe(ref.state, ref.mark) });
}

fn writeProposal(app: *App, w: *Writer, item: items.Item, entries: *std.ArrayList(Entry)) !void {
    const proposal = try proposals.get(&app.db, app.arena, item.id);
    if (proposal.branch) |branch| try w.print("Branch: {s} into {s}\n", .{ branch, proposal.base_branch });
    if (proposal.published_url) |url| try w.print("Pull request: {s}\n", .{url});
    try writeRefs(w, "Issue", try proposals.listIssues(&app.db, app.arena, item.id));
    const commits = try app.commitsOf(item.id) orelse {
        if (proposal.branch != null) try w.writeAll("Commits: the branch is gone\n");
        return;
    };
    for (try branches.listCommits(app.arena, app.io, item.id, commits.base, commits.head)) |commit| {
        try entries.append(app.arena, .{ .commit = commit });
    }
    if (proposal.merge_commit) |commit| try w.print("Merged: {s}\n", .{commit[0..short_hash]});
    try running.refreshStale(app);
    const base = if (item.state == .open) try branches.tip(app.arena, app.io, proposal.base_branch) else null;
    const conflicts: []const []const u8 = if (base) |commit| switch (try branches.tryMerge(app.arena, app.io, commit, commits.head)) {
        .clean => &.{},
        .conflicts => |paths| paths,
    } else &.{};
    for (try jobs.listLatestOf(&app.db, app.arena, item.id)) |job| try writeJob(app, w, job, .{
        .head = commits.head,
        .base_branch = proposal.base_branch,
        .is_behind = commits.isBehind(base),
        .has_conflicts = conflicts.len > 0,
    });
    if (item.state == .closed) return;
    if (try proposals.verdictAt(&app.db, app.arena, item.id, commits.head)) |verdict| {
        try w.print("Verdict: {s}\n", .{verdictText(verdict)});
    }
    const unresolved = try proposals.listUnresolved(&app.db, app.arena, item.id);
    if (unresolved.len > 0) try w.print("Unresolved comments: {d}\n", .{unresolved.len});
    for (conflicts) |path| try w.print("Conflict with {s}: {s}\n", .{ proposal.base_branch, path });
}

/// What the result of a job is compared with: the newest commit of the proposal,
/// and whether the base branch has moved past it.
const Newest = struct { head: []const u8, base_branch: []const u8, is_behind: bool, has_conflicts: bool };

/// "Trigger check on proposal (required): failed at a1b2c3d; test failed:
/// `lh run show 12`". A job on `proposal` or `approved` says if its commit is not
/// the newest, or if it succeeded without the newest commits of the base branch.
fn writeJob(app: *App, w: *Writer, job: jobs.Job, newest: Newest) !void {
    const commit = job.commit orelse "";
    const trigger = if (job.trigger_id) |id| try db_mod.triggers.getById(&app.db, app.arena, id) else null;
    const is_required = job.event == .proposal and if (trigger) |found| found.is_required else false;
    const is_on_head = job.event == .proposal or job.event == .approved;
    const is_newest = std.mem.eql(u8, newest.head, commit);
    const is_stale = is_on_head and is_newest and job.state == .succeeded and newest.is_behind;
    try w.print("Trigger {s} on {s}{s}: {s} at {s}", .{
        job.trigger_name orelse "",
        if (job.event) |event| @tagName(event) else "",
        if (is_required) " (required)" else "",
        if (is_stale and newest.has_conflicts) "outdated" else @tagName(job.state),
        commit[0..@min(commit.len, short_hash)],
    });
    if (is_on_head and !is_newest) try w.writeAll(", not the newest commit");
    if (is_stale) {
        if (newest.has_conflicts) {
            try w.print(", conflicts with {s}", .{newest.base_branch});
        } else try w.print(", {s} has moved since", .{newest.base_branch});
    }
    if (job.note) |note| try w.print(" ({s})", .{note});
    for (try jobs.listRuns(&app.db, app.arena, job.id)) |run| {
        if (run.state != .succeeded) try w.print("; {s} {t}: `lh run show {d}`", .{ run.name, run.state, run.id });
    }
    try w.writeAll("\n");
}

pub fn verdictText(verdict: proposals.Verdict) []const u8 {
    return switch (verdict) {
        .approved => "approved",
        .changes_requested => "changes requested",
    };
}

fn writeEvent(app: *App, w: *Writer, id: u32, event: items.Event) !void {
    const text = switch (event.kind) {
        .changes_requested => "requested changes",
        .verdict_withdrawn => "withdrew the verdict",
        .unresolved => "opened again",
        .readied => "marked as ready",
        .drafted => "turned into a draft",
        .branch_started => "started the branch",
        .branch_deleted => "deleted the branch",
        .asked => "asked an agent to look",
        .ask_cancelled => "cancelled the request",
        .seen => "looked at it",
        .typed => if (event.detail == null) "cleared the type" else "set the type",
        .labeled => "added the label",
        .unlabeled => "took off the label",
        .published => "published it as",
        .base_changed => "changed the base branch",
        else => @tagName(event.kind),
    };
    try w.print("  {s}  {s} {s}", .{ &localTime(app, event.created_at), event.author.name, text });
    if (event.comment) |number| try w.print(" #{d}.{d}", .{ id, number });
    if (event.commit) |commit| try w.print(" at {s}", .{commit[0..@min(commit.len, short_hash)]});
    if (event.detail) |detail| switch (event.kind) {
        .closed => {},
        // "<url> <base>"; older events have only the URL.
        .published => {
            const space = std.mem.findScalar(u8, detail, ' ') orelse detail.len;
            try w.print(" {s}", .{detail[0..space]});
            if (space < detail.len) try w.print(" into {s}", .{detail[space + 1 ..]});
        },
        .base_changed => {
            const space = std.mem.findScalar(u8, detail, ' ') orelse detail.len;
            try w.print(" from {s} to {s}", .{ detail[0..space], detail[@min(space + 1, detail.len)..] });
        },
        else => try w.print(": {s}", .{detail}),
    };
    try w.writeAll("\n");
}

fn writeThread(
    app: *App,
    w: *Writer,
    id: u32,
    first: comments.Comment,
    all: []const comments.Comment,
    reactions: []const items.Reaction,
    head: ?[]const u8,
) !void {
    try w.print("  {s}  #{d}.{d} {s}", .{ &localTime(app, first.created_at), id, first.number, first.author.name });
    if (first.category) |category| try w.print(" [{s}]", .{category});
    if (first.path) |path| try writePlace(app, w, first, path, head);
    if (first.is_resolved) try w.writeAll(" (resolved)");
    try writeText(w, "      ", first);
    try writeReactions(w, "      ", reactions, first.number);
    for (all) |comment| {
        if (comment.parent != first.number) continue;
        try w.print("      #{d}.{d} {s}, {s}", .{ id, comment.number, comment.author.name, &localTime(app, comment.created_at) });
        try writeText(w, "          ", comment);
        try writeReactions(w, "          ", reactions, comment.number);
    }
}

fn writePlace(app: *App, w: *Writer, comment: comments.Comment, path: []const u8, head: ?[]const u8) !void {
    const made = comment.commit orelse return;
    const place: branches.Place = .{ .path = path, .line = comment.line };
    const now = try branches.followLine(app.arena, app.io, made, head orelse made, place);
    const shown = now orelse place;
    try w.print(" {s}", .{shown.path});
    if (shown.line) |line| try w.print(":{d}", .{line});
    if (now == null) try w.print(" at {s} (outdated)", .{made[0..short_hash]});
}

fn writeText(w: *Writer, indent: []const u8, comment: comments.Comment) !void {
    if (comment.is_deleted) return w.writeAll(" (deleted)\n");
    try w.writeAll(if (comment.revision > 0) " (edited)\n" else "\n");
    var lines = std.mem.splitScalar(u8, comment.body, '\n');
    while (lines.next()) |line| {
        if (line.len > 0) try w.print("{s}{s}", .{ indent, line });
        try w.writeAll("\n");
    }
}

fn writeReactions(w: *Writer, indent: []const u8, reactions: []const items.Reaction, comment: ?u32) !void {
    for (reactions) |reaction| {
        if (reaction.comment != comment) continue;
        const text = switch (reaction.kind) {
            .ok => "Sounds good",
            .not_sure => "Not sure",
            .explain => "Please explain",
            .what => "What?!",
            .done => "Done",
        };
        try w.print("{s}({s}: {s})\n", .{ indent, reaction.author.name, text });
    }
}
