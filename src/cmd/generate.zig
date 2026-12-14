const std = @import("std");

const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

// Embedded resources
const hooks_template = @embedFile("../resources/hooks.json");
const review_cmd_template = @embedFile("../resources/lh-review.md");
const issue_cmd_template = @embedFile("../resources/lh-issue.md");
const status_cmd_template = @embedFile("../resources/lh-status.md");
const work_cmd_template = @embedFile("../resources/lh-work.md");
const prompts_template = @embedFile("../resources/claude-md-section.md");
const check_deny_script = @embedFile("../resources/check-deny.sh");
const log_permission_script = @embedFile("../resources/log-permission.sh");

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = allocator;

    if (args.len == 0) {
        try out_file().writeAll(
            \\Usage: lh generate <target>
            \\
            \\Targets:
            \\  hooks      Output settings.local.json hooks configuration
            \\  commands   Output slash command files
            \\  prompts    Output CLAUDE.local.md section
            \\
        );
        return;
    }

    const target: []const u8 = args[0];

    if (std.mem.eql(u8, target, "hooks")) {
        try out_file().writeAll(hooks_template);
        try out_file().writeAll("\n=== .localhub/hooks/check-deny.sh ===\n");
        try out_file().writeAll(check_deny_script);
        try out_file().writeAll("\n=== .localhub/hooks/log-permission.sh ===\n");
        try out_file().writeAll(log_permission_script);
    } else if (std.mem.eql(u8, target, "commands")) {
        try out_file().writeAll("=== .claude/commands/lh-review.md ===\n");
        try out_file().writeAll(review_cmd_template);
        try out_file().writeAll("\n=== .claude/commands/lh-issue.md ===\n");
        try out_file().writeAll(issue_cmd_template);
        try out_file().writeAll("\n=== .claude/commands/lh-status.md ===\n");
        try out_file().writeAll(status_cmd_template);
        try out_file().writeAll("\n=== .claude/commands/lh-work.md ===\n");
        try out_file().writeAll(work_cmd_template);
    } else if (std.mem.eql(u8, target, "prompts")) {
        try out_file().writeAll(prompts_template);
    } else {
        try err_file().writeAll("[lh] error: unknown generate target (hooks/commands/prompts)\n");
        std.process.exit(1);
    }
}
