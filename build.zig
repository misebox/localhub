const std = @import("std");
const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // build.zig.zon is the only place the version is written.
    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);

    const exe = b.addExecutable(.{
        .name = "lh",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addOptions("build_options", options);

    // Always with safety checks: it holds the only copy of the data.
    const sqbyte = b.dependency("sqbyte", .{ .target = target, .optimize = .safe });
    exe.root_module.addImport("sqbyte", sqbyte.module("sqbyte"));

    const build_web = b.addSystemCommand(&.{"bash"});
    build_web.addFileArg(b.path("scripts/build-web.sh"));
    const pages = build_web.addOutputDirectoryArg("web");
    _ = build_web.addDepFileOutputArg("web.d");
    for ([_][]const u8{ "index.html", "app.js", "app.css" }) |name| {
        exe.root_module.addAnonymousImport(name, .{ .root_source_file = pages.path(b, name) });
    }

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run lh");
    run_step.dependOn(&run_cmd.step);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);

    const e2e_cmd = b.addSystemCommand(&.{ "bash", "scripts/e2e.sh" });
    e2e_cmd.addArtifactArg(exe);
    e2e_cmd.has_side_effects = true;
    const e2e_step = b.step("e2e", "Run end-to-end tests against throwaway git repositories");
    e2e_step.dependOn(&e2e_cmd.step);
}
