//! Generate license notices for the web app from its lock file and installed
//! packages. The server adds the notices of its compiled dependencies.
const std = @import("std");
const S = []const u8;
const Text = struct { body: S, main: bool };
const Notice = struct { body: S, owners: std.ArrayList(S) = .empty };
const Package = struct { version: S = "", dev: bool = false };
const Lock = struct { packages: std.json.ArrayHashMap(Package) };
const Strings = std.ArrayList(S);
const eq = std.ascii.eqlIgnoreCase;
const cwd = std.Io.Dir.cwd();

/// Review a license for compatibility with AGPL before adding it here.
const known = [_][2]S{
    .{ "Apache-2.0", "Apache License Version 2.0" },
    .{ "BSD", "Redistribution and use in source and binary forms" },
    .{ "CC0-1.0", "CC0 1.0 Universal" },
    .{ "ISC", "Permission to use, copy, modify, and/or distribute this software for any purpose" },
    .{ "ISC", "Permission to use, copy, modify, and distribute this software for any purpose" },
    .{ "MIT", "Permission is hereby granted, free of charge, to any person obtaining a copy" },
    .{ "MPL-2.0", "Mozilla Public License Version 2.0" },
    .{ "MPL-2.0", "Mozilla Public License, version 2.0" },
    .{ "OFL-1.1", "SIL OPEN FONT LICENSE Version 1.1" },
    .{ "Public domain", "The author disclaims copyright to this source code" },
};

fn less(_: void, x: S, y: S) bool {
    return std.mem.lessThan(u8, x, y);
}
fn add(a: std.mem.Allocator, names: *Strings, name: S) !void {
    for (names.items) |s| if (std.mem.eql(u8, s, name)) return;
    try names.append(a, name);
}
fn normalize(a: std.mem.Allocator, text: S) !S {
    var words = std.mem.tokenizeAny(u8, text, " \r\n\t\x0b\x0c");
    var out: std.ArrayList(u8) = .empty;
    while (words.next()) |word| {
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, word);
    }
    return out.items;
}

// Identify the main license separately from additional notices and patent grants.
fn classify(name: S) ?bool {
    const file = if (std.ascii.startsWithIgnoreCase(name, "un")) name[2..] else name;
    const n = std.mem.findAny(u8, file, "-.") orelse file.len;
    const stem = file[0..n];
    if (eq(stem, "notice") or eq(stem, "patents")) return false;
    if (!eq(stem, "license") and !eq(stem, "licence") and !eq(stem, "copying")) return null;
    return n == file.len or eq(file[n..], ".txt") or eq(file[n..], ".md");
}

fn read(a: std.mem.Allocator, io: std.Io, path: S, name: S) ![]const Text {
    var dir = try cwd.openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: Strings = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |e| {
        if (e.kind == .directory and std.mem.eql(u8, e.name, "LICENSES")) {
            var more = try dir.openDir(io, e.name, .{ .iterate = true });
            defer more.close(io);
            var it = more.iterate();
            while (try it.next(io)) |extra| try names.append(a, try std.fmt.allocPrint(a, "LICENSES/{s}", .{extra.name}));
        } else if (e.kind != .directory and classify(e.name) != null) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort(S, names.items, {}, less);
    var texts: std.ArrayList(Text) = .empty;
    for (names.items) |file| {
        var body: S = try dir.readFileAlloc(io, file, a, .unlimited);
        if (eq(name, "vite")) if (std.mem.find(u8, body, "# Licenses of bundled dependencies")) |i| {
            body = body[0..i];
        };
        try texts.append(a, .{ .body = body, .main = classify(file) orelse false });
    }
    // The package lists MIT but omits the text, taken from its repository.
    if (texts.items.len == 0 and eq(name, "@lobehub/icons-static-svg")) try texts.append(a, .{ .body = @embedFile("lobehub-icons.txt"), .main = true });
    return texts.items;
}

fn generate(a: std.mem.Allocator, io: std.Io) !S {
    const raw = try cwd.readFileAlloc(io, "web/package-lock.json", a, .unlimited);
    const lock = try std.json.parseFromSliceLeaky(Lock, a, raw, .{ .ignore_unknown_fields = true });
    const entries = lock.packages.map;
    const paths = try a.dupe(S, entries.keys());
    std.mem.sort(S, paths, {}, less);
    var texts: std.StringArrayHashMapUnmanaged(Notice) = .empty;
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeAll("Boardie is free software under the GNU Affero General Public License, version 3 or later:\n" ++
        "https://github.com/ubermuda/boardie\n\n" ++
        "It contains the software below, by others and under their own licenses. The source code\n" ++
        "of each is at the address next to it.\n\n");
    var count: usize = 0;
    var invalid = false;
    for (paths) |path| {
        const name = std.mem.cutPrefix(u8, path, "node_modules/") orelse continue;
        const pkg = entries.get(path).?;
        if (pkg.dev and !eq(name, "vite")) continue;
        count += 1;
        const files = try read(a, io, try std.fmt.allocPrint(a, "web/{s}", .{path}), name);
        if (files.len == 0) {
            std.debug.print("{s} {s} has no license file\n", .{ name, pkg.version });
            invalid = true;
        }
        var kinds: Strings = .empty;
        for (files) |file| {
            const key = try normalize(a, file.body);
            var recognized = false;
            for (known) |license| {
                if (std.ascii.findIgnoreCase(key, license[1]) != null) {
                    try add(a, &kinds, license[0]);
                    recognized = true;
                }
            }
            if (file.main and !recognized) {
                std.debug.print("Unrecognized license for {s} {s}\n", .{ name, pkg.version });
                invalid = true;
            }
            if (key.len == 0) continue;
            const entry = try texts.getOrPut(a, key);
            if (!entry.found_existing) entry.value_ptr.* = .{ .body = std.mem.trim(u8, try std.mem.replaceOwned(u8, a, file.body, "\r\n", "\n"), "\n") };
            try add(a, &entry.value_ptr.owners, name);
        }
        std.mem.sort(S, kinds.items, {}, less);
        try w.print("{s} {s} ({s})\n  https://www.npmjs.com/package/{s}/v/{s}\n", .{ name, pkg.version, try std.mem.join(a, ", ", kinds.items), name, pkg.version });
    }
    if (invalid or count == 0) return error.Licenses;
    for (texts.values()) |notice| {
        try w.print("\n{s}\n{s}\n\n{s}\n", .{ @as([80]u8, @splat('=')), try std.mem.join(a, "\n", notice.owners.items), notice.body });
    }
    std.debug.print("License notices of {d} parts, {d} KB\n", .{ count, out.written().len / 1024 });
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var output: ?S = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (eq(args[i], "-web")) continue;
        if (!eq(args[i], "-o") or i + 1 >= args.len) return error.Usage;
        i += 1;
        output = args[i];
    }
    const body = try generate(a, init.io);
    if (output) |path| {
        if (std.fs.path.dirname(path)) |dir| try cwd.createDirPath(init.io, dir);
        try cwd.writeFile(init.io, .{ .sub_path = path, .data = body });
    }
}
