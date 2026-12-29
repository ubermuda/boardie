const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const version = b.option([]const u8, "version", "Version for --version") orelse "dev";
    const commit = b.option([]const u8, "commit", "Commit of the build") orelse "";
    const options = b.addOptions();
    options.addOption([]const u8, "text", if (commit.len == 0) version else b.fmt("{s} ({s})", .{ version, commit[0..@min(7, commit.len)] }));
    options.addOption(bool, "testing", b.option(bool, "testing", "Allow the integration tests to check examples without executing them") orelse false);
    const module = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
    });
    module.addOptions("version", options);
    b.installArtifact(b.addExecutable(.{ .name = "boardie", .root_module = module }));
    const tests = b.addTest(.{ .root_module = module });
    b.step("test", "Test the CLI").dependOn(&b.addRunArtifact(tests).step);
}
