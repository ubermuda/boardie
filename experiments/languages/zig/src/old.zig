//! Linux before 4.11, which some storage boxes at home still have. The standard library asks about files
//! with a call that came later, and has nothing else.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;

const About = extern struct { size: c_ulonglong, inode: c_ulonglong, links: c_ulonglong, changed: c_longlong, changed_ns: c_longlong, mode: c_uint };
extern fn boardie_stat(folder: c_int, path: [*:0]const u8, flags: c_int, to: *About) c_int;

/// The same, except where this Linux is too old for it.
pub fn fit(io: Io, room: *Io.VTable) Io {
    var x: linux.Statx = undefined;
    switch (linux.errno(linux.statx(linux.AT.FDCWD, "/", 0, .{ .TYPE = true }, &x))) {
        .NOSYS, .PERM => {}, // some containers don't allow what they don't know
        else => return io,
    }
    room.* = io.vtable.*;
    room.dirCreateDirPath = createPath;
    room.dirCreateDirPathOpen = openPath;
    room.dirStat = dirStat;
    room.dirStatFile = dirStatFile;
    room.fileStat = fileStat;
    room.fileLength = fileLength;
    return .{ .userdata = io.userdata, .vtable = room };
}

fn ask(folder: std.posix.fd_t, path: [*:0]const u8, flags: u32) error{ AccessDenied, FileNotFound, SystemResources, Unexpected }!Io.File.Stat {
    var a: About = undefined;
    while (boardie_stat(folder, path, @intCast(flags), &a) != 0) switch (std.c.errno(-1)) {
        .INTR => {},
        .ACCES => return error.AccessDenied,
        .NOENT, .NOTDIR => return error.FileNotFound,
        .NOMEM => return error.SystemResources,
        else => return error.Unexpected,
    };
    const changed: Io.Timestamp = .{ .nanoseconds = @as(i96, a.changed) * std.time.ns_per_s + a.changed_ns };
    return .{
        .inode = a.inode,
        .nlink = @intCast(a.links),
        .size = a.size,
        .permissions = .fromMode(@intCast(a.mode)),
        .kind = Io.Threaded.statxKind(@truncate(a.mode)),
        .atime = null,
        .mtime = changed,
        .ctime = changed,
        .block_size = 4096,
    };
}

/// The library asks what is there when a folder exists already, also with that call.
fn createPath(userdata: ?*anyopaque, dir: Io.Dir, path: []const u8, permissions: Io.Dir.Permissions) Io.Dir.CreateDirPathError!Io.Dir.CreatePathStatus {
    const threads: *Io.Threaded = @ptrCast(@alignCast(userdata));
    const io = threads.io();
    var status: Io.Dir.CreatePathStatus = .existed;
    var it = Io.Dir.path.componentIterator(path);
    while (it.next()) |x| {
        if (dir.createDir(io, x.path, permissions)) |_| {
            status = .created;
        } else |e| {
            if (e != error.PathAlreadyExists) return e;
            if ((dirStatFile(null, dir, x.path, .{}) catch return error.Unexpected).kind != .directory) return error.NotDir;
        }
    }
    return status;
}

fn openPath(userdata: ?*anyopaque, dir: Io.Dir, path: []const u8, permissions: Io.Dir.Permissions, options: Io.Dir.OpenOptions) Io.Dir.CreateDirPathOpenError!Io.Dir {
    const threads: *Io.Threaded = @ptrCast(@alignCast(userdata));
    return dir.openDir(threads.io(), path, options) catch |e| {
        if (e != error.FileNotFound) return e;
        _ = try createPath(userdata, dir, path, permissions);
        return dir.openDir(threads.io(), path, options);
    };
}

fn dirStat(_: ?*anyopaque, dir: Io.Dir) Io.Dir.StatError!Io.Dir.Stat {
    return ask(dir.handle, "", linux.AT.EMPTY_PATH) catch |e| if (e == error.FileNotFound) error.Unexpected else @errorCast(e);
}

fn dirStatFile(_: ?*anyopaque, dir: Io.Dir, path: []const u8, options: Io.Dir.StatFileOptions) Io.Dir.StatFileError!Io.File.Stat {
    var b: [std.posix.PATH_MAX]u8 = undefined;
    if (path.len >= b.len) return error.NameTooLong;
    @memcpy(b[0..path.len], path);
    b[path.len] = 0;
    return ask(dir.handle, b[0..path.len :0], if (options.follow_symlinks) 0 else linux.AT.SYMLINK_NOFOLLOW);
}

fn fileStat(_: ?*anyopaque, file: Io.File) Io.File.StatError!Io.File.Stat {
    return ask(file.handle, "", linux.AT.EMPTY_PATH) catch |e| if (e == error.FileNotFound) error.Unexpected else @errorCast(e);
}

fn fileLength(_: ?*anyopaque, file: Io.File) Io.File.LengthError!u64 {
    const about = ask(file.handle, "", linux.AT.EMPTY_PATH) catch |e| return if (e == error.SystemResources) error.SystemResources else error.Unexpected;
    return about.size;
}

test "asking in the old way" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(t.io, "a", .{ .read = true });
    defer file.close(t.io);
    try file.writeStreamingAll(t.io, "123");
    const new = try tmp.dir.statFile(t.io, "a", .{});
    const old = try dirStatFile(null, tmp.dir, "a", .{});
    try t.expectEqual(3, try fileLength(null, file));
    try t.expectEqual(new.size, old.size);
    try t.expectEqual(new.mtime, old.mtime);
    try t.expectEqual(.file, old.kind);
    try t.expectEqual(.directory, (try dirStat(null, tmp.dir)).kind);
    try t.expectError(error.FileNotFound, dirStatFile(null, tmp.dir, "b", .{}));
    var room: Io.VTable = t.io.vtable.*;
    room.dirCreateDirPath = createPath;
    const io: Io = .{ .userdata = t.io.userdata, .vtable = &room };
    try t.expectEqual(.created, try tmp.dir.createDirPathStatus(io, "c/d/e", .default_dir));
    try t.expectEqual(.existed, try tmp.dir.createDirPathStatus(io, "c/d", .default_dir));
    try t.expectError(error.NotDir, tmp.dir.createDirPathStatus(io, "a", .default_dir));
}
