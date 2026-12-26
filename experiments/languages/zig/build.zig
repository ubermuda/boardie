const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The folder with sqlite3.c, such as the one of libsqlite3-sys that the Rust server uses.
    const sqlite: std.Build.LazyPath = .{ .cwd_relative = b.option([]const u8, "sqlite", "Folder with sqlite3.c") orelse @panic("say where sqlite3.c is with -Dsqlite=folder") };
    const web = b.option([]const u8, "web", "Folder with the built web app") orelse @panic("say where the built web app is with -Dweb=folder");

    const m = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = optimize != .debug });
    m.addCSourceFile(.{
        .file = sqlite.path(b, "sqlite3.c"),
        // The same as in the Rust server.
        .flags = &.{
            "-DSQLITE_CORE",                 "-DSQLITE_DEFAULT_FOREIGN_KEYS=1", "-DSQLITE_ENABLE_API_ARMOR",       "-DSQLITE_ENABLE_COLUMN_METADATA",
            "-DSQLITE_ENABLE_DBSTAT_VTAB",   "-DSQLITE_ENABLE_FTS3",            "-DSQLITE_ENABLE_FTS3_PARENTHESIS", "-DSQLITE_ENABLE_FTS5",
            "-DSQLITE_ENABLE_JSON1",         "-DSQLITE_ENABLE_LOAD_EXTENSION=1", "-DSQLITE_ENABLE_RTREE",           "-DSQLITE_ENABLE_STAT4",
            "-DSQLITE_SOUNDEX",              "-DSQLITE_THREADSAFE=1",           "-DSQLITE_USE_URI",                "-DHAVE_USLEEP=1",
            "-DHAVE_ISNAN",                  "-D_POSIX_THREAD_SAFE_FUNCTIONS",  "-DHAVE_LOCALTIME_R",              "-fno-sanitize=undefined",
        },
    });
    m.addAnonymousImport("dist", .{ .root_source_file = dist(b, web) catch @panic("reading the built web app") });

    const exe = b.addExecutable(.{ .name = "boardie", .root_module = m });
    b.installArtifact(exe);
    const tests = b.addTest(.{ .root_module = m });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);
}

/// The built web app goes into the program: a copy of it, and a list of the files in it.
fn dist(b: *std.Build, from: []const u8) !std.Build.LazyPath {
    const io = b.graph.io;
    b.dependOnDirectoryContents(.{ .cwd_relative = from });
    var dir = try std.Io.Dir.cwd().openDir(io, from, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(b.allocator);
    defer walker.deinit();
    const files = b.addWriteFiles();
    var list: std.ArrayList(u8) = .empty;
    try list.appendSlice(b.allocator, "pub const files = [_]struct { name: []const u8, bytes: []const u8 }{\n");
    while (try walker.next(io)) |f| {
        if (f.kind != .file) continue;
        _ = files.addCopyFile(.{ .cwd_relative = b.pathJoin(&.{ from, f.path }) }, b.dupe(f.path));
        try list.print(b.allocator, "    .{{ .name = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ f.path, f.path });
    }
    try list.appendSlice(b.allocator, "};\n");
    return files.add("dist.zig", list.items);
}
