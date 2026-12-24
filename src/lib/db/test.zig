const std = @import("std");
const db_mod = @import("../db.zig");
const attachments = @import("attachments.zig");
const items = @import("items.zig");
const commands = @import("commands.zig");
const comments = @import("comments.zig");
const issues = @import("issues.zig");
const jobs = @import("jobs.zig");
const labels = @import("labels.zig");
const proposals = @import("proposals.zig");
const triggers = @import("triggers.zig");
const visits = @import("visits.zig");

const testing = std.testing;
const By = db_mod.By;
const Db = db_mod.Db;

const user: By = .{ .author = .{ .kind = .human, .name = "user" }, .at = "2026-01-31T09:15:00Z" };
const agent: By = .{ .author = .{ .kind = .agent, .name = "claude-code" }, .at = "2026-01-31T09:20:00Z" };
const commits: items.Commits = .{ .base = "c0ffee", .head = "d4e5f6" };

const Fixture = struct {
    db: Db,
    arena_state: std.heap.ArenaAllocator,

    fn init() !Fixture {
        return .{ .db = try .open(testing.allocator, ":memory:"), .arena_state = .init(testing.allocator) };
    }

    fn deinit(f: *Fixture) void {
        f.arena_state.deinit();
        f.db.close();
    }

    fn addIssue(f: *Fixture, title: []const u8, depends_on: []const u32) !u32 {
        return issues.create(&f.db, f.arena_state.allocator(), .{ .title = title, .slug = "slug", .depends_on = depends_on }, user);
    }

    fn addProposal(f: *Fixture, branch: ?[]const u8, linked: []const u32) !u32 {
        return proposals.create(&f.db, f.arena_state.allocator(), .{
            .title = "Change",
            .branch = branch,
            .base_branch = "main",
            .is_draft = branch == null,
            .issues = linked,
        }, agent);
    }

    /// Such as "open (draft)".
    fn stateOf(f: *Fixture, id: u32) ![]const u8 {
        const item = try items.get(&f.db, f.arena_state.allocator(), id);
        return items.describe(item.state, item.mark);
    }
};

test "an agent does not edit what a human wrote, and the text before is kept" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("  Login ", &.{});

    try testing.expectError(error.NotAuthor, items.edit(db, arena, id, .{ .title = "Other" }, agent));
    try testing.expectError(error.InvalidRequest, items.edit(db, arena, id, .{ .title = " " }, user));
    try testing.expectError(error.EditConflict, items.edit(db, arena, id, .{ .title = "Sign in", .revision = 1 }, user));
    try items.edit(db, arena, id, .{ .title = "Sign in", .revision = 0 }, user);
    try items.edit(db, arena, id, .{ .title = "Sign in" }, user);

    const item = try items.get(db, arena, id);
    try testing.expectEqualStrings("Sign in", item.title);
    try testing.expectEqual(1, item.revision);
    const revisions = try items.listRevisions(db, arena, id);
    try testing.expectEqualStrings("Login", revisions[0].title orelse "");
    try testing.expect(revisions[0].replaced_by.eql(user.author));
}

test "a human edits what an agent wrote, but only the author deletes it" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const other: By = .{ .author = .{ .kind = .agent, .name = "codex" }, .at = agent.at };
    const human: By = .{ .author = .{ .kind = .human, .name = "someone" }, .at = user.at };
    const id = try f.addProposal("login", &.{});
    const number = try comments.add(db, arena, id, .{ .body = "Done" }, agent);
    const own = try comments.add(db, arena, id, .{ .body = "Check it" }, user);

    try items.edit(db, arena, id, .{ .body = "Fixed by hand" }, user);
    try comments.edit(db, arena, id, number, "Done, with a fix", null, human);
    try testing.expectError(error.NotAuthor, items.edit(db, arena, id, .{ .title = "Other" }, other));
    try testing.expectError(error.NotAuthor, comments.edit(db, arena, id, own, "Changed", null, agent));
    try testing.expectError(error.NotAuthor, comments.edit(db, arena, id, own, "Changed", null, human));
    try testing.expectEqualStrings("only user can edit it", db.refusal);
    try testing.expectError(error.NotAuthor, comments.delete(db, arena, id, number, user));
    try testing.expectError(error.NotAuthor, items.delete(db, arena, id, null, user));

    try testing.expectEqualStrings("Fixed by hand", (try items.get(db, arena, id)).body);
    try testing.expect((try items.listRevisions(db, arena, id))[0].replaced_by.eql(user.author));
    try testing.expect((try comments.listRevisions(db, arena, id, number))[0].replaced_by.eql(human.author));
}

test "a deleted issue is closed and cannot be changed" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const first = try f.addIssue("First", &.{});
    const second = try f.addIssue("Second", &.{first});

    try testing.expectError(error.HasDependents, items.delete(db, arena, first, null, user));
    try testing.expectEqualStrings("#2 depends on #1", db.refusal);
    try items.delete(db, arena, second, null, user);
    try items.delete(db, arena, first, null, user);

    const item = try items.get(db, arena, first);
    try testing.expect(item.is_deleted and item.state == .closed);
    try testing.expectEqual(0, (try issues.list(db, arena)).len);
    try testing.expectError(error.InvalidState, issues.reopen(db, arena, first, user));
    try testing.expectError(error.InvalidState, comments.add(db, arena, first, .{ .body = "Hi" }, user));
    try testing.expectEqual(3, try f.addIssue("Third", &.{}));
}

test "the summary counts open items and finds the last change" {
    var f: Fixture = try .init();
    defer f.deinit();
    const arena = f.arena_state.allocator();
    try testing.expectEqualDeep(items.Summary{ .open_issues = 0, .open_proposals = 0, .last_activity_at = null }, try items.summary(&f.db, arena));

    const first = try f.addIssue("First", &.{});
    _ = try f.addIssue("Second", &.{});
    _ = try f.addProposal(null, &.{});
    try items.delete(&f.db, arena, first, null, user);
    _ = try comments.add(&f.db, arena, 2, .{ .body = "Later" }, agent);
    try testing.expectEqualDeep(
        items.Summary{ .open_issues = 1, .open_proposals = 1, .last_activity_at = agent.at },
        try items.summary(&f.db, arena),
    );
}

test "dependencies cannot form a cycle" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const a = try f.addIssue("A", &.{});
    const b = try f.addIssue("B", &.{a});
    const c = try f.addIssue("C", &.{ b, b });

    try testing.expectError(error.InvalidRequest, issues.setDependencies(db, arena, a, &.{a}, user));
    try testing.expectError(error.InvalidRequest, issues.setDependencies(db, arena, a, &.{c}, user));
    try testing.expectError(error.NotFound, issues.setDependencies(db, arena, a, &.{99}, user));
    try testing.expectEqual(b, (try issues.listDependencies(db, arena, c))[0].id);
    try testing.expectEqual(b, (try issues.listDependents(db, arena, a))[0].id);

    try testing.expectError(error.InvalidRequest, issues.addDependency(db, arena, a, c, user));
    try issues.addDependency(db, arena, c, a, user);
    try testing.expect(try issues.removeDependency(db, arena, c, b, user));
    try testing.expect(!try issues.removeDependency(db, arena, c, b, user));
    const left = try issues.listDependencies(db, arena, c);
    try testing.expectEqual(1, left.len);
    try testing.expectEqual(a, left[0].id);
}

test "related issues are linked both ways" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const a = try f.addIssue("A", &.{});
    const b = try f.addIssue("B", &.{});
    const c = try f.addIssue("C", &.{});

    try testing.expectError(error.InvalidRequest, issues.relate(db, arena, a, a, user));
    try testing.expectError(error.NotFound, issues.relate(db, arena, a, 99, user));
    try issues.relate(db, arena, b, a, user);
    try issues.relate(db, arena, a, b, user);
    try issues.relate(db, arena, b, c, user);
    const related = try issues.listRelated(db, arena, b);
    try testing.expectEqual(2, related.len);
    try testing.expectEqual(a, related[0].id);
    try testing.expectEqual(c, related[1].id);
    try testing.expectEqual(b, (try issues.listRelated(db, arena, a))[0].id);

    try testing.expect(try issues.unrelate(db, arena, a, b, user));
    const later: db_mod.By = .{ .author = user.author, .at = "2030-01-01T00:00:00Z" };
    try testing.expect(!try issues.unrelate(db, arena, a, b, later));
    const proposal = try f.addProposal("login", &.{a});
    try testing.expect(!try proposals.unlink(db, arena, proposal, b, later));
    for ([_]u32{ a, proposal }) |id| {
        try testing.expect(!std.mem.eql(u8, later.at, (try items.get(db, arena, id)).updated_at));
    }
    try testing.expect(try proposals.unlink(db, arena, proposal, a, later));
    try testing.expectEqualStrings(later.at, (try items.get(db, arena, proposal)).updated_at);
    try testing.expectEqual(0, (try issues.listRelated(db, arena, a)).len);
    try testing.expectEqual(1, (try issues.listRelated(db, arena, b)).len);
}

test "an issue has one parent, not under itself, and a parent is not deleted while it has sub-issues" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const a = try f.addIssue("A", &.{});
    const b = try issues.create(db, arena, .{ .title = "B", .slug = "b", .parent = a }, user);
    const c = try f.addIssue("C", &.{});
    const proposal = try f.addProposal("login", &.{});

    try testing.expectEqual(null, try issues.setParent(db, arena, c, b, user));
    try testing.expectError(error.InvalidRequest, issues.setParent(db, arena, a, a, user));
    try testing.expectError(error.InvalidRequest, issues.setParent(db, arena, a, c, user));
    try testing.expectEqualStrings("#3 is already under #1, directly or through other issues", db.refusal);
    try testing.expectError(error.InvalidRequest, issues.setParent(db, arena, a, proposal, user));
    try testing.expectError(error.NotFound, issues.setParent(db, arena, a, 99, user));
    try testing.expectEqual(a, (try issues.findParent(db, arena, b)).?.id);
    try testing.expectEqual(null, try issues.findParent(db, arena, a));

    // Moving c under a: b keeps no sub-issue.
    try testing.expectEqual(b, try issues.setParent(db, arena, c, a, user));
    try items.close(db, arena, c, null, user);
    const sub_issues = try issues.listSubIssues(db, arena, a);
    try testing.expectEqual(2, sub_issues.len);
    try testing.expectEqual(1, issues.countClosed(sub_issues));
    try testing.expectEqual(0, (try issues.listSubIssues(db, arena, b)).len);

    try testing.expect(!try issues.removeSubIssue(db, arena, b, c, user));
    try testing.expectError(error.HasDependents, items.delete(db, arena, a, null, user));
    try testing.expectEqualStrings("#1 has sub-issues: #2, #3", db.refusal);
    try testing.expect(try issues.removeSubIssue(db, arena, a, c, user));
    try testing.expectEqual(a, try issues.setParent(db, arena, b, null, user));
    try items.delete(db, arena, a, null, user);
    try testing.expectError(error.InvalidState, issues.setParent(db, arena, b, a, user));
}

test "anyone sets the type of an issue, and each change is an event" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});
    try testing.expectEqual(null, (try issues.get(db, arena, id)).issue_type);

    try issues.setType(db, arena, id, .bug, agent);
    try issues.setType(db, arena, id, .bug, user);
    try testing.expectEqual(issues.IssueType.bug, (try issues.get(db, arena, id)).issue_type);
    try issues.setType(db, arena, id, null, user);
    try testing.expectEqual(null, (try issues.get(db, arena, id)).issue_type);
    const events = try items.listEvents(db, arena, id);
    try testing.expectEqual(2, events.len);
    try testing.expectEqualStrings("bug", events[0].detail orelse "");
    try testing.expectEqual(null, events[1].detail);

    try testing.expectError(error.InvalidRequest, issues.IssueType.parse(db, "task"));
    try testing.expectEqual(issues.IssueType.@"test", try issues.IssueType.parse(db, "test"));
    try issues.setType(db, arena, id, try issues.IssueType.parse(db, "appearance"), user);
    try testing.expectEqual(issues.IssueType.appearance, (try issues.get(db, arena, id)).issue_type);
    try testing.expectError(error.InvalidRequest, issues.setType(db, arena, try f.addProposal(null, &.{}), .bug, user));
}

test "labels are made on first use, kept unique and taken off with their label" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});
    const other = try f.addIssue("Logout", &.{});

    const added = try labels.add(db, arena, id, &.{ " UI ", "設計 メモ" }, agent);
    try testing.expectEqual(2, added.len);
    try testing.expectEqual(labels.Color.red, added[0].color);
    try testing.expectEqual(labels.Color.teal, added[1].color);
    _ = try labels.add(db, arena, other, &.{"ui"}, user);
    try testing.expectEqual(2, (try labels.list(db, arena)).len);
    try testing.expectEqual(2, (try labels.list(db, arena))[0].issue_count);

    try testing.expectError(error.InvalidRequest, labels.add(db, arena, id, &.{"12345678901234567"}, user));
    _ = try labels.add(db, arena, id, &.{"一二三四五六七八九十一二三四五六"}, user);
    try testing.expectError(error.InvalidRequest, labels.create(db, arena, "a\tb", user));
    try testing.expectError(error.InvalidRequest, labels.create(db, arena, " ", user));
    try testing.expectError(error.InvalidRequest, labels.rename(db, arena, "ui", "設計 メモ"));
    _ = try labels.rename(db, arena, "ui", "Front");
    _ = try labels.setColor(db, arena, "front", .blue);

    try labels.set(db, arena, id, &.{"front"}, user);
    const left = try labels.ofIssue(db, arena, id);
    try testing.expectEqual(1, left.len);
    try testing.expectEqualStrings("Front", left[0].name);
    try testing.expectEqual(labels.Color.blue, left[0].color);
    const kinds = [_]items.EventKind{ .labeled, .labeled, .labeled, .unlabeled, .unlabeled };
    for (try items.listEvents(db, arena, id), kinds) |event, kind| try testing.expectEqual(kind, event.kind);

    try labels.delete(db, arena, "FRONT");
    try testing.expectEqual(0, (try labels.ofIssue(db, arena, other)).len);
    try testing.expectError(error.NotFound, labels.remove(db, arena, id, &.{"front"}, user));
    try testing.expectError(error.InvalidRequest, labels.add(db, arena, try f.addProposal(null, &.{}), &.{"x"}, user));
}

test "a blocked issue is open, and closing takes the mark off" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});

    try issues.block(db, arena, id, "waits for a key", user);
    try testing.expectEqualStrings("waits for a key", (try issues.get(db, arena, id)).blocked_reason orelse "");
    try testing.expectEqualStrings("open (blocked)", try f.stateOf(id));
    try testing.expectError(error.InvalidState, issues.reopen(db, arena, id, user));
    try issues.unblock(db, arena, id, user);
    try testing.expectError(error.InvalidState, issues.unblock(db, arena, id, user));
    try issues.block(db, arena, id, "again", user);
    try items.close(db, arena, id, null, user);
    try testing.expectEqualStrings("closed", try f.stateOf(id));
    try testing.expectError(error.InvalidState, issues.block(db, arena, id, "late", user));
    try issues.reopen(db, arena, id, user);
    try testing.expectEqualStrings("open", try f.stateOf(id));

    const expected = [_]items.EventKind{ .blocked, .unblocked, .blocked, .closed, .reopened };
    const events = try items.listEvents(db, arena, id);
    try testing.expectEqual(expected.len, events.len);
    for (events, expected) |event, kind| try testing.expectEqual(kind, event.kind);
    try testing.expectEqualStrings("blocked", events[3].detail orelse "");
}

test "an issue that waits for a blocked one is blocked too" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const a = try f.addIssue("A", &.{});
    const b = try f.addIssue("B", &.{a});
    const c = try f.addIssue("C", &.{ a, b });
    try testing.expectEqual(0, (try issues.listWaits(db, arena)).len);

    try issues.block(db, arena, a, "waits for a key", user);
    try testing.expectEqualDeep(&[_]issues.Wait{ .{ .id = b, .blocked_by = a }, .{ .id = c, .blocked_by = a } }, try issues.listWaits(db, arena));
    try testing.expectEqual(items.Mark.blocked, (try issues.listDependents(db, arena, a))[0].mark);
    // It has no mark of its own to take off.
    try testing.expectError(error.InvalidState, issues.unblock(db, arena, b, user));
    try testing.expectEqual(null, (try issues.get(db, arena, b)).blocked_reason);

    try issues.block(db, arena, b, "its own reason", user);
    try testing.expectEqualSlices(u32, &.{ a, b }, try issues.blockersOf(arena, try issues.listWaits(db, arena), c));
    try issues.unblock(db, arena, b, user);

    // A closed issue holds nothing back.
    try testing.expect(try issues.removeDependency(db, arena, c, a, user));
    try testing.expectEqual(2, (try issues.listWaits(db, arena)).len);
    try items.close(db, arena, b, null, user);
    try testing.expectEqual(0, (try issues.listWaits(db, arena)).len);
    try issues.reopen(db, arena, b, user);
    try issues.unblock(db, arena, a, user);
    try testing.expectEqual(0, (try issues.listWaits(db, arena)).len);
    try testing.expectEqual(null, (try issues.listDependents(db, arena, a))[0].mark);
}

test "a branch belongs to one issue" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const a = try f.addIssue("A", &.{});
    const b = try f.addIssue("B", &.{});
    try issues.addBranch(db, arena, a, .{ .name = "login", .base = "main" }, user);
    try issues.addBranch(db, arena, a, .{ .name = "login", .base = "next" }, user);
    try testing.expectError(error.InvalidState, issues.addBranch(db, arena, b, .{ .name = "login", .base = "main" }, user));
    try testing.expectEqual(a, try issues.findByBranch(db, arena, "login"));
    try testing.expectEqualStrings("next", (try issues.listBranches(db, arena, a))[0].base);

    try testing.expectError(error.InvalidState, issues.removeBranch(db, arena, b, "login", user));
    try issues.removeBranch(db, arena, a, "login", user);
    try testing.expectError(error.InvalidState, issues.removeBranch(db, arena, a, "login", user));
    try issues.addBranch(db, arena, b, .{ .name = "login", .base = "main" }, user);
    try items.delete(db, arena, b, null, user);
    try issues.removeBranch(db, arena, b, "login", user);
    try testing.expectEqual(null, try issues.findByBranch(db, arena, "login"));
}

test "comments keep their numbers and replies stay in one thread" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});

    try testing.expectEqual(1, try comments.add(db, arena, id, .{ .body = "First" }, user));
    try testing.expectEqual(2, try comments.add(db, arena, id, .{ .body = "Reply", .parent = 1 }, agent));
    try testing.expectEqual(3, try comments.add(db, arena, id, .{ .body = "Again", .parent = 2 }, user));
    try testing.expectError(error.NotFound, comments.add(db, arena, id, .{ .body = "Lost", .parent = 9 }, user));
    try testing.expectError(error.InvalidRequest, comments.add(db, arena, id, .{ .body = " \n" }, user));
    try testing.expectError(error.NotAuthor, comments.delete(db, arena, id, 1, agent));
    try comments.delete(db, arena, id, 1, user);
    try testing.expectError(error.InvalidState, comments.edit(db, arena, id, 1, "Back", null, user));
    try testing.expectEqual(4, try comments.add(db, arena, id, .{ .body = "Fourth" }, user));

    const all = try comments.list(db, arena, id);
    try testing.expectEqual(1, all[2].parent);
    try testing.expect(all[0].is_deleted and !all[0].isUnresolved());
    try testing.expectEqual(1, (try items.listEvents(db, arena, id))[0].comment);
}

test "only a whole thread is resolved, and once" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addProposal("login", &.{});
    _ = try comments.add(db, arena, id, .{ .body = "Check it", .commit = "a1b2c3", .path = "login.ts", .line = 12 }, user);
    _ = try comments.add(db, arena, id, .{ .body = "Done", .parent = 1 }, agent);

    try testing.expectError(error.InvalidRequest, comments.setResolved(db, arena, id, 2, true, null, user));
    try comments.setResolved(db, arena, id, 1, true, "d4e5f6", user);
    try comments.setResolved(db, arena, id, 1, true, "d4e5f6", user);
    try testing.expectEqual(1, (try items.listEvents(db, arena, id)).len);
    try testing.expectEqual(0, (try proposals.list(db, arena))[0].unresolved_count);
}

test "a person has one reaction on a text" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});
    _ = try comments.add(db, arena, id, .{ .body = "First" }, user);

    try items.react(db, arena, id, null, .ok, user);
    try items.react(db, arena, id, null, .not_sure, user);
    try items.react(db, arena, id, 1, .done, user);
    try items.react(db, arena, id, 1, .done, agent);
    try testing.expect(!try items.unreact(db, arena, id, 1, .ok, user));
    try testing.expect(try items.unreact(db, arena, id, 1, .done, user));
    const reactions = try items.listReactions(db, arena, id);
    try testing.expectEqual(2, reactions.len);
    try testing.expectEqual(.not_sure, reactions[0].kind);
    try testing.expectEqual(1, reactions[1].comment);
}

test "a branch has one open proposal" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const first = try f.addProposal("login", &.{});
    try testing.expectError(error.BranchHasProposal, f.addProposal("login", &.{}));
    try items.close(db, arena, first, commits, user);
    const second = try f.addProposal("login", &.{});
    try testing.expectError(error.BranchHasProposal, proposals.reopen(db, arena, first, user));
    try items.close(db, arena, second, commits, user);
    try proposals.reopen(db, arena, first, user);
    try testing.expectEqualStrings("open", try f.stateOf(first));
    try testing.expectEqual(null, (try proposals.get(db, arena, first)).head_commit);
}

test "a draft is open, is reopened as a draft and needs a branch to be ready" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addProposal(null, &.{});
    try testing.expectEqualStrings("open (draft)", try f.stateOf(id));
    try testing.expectEqual(1, (try items.summary(db, arena)).open_proposals);
    try items.close(db, arena, id, null, user);
    try testing.expectEqualStrings("closed", try f.stateOf(id));
    try testing.expectError(error.InvalidState, proposals.setDraft(db, arena, id, false, user));
    try proposals.reopen(db, arena, id, user);
    try testing.expectEqualStrings("open (draft)", try f.stateOf(id));
    try testing.expectError(error.InvalidState, proposals.setDraft(db, arena, id, false, user));
    try testing.expectError(error.InvalidState, proposals.setDraft(db, arena, id, true, user));
    const approval: proposals.Judgement = .{ .verdict = .approved, .head = commits.head, .requires_resolved = false };
    try testing.expectError(error.InvalidState, proposals.judge(db, arena, id, approval, user));

    const ready = try f.addProposal("login", &.{});
    try proposals.setDraft(db, arena, ready, true, user);
    try proposals.setDraft(db, arena, ready, false, user);
    try testing.expectEqualStrings("open", try f.stateOf(ready));

    try testing.expectError(error.BranchHasProposal, proposals.setBranch(db, arena, id, "login", user));
    try proposals.setBranch(db, arena, id, "form", user);
    try testing.expectError(error.InvalidState, proposals.setBranch(db, arena, id, "form", user));
    try proposals.setDraft(db, arena, id, false, user);
    try proposals.setBranch(db, arena, id, "renamed", user);
    try testing.expectEqual(id, try proposals.findOpen(db, arena, "renamed"));
    try items.close(db, arena, id, commits, user);
    try testing.expectError(error.InvalidState, proposals.setBranch(db, arena, id, "form", user));
}

test "an approval counts for its commit, and a merge closes the issues that are done" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const done = try f.addIssue("Done", &.{});
    const needed = try f.addIssue("Needed", &.{});
    const id = try f.addProposal("login", &.{ done, needed });
    _ = try f.addProposal("more", &.{needed});
    _ = try comments.add(db, arena, id, .{ .body = "Check it" }, user);

    const approval: proposals.Judgement = .{ .verdict = .approved, .head = commits.head, .requires_resolved = true };
    try testing.expectError(error.UnresolvedComments, proposals.judge(db, arena, id, approval, user));
    try comments.setResolved(db, arena, id, 1, true, commits.head, user);
    try testing.expectError(error.NotApproved, proposals.checkApproved(db, arena, id, commits.head));
    try proposals.judge(db, arena, id, approval, user);
    try testing.expectEqual(.approved, try proposals.verdictAt(db, arena, id, commits.head));
    try testing.expectEqual(null, try proposals.verdictAt(db, arena, id, "newer"));

    try testing.expectError(error.InvalidState, proposals.withdrawVerdict(db, arena, id, "newer", user));
    try proposals.withdrawVerdict(db, arena, id, commits.head, user);
    try testing.expectEqual(null, try proposals.verdictAt(db, arena, id, commits.head));
    try testing.expectError(error.InvalidState, proposals.withdrawVerdict(db, arena, id, commits.head, user));
    try proposals.judge(db, arena, id, approval, user);

    try proposals.checkApproved(db, arena, id, commits.head);
    try proposals.recordMerge(db, id, commits, "abcdef", user);
    try testing.expectEqualSlices(u32, &.{done}, try proposals.closeFinishedIssues(db, arena, id, user));
    try testing.expectEqualStrings("closed (merged)", try f.stateOf(id));
    try testing.expectEqualStrings("open", try f.stateOf(needed));
    try testing.expectError(error.InvalidState, proposals.reopen(db, arena, id, user));
}

test "a new base branch is recorded, and the verdicts before it no longer count" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addProposal("login", &.{});
    try proposals.judge(db, arena, id, .{ .verdict = .approved, .head = commits.head, .requires_resolved = false }, user);

    try testing.expectError(error.InvalidState, proposals.setBase(db, arena, id, "main", user));
    try testing.expectError(error.InvalidRequest, proposals.setBase(db, arena, id, "login", user));
    try proposals.setBase(db, arena, id, "dev", user);
    try testing.expectEqualStrings("dev", (try proposals.get(db, arena, id)).base_branch);
    try testing.expectEqual(null, try proposals.verdictAt(db, arena, id, commits.head));
    const events = try items.listEvents(db, arena, id);
    const last = events[events.len - 1];
    try testing.expectEqual(items.EventKind.base_changed, last.kind);
    try testing.expectEqualStrings("main dev", last.detail orelse "");
    try testing.expectError(error.InvalidState, proposals.withdrawVerdict(db, arena, id, commits.head, user));

    try proposals.judge(db, arena, id, .{ .verdict = .approved, .head = commits.head, .requires_resolved = false }, user);
    try testing.expectEqual(.approved, try proposals.verdictAt(db, arena, id, commits.head));
    try items.close(db, arena, id, commits, user);
    try testing.expectError(error.InvalidState, proposals.setBase(db, arena, id, "main", user));
}

test "an approved proposal is published once, keeps open and is not a draft or merged here" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addProposal("login", &.{});
    const url = "https://github.com/owner/repo/pull/12";

    try testing.expectError(error.NotApproved, proposals.checkPublishable(db, arena, id, commits.head, false));
    try proposals.checkPublishable(db, arena, id, commits.head, true);
    try proposals.judge(db, arena, id, .{ .verdict = .approved, .head = commits.head, .requires_resolved = false }, user);
    try proposals.checkPublishable(db, arena, id, commits.head, false);
    try proposals.checkNotPublished(db, arena, id);
    try proposals.recordPublish(db, arena, id, url, "release", user);

    try testing.expectEqualStrings("open (published)", try f.stateOf(id));
    try testing.expectEqualStrings(url, (try proposals.get(db, arena, id)).published_url orelse "");
    const events = try items.listEvents(db, arena, id);
    try testing.expectEqual(.published, events[events.len - 1].kind);
    try testing.expectEqualStrings(url ++ " release", events[events.len - 1].detail orelse "");
    try testing.expectError(error.InvalidState, proposals.checkPublishable(db, arena, id, commits.head, false));
    try testing.expectError(error.InvalidState, proposals.checkPublishable(db, arena, id, commits.head, true));
    try testing.expectError(error.InvalidState, proposals.checkNotPublished(db, arena, id));
    try testing.expectError(error.InvalidState, proposals.setDraft(db, arena, id, true, user));
}

test "a draft proposal is published only as a draft pull request, and stays a draft" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const draft = try f.addProposal(null, &.{});
    try testing.expectError(error.InvalidState, proposals.checkPublishable(db, arena, draft, commits.head, false));
    try proposals.checkPublishable(db, arena, draft, commits.head, true);
    try proposals.recordPublish(db, arena, draft, "https://github.com/o/r/pull/3", "main", user);
    try testing.expectEqualStrings("open (draft)", try f.stateOf(draft));
    try testing.expectError(error.InvalidState, proposals.checkPublishable(db, arena, draft, commits.head, true));
}

test "a merge on GitHub is recorded without the branch, and closes the issues that are done" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const done = try f.addIssue("Done", &.{});
    const id = try f.addProposal("login", &.{done});
    const other = try f.addProposal("other", &.{});
    try proposals.recordPublish(db, arena, id, "https://github.com/o/r/pull/1", "main", user);
    try proposals.recordPublish(db, arena, other, "https://github.com/o/r/pull/2", "main", user);
    try testing.expectEqual(2, (try proposals.listPublishedOpen(db, arena)).len);

    try proposals.recordMerge(db, id, null, "0123456789abcdef", user);
    try testing.expectEqualSlices(u32, &.{done}, try proposals.closeFinishedIssues(db, arena, id, user));
    try testing.expectEqualStrings("closed (merged)", try f.stateOf(id));
    const proposal = try proposals.get(db, arena, id);
    try testing.expectEqualStrings("0123456789abcdef", proposal.merge_commit orelse "");
    try testing.expectEqual(null, proposal.head_commit);
    try items.close(db, arena, other, null, user);
    try testing.expectEqualStrings("closed (published)", try f.stateOf(other));
    try testing.expectEqual(0, (try proposals.listPublishedOpen(db, arena)).len);
}

test "attachments with the same content share it until the last is deleted" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try f.addIssue("Login", &.{});
    const part_size = 1 << 20;
    const content = try arena.alloc(u8, 2 * part_size + 3);
    for (content, 0..) |*byte, i| byte.* = @truncate(i % 251);
    const new: attachments.New = .{ .name = "a.bin", .media_type = "application/octet-stream", .content = content };
    const first = try attachments.add(db, arena, id, new, user);
    const second = try attachments.add(db, arena, id, new, agent);
    const empty = try attachments.add(db, arena, id, .{ .name = "empty.txt", .media_type = "text/plain", .content = "" }, user);

    const attachment = try attachments.get(db, arena, second);
    try testing.expectEqual(content.len, attachment.size);
    try testing.expectEqualSlices(u8, content, try attachments.read(db, arena, attachment));
    for ([_]attachments.Range{
        .{ .start = 2, .end = 4 },
        .{ .start = part_size, .end = 2 * part_size },
        .{ .start = part_size - 1, .end = part_size + 1 },
        .{ .start = part_size - 1, .end = content.len },
        .{ .start = content.len - 1, .end = content.len },
    }) |range| {
        var written: std.Io.Writer.Allocating = .init(arena);
        try attachments.write(db, attachment, range, &written.writer);
        try testing.expectEqualSlices(u8, content[@intCast(range.start)..@intCast(range.end)], written.written());
    }
    try testing.expectEqualStrings("", try attachments.read(db, arena, try attachments.get(db, arena, empty)));

    const Counts = struct { files: u32, parts: u32 };
    const count = "SELECT (SELECT count(*) FROM files), (SELECT count(*) FROM file_parts)";
    try testing.expectEqual(Counts{ .files = 2, .parts = 3 }, try db.first(arena, Counts, count, .{}));
    try testing.expectError(error.Constraint, db.run("DELETE FROM files", .{}));
    try testing.expectError(error.NotAuthor, attachments.delete(db, arena, first, agent));
    try attachments.delete(db, arena, first, user);
    try testing.expectEqualSlices(u8, content, try attachments.read(db, arena, attachment));
    try attachments.delete(db, arena, second, agent);
    try testing.expectEqual(Counts{ .files = 1, .parts = 0 }, try db.first(arena, Counts, count, .{}));
}

test "an agent sees a request once, and then what others changed since" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const later: By = .{ .author = user.author, .at = "2026-01-31T09:25:00Z" };
    const id = try f.addIssue("Login", &.{});
    const first = try comments.add(db, arena, id, .{ .body = "Use a form" }, user);
    try testing.expectEqual(null, try visits.changesFor(db, arena, id, agent));

    try items.ask(db, arena, id, " Please check ", user);
    try testing.expectError(error.InvalidState, items.ask(db, arena, id, "", user));
    const request = (try items.findRequest(db, arena, id)).?;
    try testing.expectEqualStrings("Please check", request.note.?);
    try testing.expectEqual(1, (try items.listRequests(db, arena)).len);
    try visits.record(db, arena, id, agent);
    try testing.expectEqual(0, (try items.listRequests(db, arena)).len);
    try testing.expectError(error.InvalidState, items.cancelAsk(db, arena, id, user));

    const own = try comments.add(db, arena, id, .{ .body = "Looks good" }, agent);
    try items.edit(db, arena, id, .{ .title = "Sign in" }, later);
    try items.edit(db, arena, id, .{ .title = "Sign in form" }, later);
    try comments.edit(db, arena, id, first, "Use a dialog", null, later);
    const second = try comments.add(db, arena, id, .{ .body = "One more" }, later);
    try comments.setResolved(db, arena, id, own, true, null, later);
    try items.ask(db, arena, id, "", later);

    const changes = (try visits.changesFor(db, arena, id, agent)).?;
    try testing.expectEqualStrings(agent.at, changes.since);
    try testing.expectEqualStrings("Login", changes.old_text.?.title);
    try testing.expectEqualSlices(u32, &.{second}, changes.new_comments);
    try testing.expectEqualSlices(u32, &.{first}, changes.edited_comments);
    try testing.expectEqual(1, changes.events.len);
    try testing.expectEqual(.resolved, changes.events[0].kind);

    try visits.record(db, arena, id, .{ .author = agent.author, .at = "2026-01-31T09:30:00Z" });
    const none = (try visits.changesFor(db, arena, id, agent)).?;
    try testing.expectEqual(null, none.old_text);
    try testing.expectEqual(0, none.new_comments.len + none.edited_comments.len + none.events.len);
}

test "a trigger has one or more events, in their order, and is required only with proposal" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const command = try commands.create(db, arena, .{ .name = "test", .line = "true" }, user);
    const fields: triggers.Fields = .{ .name = "check", .command_ids = &.{command} };

    var none = fields;
    none.events = &.{};
    try testing.expectError(error.InvalidRequest, triggers.create(db, arena, none, user));
    var both = fields;
    both.events = &.{ .approved, .proposal, .approved };
    const id = try triggers.create(db, arena, both, user);
    try testing.expectEqualSlices(triggers.Event, &.{ .proposal, .approved }, try triggers.listEvents(db, arena, id));
    try testing.expectEqual(1, (try triggers.listOf(db, arena, .approved)).len);
    try testing.expectEqual(0, (try triggers.listOf(db, arena, .merged)).len);

    try triggers.setRequired(db, arena, &.{id});
    try triggers.edit(db, arena, id, .{ .name = "renamed" }, user);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"renamed"}), try triggers.listRequiredNames(db, arena));
    try triggers.edit(db, arena, id, .{ .events = &.{.merged} }, user);
    try testing.expectEqualSlices(triggers.Event, &.{.merged}, try triggers.listEvents(db, arena, id));
    try testing.expectEqual(0, (try triggers.listRequiredNames(db, arena)).len);
    try testing.expectError(error.InvalidRequest, triggers.setRequired(db, arena, &.{id}));
}

test "the run of a trigger job that waits is cancelled, also with the trigger" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try commands.create(db, arena, .{ .name = "test", .line = "true" }, user);
    const trigger_id = try triggers.create(db, arena, .{ .name = "deploy", .events = &.{.merged}, .command_ids = &.{id} }, user);
    const new: jobs.New = .{ .origin = .trigger, .trigger = try triggers.getById(db, arena, trigger_id), .event = .merged, .command_ids = &.{id}, .proposal_id = try f.addProposal("login", &.{}), .worktree = "w" };
    var runs: [2]u32 = undefined;
    for (&runs) |*run| {
        const job = try jobs.create(db, new, user);
        run.* = try jobs.addRun(db, arena, job, 0, try commands.getById(db, arena, id), user.at);
        try testing.expectEqual(.waiting, (try jobs.listRuns(db, arena, job))[0].state);
    }

    const first = try jobs.getRun(db, arena, runs[0]);
    try testing.expectEqual(0, (try jobs.cancel(db, arena, first.job_id, user.at)).len);
    try testing.expectEqual(.cancelled, (try jobs.getRun(db, arena, runs[0])).state);

    const second = try jobs.getRun(db, arena, runs[1]);
    const changed = try commands.edit(db, arena, id, .{ .line = "false" }, user);
    try testing.expectEqualStrings("true", changed.line);
    try testing.expectEqual(runs[1], try jobs.addRun(db, arena, second.job_id, 0, try commands.getById(db, arena, id), agent.at));
    const restarted = try jobs.getRun(db, arena, runs[1]);
    try testing.expectEqualStrings("false", restarted.line);
    try testing.expectEqualStrings(agent.at, restarted.started_at);

    try triggers.delete(db, arena, trigger_id, user.at);
    try testing.expectEqual(.cancelled, (try jobs.getRun(db, arena, runs[1])).state);
}

test "the run of a job that ends before its command starts ends with it" {
    var f: Fixture = try .init();
    defer f.deinit();
    const db = &f.db;
    const arena = f.arena_state.allocator();
    const id = try commands.create(db, arena, .{ .name = "test", .line = "true" }, user);
    const command = try commands.getById(db, arena, id);
    const job = try jobs.create(db, .{ .origin = .shortcut, .command_id = id, .worktree = "w" }, user);
    const run = try jobs.addRun(db, arena, job, 0, command, user.at);

    try testing.expectError(error.CommandInUse, commands.delete(db, arena, id));
    try jobs.finish(db, job, .failed, "git worktree add failed", agent.at);
    const ended = try jobs.getRun(db, arena, run);
    try testing.expectEqual(.failed, ended.state);
    try testing.expectEqualStrings(agent.at, ended.finished_at.?);

    // One that an older version left running.
    try db.run("UPDATE runs SET state = 'running', finished_at = NULL WHERE id = ?", .{run});
    try testing.expect(try jobs.hasLeftRuns(db, arena));
    try jobs.endLeftRuns(db);
    try testing.expect(!try jobs.hasLeftRuns(db, arena));
    try testing.expectEqual(.failed, (try jobs.getRun(db, arena, run)).state);
    try commands.delete(db, arena, id);
}
