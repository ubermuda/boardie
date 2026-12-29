const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const libraries: std.Build.LazyPath = .{ .cwd_relative = b.option([]const u8, "libraries", "Folder that the script called libraries fills") orelse "out/libraries" };
    const given = b.option([]const u8, "web", "Folder with the built web app");

    // Parts that know nothing of the rest, so they can be tested without it. Each is a folder in src.
    const admin = b.option(bool, "admin", "Build the separate beta admin program") orelse false;
    const modules = parts(b, target, optimize, libraries, admin);
    const web = given orelse if (admin) "" else {
        b.getInstallStep().dependOn(&b.addFail("say where the built web app is with -Dweb=folder").step);
        return;
    };

    const m = b.createModule(.{ .root_source_file = b.path(if (admin) "src/admin.zig" else "src/boardie.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = optimize != .debug });
    const options = b.addOptions();
    options.addOption([]const u8, "version", b.option([]const u8, "version", "Such as 1.2.3 for a release, or 1.2.3+4 for 4 changes after it") orelse "dev");
    options.addOption([]const u8, "commit", b.option([]const u8, "commit", "The full hash of the commit") orelse "");
    options.addOption(bool, "testing", b.option(bool, "testing", "Listen to the settings that tests need, BOARDIE_TEST_...") orelse false);
    m.addOptions("build_options", options);
    m.addCSourceFile(.{
        .file = libraries.path(b, "sqlite/sqlite3/sqlite3.c"),
        // SQLite features used by the server and its migrations.
        .flags = &.{
            "-DSQLITE_CORE",               "-DSQLITE_DEFAULT_FOREIGN_KEYS=1",  "-DSQLITE_ENABLE_API_ARMOR",        "-DSQLITE_ENABLE_COLUMN_METADATA",
            "-DSQLITE_ENABLE_DBSTAT_VTAB", "-DSQLITE_ENABLE_FTS3",             "-DSQLITE_ENABLE_FTS3_PARENTHESIS", "-DSQLITE_ENABLE_FTS5",
            "-DSQLITE_ENABLE_JSON1",       "-DSQLITE_ENABLE_LOAD_EXTENSION=1", "-DSQLITE_ENABLE_RTREE",            "-DSQLITE_ENABLE_STAT4",
            "-DSQLITE_SOUNDEX",            "-DSQLITE_THREADSAFE=1",            "-DSQLITE_USE_URI",                 "-DHAVE_USLEEP=1",
            "-DHAVE_ISNAN",                "-D_POSIX_THREAD_SAFE_FUNCTIONS",   "-DHAVE_LOCALTIME_R",               "-fno-sanitize=undefined",
        },
    });
    if (admin) m.addCSourceFile(.{ .file = b.path("src/admin.c") });
    if (target.result.os.tag == .linux) m.addCSourceFile(.{ .file = b.path("src/stat.c") });
    for (modules) |x| m.addImport(x.name, x.module);
    for ([_][]const u8{ "jpeg/LICENSE.md", "jpeg/README.ijg", "webp/COPYING", "webp/PATENTS", "lcms/LICENSE" }) |f| {
        m.addAnonymousImport(f, .{ .root_source_file = libraries.path(b, f) });
    }
    if (!admin) m.addAnonymousImport("dist", .{ .root_source_file = folder(b, web) catch @panic("reading the built web app") });
    // The same migrations, emails, and guides as the Go server.
    const go = b.option([]const u8, "go", "Folder with the Go server's packages, which has the migrations, the emails, and the guide for agents") orelse "../internal";
    if (admin) m.addAnonymousImport("admin_files", .{ .root_source_file = folder(b, b.pathJoin(&.{ go, "admin/files" })) catch @panic("reading the admin files") });
    for ([_][]const u8{ "mail/email.html", "mail/bird.png", "mail/bird-dark.png", "api/docs.html", "api/agents.md", "../web/openapi.json" }) |f| {
        m.addAnonymousImport(std.fs.path.basename(f), .{ .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ go, f }) } });
    }
    for ([_][]const u8{ "sqlite", "postgres" }) |name| {
        m.addAnonymousImport(b.fmt("{s}_migrations", .{name}), .{ .root_source_file = folder(b, b.pathJoin(&.{ go, name, "migrations" })) catch @panic("reading the migrations") });
    }

    // With musl, a program is on its own unless it's told not to be. Then it can't load the library for
    // PostgreSQL.
    const exe = b.addExecutable(.{ .name = if (admin) "admin" else "boardie", .root_module = m, .linkage = if (target.result.isMuslLibC()) .dynamic else null });
    b.installArtifact(exe);
    if (admin) return;
    const tests = b.addTest(.{ .root_module = m });
    const step = b.step("test", "Run all tests");
    step.dependOn(&b.addRunArtifact(tests).step);
    for (modules) |x| step.dependOn(x.tests);
}

const Part = struct { name: []const u8, module: *std.Build.Module, tests: *std.Build.Step };

/// Whoever reads something from outside has fuzz tests: zig build test-outside --fuzz=1M
fn parts(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, libraries: std.Build.LazyPath, admin: bool) []const Part {
    const wanted = b.option([]const u8, "only", "Run only the tests with this in their name");
    const all = [_]struct { []const u8, []const []const u8 }{
        .{ "text", &.{} },
        .{ "address", &.{} },
        .{ "body", &.{} },
        .{ "request", &.{ "text", "address", "body" } },
        .{ "pictures", &.{} },
        .{ "passes", &.{"address"} },
        .{ "outside", &.{ "text", "address", "body" } },
    };
    // Only their tests use it.
    const odd = b.createModule(.{ .root_source_file = b.path("src/odd/odd.zig"), .target = target, .optimize = optimize });
    const out = b.allocator.alloc(Part, all.len) catch @panic("out of memory");
    for (all, out, 0..) |x, *part, i| {
        const name, const uses = x;
        const module = b.createModule(.{ .root_source_file = b.path(b.fmt("src/{s}/{s}.zig", .{ name, name })), .target = target, .optimize = optimize, .link_libc = true });
        for (uses) |u| {
            for (out[0..i]) |y| {
                if (std.mem.eql(u8, y.name, u)) module.addImport(u, y.module);
            }
        }
        module.addImport("odd", odd);
        if (!admin and std.mem.eql(u8, name, "pictures")) {
            // The fuzzer can only follow what is written in Zig.
            const c = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .strip = optimize != .debug, .fuzz = false });
            images(b, c, libraries);
            module.linkLibrary(b.addLibrary(.{ .name = "pictures", .root_module = c, .linkage = .static, .use_llvm = true }));
        }
        // Zig's own compiler can't tell the fuzzer which paths were taken.
        const tests = b.addTest(.{ .name = name, .root_module = module, .use_llvm = true, .filters = if (wanted) |w| b.dupeStrings(&.{w}) else &.{} });
        const step = b.step(b.fmt("test-{s}", .{name}), b.fmt("Run the tests of src/{s}. With --fuzz=1M, also give each fuzz test a million odd inputs", .{name}));
        step.dependOn(&b.addRunArtifact(tests).step);
        part.* = .{ .name = name, .module = module, .tests = step };
    }
    return out;
}

/// The libraries for small versions of images: JPEG, WebP, and the colors in photos. PNG and GIF are
/// read in Zig.
fn images(b: *std.Build, m: *std.Build.Module, libraries: std.Build.LazyPath) void {
    const jpeg = libraries.path(b, "jpeg");
    const config = b.addConfigHeader(.{ .style = .{ .cmake = jpeg.path(b, "src/jconfig.h.in") }, .include_path = "jconfig.h" }, .{
        .JPEG_LIB_VERSION = 62,
        .VERSION = .@"3.2.2",
        .LIBJPEG_TURBO_VERSION_NUMBER = 3002002,
        .C_ARITH_CODING_SUPPORTED = 1,
        .D_ARITH_CODING_SUPPORTED = 1,
        .WITH_SIMD = null,
        .RIGHT_SHIFT_IS_UNSIGNED = null,
    });
    const internal = b.addConfigHeader(.{ .style = .{ .cmake = jpeg.path(b, "src/jconfigint.h.in") }, .include_path = "jconfigint.h" }, .{
        .BUILD = "",
        .HIDDEN = .@"__attribute__((visibility(\"hidden\")))",
        .INLINE = .@"inline __attribute__((always_inline))",
        .THREAD_LOCAL = .__thread,
        .CMAKE_PROJECT_NAME = "libjpeg-turbo",
        .VERSION = "3.2.2",
        .SIZE_T = @divExact(m.resolved_target.?.result.ptrBitWidth(), 8),
        .HAVE_BUILTIN_CTZL = 1,
        .HAVE_INTRIN_H = null,
        .C_ARITH_CODING_SUPPORTED = 1,
        .D_ARITH_CODING_SUPPORTED = 1,
        .WITH_SIMD = null,
        .SIMD_ARCHITECTURE = .NONE,
        .WITH_SIMDE = null,
        .WITH_PROFILE = null,
    });
    const about = b.addConfigHeader(.{ .style = .{ .cmake = jpeg.path(b, "src/jversion.h.in") }, .include_path = "jversion.h" }, .{ .COPYRIGHT_YEAR = .@"1991-2026" });
    for ([_]*std.Build.Step.ConfigHeader{ config, internal, about }) |h| m.addConfigHeader(h);
    m.addIncludePath(jpeg.path(b, "src"));
    m.addCSourceFiles(.{ .files = &.{"src/pictures/image.c"} });
    m.addCSourceFiles(.{ .root = jpeg, .flags = &.{"-fno-sanitize=undefined"}, .files = &.{
        "src/jcapimin.c",            "src/wrapper/jcapistd-8.c",  "src/wrapper/jcapistd-12.c", "src/wrapper/jcapistd-16.c",
        "src/wrapper/jccoefct-8.c",  "src/wrapper/jccoefct-12.c", "src/wrapper/jccolor-8.c",   "src/wrapper/jccolor-12.c",
        "src/wrapper/jccolor-16.c",  "src/wrapper/jcdctmgr-8.c",  "src/wrapper/jcdctmgr-12.c", "src/wrapper/jcdiffct-8.c",
        "src/wrapper/jcdiffct-12.c", "src/wrapper/jcdiffct-16.c", "src/jchuff.c",              "src/jcicc.c",
        "src/jcinit.c",              "src/jclhuff.c",             "src/wrapper/jclossls-8.c",  "src/wrapper/jclossls-12.c",
        "src/wrapper/jclossls-16.c", "src/wrapper/jcmainct-8.c",  "src/wrapper/jcmainct-12.c", "src/wrapper/jcmainct-16.c",
        "src/jcmarker.c",            "src/jcmaster.c",            "src/jcomapi.c",             "src/jcparam.c",
        "src/jcphuff.c",             "src/wrapper/jcprepct-8.c",  "src/wrapper/jcprepct-12.c", "src/wrapper/jcprepct-16.c",
        "src/wrapper/jcsample-8.c",  "src/wrapper/jcsample-12.c", "src/wrapper/jcsample-16.c", "src/jctrans.c",
        "src/jdapimin.c",            "src/wrapper/jdapistd-8.c",  "src/wrapper/jdapistd-12.c", "src/wrapper/jdapistd-16.c",
        "src/jdatadst.c",            "src/jdatasrc.c",            "src/wrapper/jdcoefct-8.c",  "src/wrapper/jdcoefct-12.c",
        "src/wrapper/jdcolor-8.c",   "src/wrapper/jdcolor-12.c",  "src/wrapper/jdcolor-16.c",  "src/wrapper/jddctmgr-8.c",
        "src/wrapper/jddctmgr-12.c", "src/wrapper/jddiffct-8.c",  "src/wrapper/jddiffct-12.c", "src/wrapper/jddiffct-16.c",
        "src/jdhuff.c",              "src/jdicc.c",               "src/jdinput.c",             "src/jdlhuff.c",
        "src/wrapper/jdlossls-8.c",  "src/wrapper/jdlossls-12.c", "src/wrapper/jdlossls-16.c", "src/wrapper/jdmainct-8.c",
        "src/wrapper/jdmainct-12.c", "src/wrapper/jdmainct-16.c", "src/jdmarker.c",            "src/jdmaster.c",
        "src/wrapper/jdmerge-8.c",   "src/wrapper/jdmerge-12.c",  "src/jdphuff.c",             "src/wrapper/jdpostct-8.c",
        "src/wrapper/jdpostct-12.c", "src/wrapper/jdpostct-16.c", "src/wrapper/jdsample-8.c",  "src/wrapper/jdsample-12.c",
        "src/wrapper/jdsample-16.c", "src/jdtrans.c",             "src/jerror.c",              "src/jfdctflt.c",
        "src/wrapper/jfdctfst-8.c",  "src/wrapper/jfdctfst-12.c", "src/wrapper/jfdctint-8.c",  "src/wrapper/jfdctint-12.c",
        "src/wrapper/jidctflt-8.c",  "src/wrapper/jidctflt-12.c", "src/wrapper/jidctfst-8.c",  "src/wrapper/jidctfst-12.c",
        "src/wrapper/jidctint-8.c",  "src/wrapper/jidctint-12.c", "src/wrapper/jidctred-8.c",  "src/wrapper/jidctred-12.c",
        "src/jmemmgr.c",             "src/jmemnobs.c",            "src/jpeg_nbits.c",          "src/wrapper/jquant1-8.c",
        "src/wrapper/jquant1-12.c",  "src/wrapper/jquant2-8.c",   "src/wrapper/jquant2-12.c",  "src/wrapper/jutils-8.c",
        "src/wrapper/jutils-12.c",   "src/wrapper/jutils-16.c",   "src/jaricom.c",             "src/jcarith.c",
        "src/jdarith.c",
    } });

    // Only what reads an image.
    const webp = libraries.path(b, "webp");
    m.addIncludePath(webp);
    m.addIncludePath(webp.path(b, "src"));
    m.addCSourceFiles(.{ .root = webp, .flags = &.{"-fno-sanitize=undefined"}, .files = &.{
        "src/dec/alpha_dec.c",           "src/dec/buffer_dec.c",            "src/dec/frame_dec.c",             "src/dec/idec_dec.c",               "src/dec/io_dec.c",
        "src/dec/quant_dec.c",           "src/dec/tree_dec.c",              "src/dec/vp8_dec.c",               "src/dec/vp8l_dec.c",               "src/dec/webp_dec.c",
        "src/dsp/alpha_processing.c",    "src/dsp/alpha_processing_neon.c", "src/dsp/alpha_processing_sse2.c", "src/dsp/alpha_processing_sse41.c", "src/dsp/cpu.c",
        "src/dsp/dec.c",                 "src/dsp/dec_clip_tables.c",       "src/dsp/dec_neon.c",              "src/dsp/dec_sse2.c",               "src/dsp/dec_sse41.c",
        "src/dsp/filters.c",             "src/dsp/filters_neon.c",          "src/dsp/filters_sse2.c",          "src/dsp/lossless.c",               "src/dsp/lossless_avx2.c",
        "src/dsp/lossless_neon.c",       "src/dsp/lossless_sse2.c",         "src/dsp/lossless_sse41.c",        "src/dsp/rescaler.c",               "src/dsp/rescaler_neon.c",
        "src/dsp/rescaler_sse2.c",       "src/dsp/upsampling.c",            "src/dsp/upsampling_neon.c",       "src/dsp/upsampling_sse2.c",        "src/dsp/upsampling_sse41.c",
        "src/dsp/yuv.c",                 "src/dsp/yuv_neon.c",              "src/dsp/yuv_sse2.c",              "src/dsp/yuv_sse41.c",              "src/utils/bit_reader_utils.c",
        "src/utils/color_cache_utils.c", "src/utils/filters_utils.c",       "src/utils/huffman_utils.c",       "src/utils/palette.c",              "src/utils/quant_levels_dec_utils.c",
        "src/utils/random_utils.c",      "src/utils/rescaler_utils.c",      "src/utils/thread_utils.c",        "src/utils/utils.c",
    } });

    const lcms = libraries.path(b, "lcms");
    m.addIncludePath(lcms.path(b, "include"));
    m.addCSourceFiles(.{ .root = lcms, .flags = &.{ "-fno-sanitize=undefined", "-DCMS_NO_REGISTER_KEYWORD" }, .files = &.{
        "src/cmsalpha.c", "src/cmscam02.c", "src/cmscgats.c", "src/cmscnvrt.c", "src/cmserr.c",    "src/cmsgamma.c", "src/cmsgmt.c",
        "src/cmshalf.c",  "src/cmsintrp.c", "src/cmsio0.c",   "src/cmsio1.c",   "src/cmslut.c",    "src/cmsmd5.c",   "src/cmsmtrx.c",
        "src/cmsnamed.c", "src/cmsopt.c",   "src/cmspack.c",  "src/cmspcs.c",   "src/cmsplugin.c", "src/cmsps2.c",   "src/cmssamp.c",
        "src/cmssm.c",    "src/cmstypes.c", "src/cmsvirt.c",  "src/cmswtpnt.c", "src/cmsxform.c",
    } });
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
    while (try walker.next(io)) |f| switch (f.kind) {
        .file => try names.append(b.allocator, b.dupe(f.path)),
        .directory => b.dependOnDirectoryContents(.{ .cwd_relative = b.pathJoin(&.{ from, f.path }) }),
        else => {},
    };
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
