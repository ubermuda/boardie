const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The folder with sqlite3.c, such as the one of libsqlite3-sys that the Rust server uses.
    const sqlite: std.Build.LazyPath = .{ .cwd_relative = b.option([]const u8, "sqlite", "Folder with sqlite3.c") orelse @panic("say where sqlite3.c is with -Dsqlite=folder") };
    const web = b.option([]const u8, "web", "Folder with the built web app") orelse @panic("say where the built web app is with -Dweb=folder");

    const m = b.createModule(.{ .root_source_file = b.path("src/boardie.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = optimize != .debug });
    const options = b.addOptions();
    options.addOption([]const u8, "version", b.option([]const u8, "version", "Such as 1.2.3 for a release, or 1.2.3+4 for 4 changes after it") orelse "dev");
    options.addOption([]const u8, "commit", b.option([]const u8, "commit", "The full hash of the commit") orelse "");
    options.addOption(bool, "testing", b.option(bool, "testing", "Listen to the settings that tests need, BOARDIE_TEST_...") orelse false);
    m.addOptions("build_options", options);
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
    m.addAnonymousImport("dist", .{ .root_source_file = folder(b, web) catch @panic("reading the built web app") });
    // The same migrations as the Go server.
    const go = b.option([]const u8, "go", "Folder with the Go server's packages, which has the migrations") orelse "../../../internal";
    for ([_][]const u8{ "sqlite", "postgres" }) |name| {
        m.addAnonymousImport(b.fmt("{s}_migrations", .{name}), .{ .root_source_file = folder(b, b.pathJoin(&.{ go, name, "migrations" })) catch @panic("reading the migrations") });
    }

    const exe = b.addExecutable(.{ .name = "boardie", .root_module = m });
    b.installArtifact(exe);
    const tests = b.addTest(.{ .root_module = m });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);
}

/// The files in a folder go into the program: a copy of them, and a list in the order of their names.
fn folder(b: *std.Build, from: []const u8) !std.Build.LazyPath {
    const io = b.graph.io;
    b.dependOnDirectoryContents(.{ .cwd_relative = from });
    var dir = try std.Io.Dir.cwd().openDir(io, from, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(b.allocator);
    defer walker.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |f| if (f.kind == .file) try names.append(b.allocator, b.dupe(f.path));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn before(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.before);
    const files = b.addWriteFiles();
    var list: std.ArrayList(u8) = .empty;
    try list.appendSlice(b.allocator, "pub const files = [_]struct { name: []const u8, bytes: [:0]const u8 }{\n");
    for (names.items) |name| {
        _ = files.addCopyFile(.{ .cwd_relative = b.pathJoin(&.{ from, name }) }, name);
        try list.print(b.allocator, "    .{{ .name = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ name, name });
    }
    try list.appendSlice(b.allocator, "};\n");
    return files.add("list.zig", list.items);
}
