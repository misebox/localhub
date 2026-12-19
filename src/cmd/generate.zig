const std = @import("std");
const claude = @import("../lib/claude.zig");
const cli = @import("../lib/cli.zig");

pub const usage =
    \\Usage: lh hook generate <target>
    \\
    \\Print what `lh claude install` writes.
    \\
    \\Targets:
    \\  hooks    the hooks and the permission merged into the settings
    \\  skills   SKILL.md of each skill, as installed in a project
    \\
;

pub fn run(io: std.Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);
    const target: []const u8 = args[0];
    if (std.mem.eql(u8, target, "hooks")) return cli.write(io, claude.hooks_template);
    if (!std.mem.eql(u8, target, "skills")) cli.fail(io, "unknown generate target (run `lh hook generate --help`)", .{});
    inline for (claude.skills, 0..) |skill, i| {
        const separator = if (i == 0) "" else "\n";
        try cli.write(io, separator ++ "=== skills/" ++ skill.name ++ "/SKILL.md ===\n" ++ comptime claude.skillContent(skill, false));
    }
}
