// Run these two fuzzers without compiling the server or its C libraries.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const text = b.createModule(.{ .root_source_file = b.path("../../src/text/text.zig"), .target = target, .link_libc = true });
    const rules = b.createModule(.{ .root_source_file = b.path("../../src/rules.zig"), .target = target });
    rules.addImport("text", text);
    const root = b.createModule(.{ .root_source_file = b.path("fuzz.zig"), .target = target });
    root.addImport("rules", rules);
    const tests = b.addTest(.{ .root_module = root, .use_llvm = true, .filters = &.{b.option([]const u8, "only", "Fuzzer to run") orelse ""} });
    b.getInstallStep().dependOn(&b.addRunArtifact(tests).step);
}
