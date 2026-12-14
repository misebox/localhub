const std = @import("std");
const cli = @import("../lib/cli.zig");

// Embedded resources
const hooks_template = @embedFile("../resources/hooks.json");
const review_cmd_template = @embedFile("../resources/lh-review.md");
const issue_cmd_template = @embedFile("../resources/lh-issue.md");
const status_cmd_template = @embedFile("../resources/lh-status.md");
const work_cmd_template = @embedFile("../resources/lh-work.md");
const prompts_template = @embedFile("../resources/claude-md-section.md");
const check_deny_script = @embedFile("../resources/check-deny.sh");
const log_permission_script = @embedFile("../resources/log-permission.sh");

pub fn run(io: std.Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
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
        try cli.write(io, hooks_template ++
            "\n=== .localhub/hooks/check-deny.sh ===\n" ++ check_deny_script ++
            "\n=== .localhub/hooks/log-permission.sh ===\n" ++ log_permission_script);
    } else if (std.mem.eql(u8, target, "commands")) {
        try cli.write(io, "=== .claude/commands/lh-review.md ===\n" ++ review_cmd_template ++
            "\n=== .claude/commands/lh-issue.md ===\n" ++ issue_cmd_template ++
            "\n=== .claude/commands/lh-status.md ===\n" ++ status_cmd_template ++
            "\n=== .claude/commands/lh-work.md ===\n" ++ work_cmd_template);
    } else if (std.mem.eql(u8, target, "prompts")) {
        try cli.write(io, prompts_template);
    } else {
        cli.fail(io, "unknown generate target (hooks/commands/prompts)", .{});
    }
}
