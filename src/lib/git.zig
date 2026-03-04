const std = @import("std");

pub const GitResult = struct {
    stdout: []const u8,
    stderr: []const u8,
    exit_code: u8,

    pub fn deinit(self: *GitResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }

    pub fn success(self: GitResult) bool {
        return self.exit_code == 0;
    }
};

/// Run a git command and capture output.
pub fn run(allocator: std.mem.Allocator, args: []const []const u8) !GitResult {
    const argv = try allocator.alloc([]const u8, args.len + 1);
    defer allocator.free(argv);
    argv[0] = "git";
    @memcpy(argv[1..], args);

    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
    });

    const exit_code: u8 = switch (result.term) {
        .Exited => |code| code,
        else => 1,
    };

    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .exit_code = exit_code,
    };
}

/// Run git and return stdout, or error if command fails.
pub fn runOrFail(allocator: std.mem.Allocator, args: []const []const u8) ![]const u8 {
    var result = try run(allocator, args);
    if (!result.success()) {
        defer result.deinit(allocator);
        return error.GitCommandFailed;
    }
    allocator.free(result.stderr);
    return result.stdout;
}
