//! Where attachments are kept: in a folder, or in S3 or a service like it.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const rules = @import("rules.zig");
const m = @import("model.zig");
const s3 = @import("outside").s3;
const R = *rules.Request;
const E = rules.Request.Error;

pub const Item = struct { key: []const u8, changed: Io.Timestamp, size: u64 };

pub const Files = union(enum) {
    folder: Folder,
    s3: S3,

    pub fn init(a: Allocator, gpa: Allocator, io: Io, where: []const u8, env: *const std.process.Environ.Map) !Files {
        if (std.mem.startsWith(u8, where, "s3://")) return .{ .s3 = try .init(a, gpa, where, env) };
        return .{ .folder = try .init(io, where) };
    }

    /// An empty file for what comes in, which put takes over.
    pub fn draft(f: *Files, r: R) E!Draft {
        var b: [8]u8 = undefined;
        r.io.randomSecure(&b) catch return r.internal("no secure random numbers", .{});
        const dir, const name = switch (f.*) {
            .folder => |x| .{ x.dir, try r.print(".new-{x}", .{b}) },
            .s3 => .{ Io.Dir.cwd(), try r.print("/tmp/boardie-{x}", .{b}) },
        };
        const file = dir.createFile(r.io, name, .{ .read = true, .exclusive = true, .permissions = .fromMode(0o600) }) catch |e| return r.internal("making a file: {t}", .{e});
        // One for S3 stays there until it is closed, also when the server stops before that.
        if (f.* == .s3) dir.deleteFile(r.io, name) catch {};
        return .{ .dir = dir, .name = name, .file = file, .kept = f.* == .s3 };
    }

    /// Removes what was coming in when a server stopped.
    pub fn tidy(f: *Files, r: R) E!void {
        if (f.* == .folder) try f.folder.tidy(r);
    }

    pub fn put(f: *Files, r: R, key: []const u8, d: *Draft, kind: []const u8) E!void {
        switch (f.*) {
            .folder => |x| {
                d.file.sync(r.io) catch |e| return r.internal("saving a file: {t}", .{e});
                try x.rename(r, d.name, key);
                d.kept = true;
            },
            .s3 => |*x| _ = try x.send(r, .{ .method = .PUT, .key = key, .kind = kind, .file = d.file }, false),
        }
    }

    pub fn write(f: *Files, r: R, key: []const u8, bytes: []const u8, kind: []const u8) E!void {
        switch (f.*) {
            .folder => {
                var d = try f.draft(r);
                defer d.drop(r.io);
                d.file.writeStreamingAll(r.io, bytes) catch |e| return r.internal("saving a file: {t}", .{e});
                try f.put(r, key, &d, kind);
            },
            .s3 => |*x| _ = try x.send(r, .{ .method = .PUT, .key = key, .kind = kind, .bytes = bytes }, false),
        }
    }

    /// Opens a file, which the caller closes.
    pub fn open(f: *Files, r: R, key: []const u8) E!Io.File {
        return try f.find(r, key) orelse r.internal("{s} isn't there", .{key});
    }

    /// The same, or null when it isn't there.
    pub fn find(f: *Files, r: R, key: []const u8) E!?Io.File {
        switch (f.*) {
            .folder => |x| return x.dir.openFile(r.io, key, .{}) catch |e| if (e == error.FileNotFound) null else r.internal("opening {s}: {t}", .{ key, e }),
            .s3 => |*x| {
                // It is read here first, so what is sent on can start anywhere in it.
                var d = try f.draft(r);
                errdefer d.file.close(r.io);
                d.dir.deleteFile(r.io, d.name) catch {}; // it stays there as long as it is open
                if (try x.send(r, .{ .key = key, .to = d.file }, true) == null) {
                    d.file.close(r.io);
                    return null;
                }
                return d.file;
            },
        }
    }

    /// Moves a file, so that it counts as new in its new place. One that isn't there is no mistake.
    pub fn move(f: *Files, r: R, from: []const u8, to: []const u8) E!void {
        switch (f.*) {
            .folder => |x| {
                const file = x.dir.openFile(r.io, from, .{}) catch |e| return if (e == error.FileNotFound) {} else r.internal("moving {s}: {t}", .{ from, e });
                defer file.close(r.io);
                file.setTimestampsNow(r.io) catch |e| return r.internal("moving {s}: {t}", .{ from, e });
                try x.rename(r, from, to);
            },
            .s3 => |*x| {
                if (try x.send(r, .{ .method = .PUT, .key = to, .copy = from }, true) == null) return;
                try f.delete(r, from);
            },
        }
    }

    pub fn delete(f: *Files, r: R, key: []const u8) E!void {
        switch (f.*) {
            .folder => |x| x.dir.deleteFile(r.io, key) catch |e| if (e != error.FileNotFound) return r.internal("deleting {s}: {t}", .{ key, e }),
            .s3 => |*x| _ = try x.send(r, .{ .method = .DELETE, .key = key }, true),
        }
    }

    /// Everything whose key starts with a prefix, which ends with a slash.
    pub fn list(f: *Files, r: R, prefix: []const u8) E![]const Item {
        return switch (f.*) {
            inline else => |*x| x.list(r, prefix),
        };
    }
};

pub const Draft = struct {
    dir: Io.Dir,
    name: []const u8,
    file: Io.File,
    kept: bool = false,

    pub fn drop(d: *Draft, io: Io) void {
        d.file.close(io);
        if (!d.kept) d.dir.deleteFile(io, d.name) catch {};
    }
};

const Folder = struct {
    dir: Io.Dir,

    fn init(io: Io, where: []const u8) !Folder {
        const private: Io.File.Permissions = .fromMode(0o700);
        const dir = Io.Dir.cwd().createDirPathOpen(io, where, .{ .permissions = private, .open_options = .{ .iterate = true } }) catch |e| {
            std.log.err("opening the folder for attachments: {t}", .{e});
            return error.Closed;
        };
        // Better to find out now than at the first upload.
        const check = dir.createFile(io, ".check", .{}) catch |e| {
            std.log.err("the folder for attachments can’t be written to: {t}", .{e});
            return error.Closed;
        };
        check.close(io);
        dir.deleteFile(io, ".check") catch {};
        return .{ .dir = dir };
    }

    fn rename(f: Folder, r: R, from: []const u8, to: []const u8) E!void {
        _ = f.dir.createDirPathStatus(r.io, std.fs.path.dirname(to).?, .fromMode(0o700)) catch |e| return r.internal("a folder for {s}: {t}", .{ to, e });
        f.dir.rename(from, f.dir, to, r.io) catch |e| return r.internal("moving {s}: {t}", .{ from, e });
    }

    fn tidy(f: *const Folder, r: R) E!void {
        const now = Io.Clock.real.now(r.io);
        var it = f.dir.iterate();
        while (it.next(r.io) catch |e| return r.internal("reading a folder: {t}", .{e})) |x| {
            if (x.kind != .file or !std.mem.startsWith(u8, x.name, ".new-")) continue;
            const about = f.dir.statFile(r.io, x.name, .{}) catch continue;
            // Another server may still be writing it, but never this long without anything new.
            if (now.nanoseconds - about.mtime.nanoseconds > std.time.ns_per_hour) f.dir.deleteFile(r.io, x.name) catch {};
        }
    }

    fn list(f: *const Folder, r: R, prefix: []const u8) E![]const Item {
        var out: std.ArrayList(Item) = .empty;
        var dir = f.dir.openDir(r.io, prefix, .{ .iterate = true }) catch |e| return if (e == error.FileNotFound) &.{} else r.internal("reading a folder: {t}", .{e});
        defer dir.close(r.io);
        var walker = try dir.walk(r.a);
        while (walker.next(r.io) catch |e| return r.internal("reading a folder: {t}", .{e})) |x| {
            if (x.kind != .file or x.basename[0] == '.' or std.mem.endsWith(u8, x.basename, ".attrs")) continue;
            // It can be gone in the meantime.
            const about = dir.statFile(r.io, x.path, .{}) catch continue;
            try out.append(r.a, .{ .key = try std.mem.concat(r.a, u8, &.{ prefix, x.path }), .changed = about.mtime, .size = about.size });
        }
        return out.items;
    }
};

const S3 = struct {
    s: s3.S3,

    fn init(a: Allocator, gpa: Allocator, where: []const u8, env: *const std.process.Environ.Map) !S3 {
        const mark = std.mem.findScalar(u8, where, '?') orelse where.len;
        const bucket = std.mem.trimEnd(u8, where["s3://".len..mark], "/");
        var region = env.get("AWS_REGION") orelse env.get("AWS_DEFAULT_REGION") orelse "us-east-1";
        var endpoint: []const u8 = "";
        var in_path = false;
        var it = std.mem.splitScalar(u8, where[@min(mark + 1, where.len)..], '&');
        while (it.next()) |x| {
            const eq = std.mem.findScalar(u8, x, '=') orelse continue;
            const name, const v = .{ x[0..eq], std.Uri.percentDecodeInPlace(try a.dupe(u8, x[eq + 1 ..])) };
            if (eql(u8, name, "region")) region = v else if (eql(u8, name, "endpoint")) endpoint = v else if (eql(u8, name, "use_path_style")) in_path = eql(u8, v, "true") else {
                std.log.err("BOARDIE_FILES has a setting that isn’t known: {s}", .{name});
                return error.Closed;
            }
        }
        const id, const secret = .{ env.get("AWS_ACCESS_KEY_ID") orelse "", env.get("AWS_SECRET_ACCESS_KEY") orelse "" };
        if (bucket.len == 0 or id.len == 0 or secret.len == 0) {
            std.log.err("files on S3 need a bucket in BOARDIE_FILES, AWS_ACCESS_KEY_ID, and AWS_SECRET_ACCESS_KEY", .{});
            return error.Closed;
        }
        if (endpoint.len == 0) endpoint = try std.fmt.allocPrint(a, "https://s3.{s}.amazonaws.com", .{region});
        endpoint = std.mem.trimEnd(u8, endpoint, "/");
        const at = 3 + (std.mem.find(u8, endpoint, "://") orelse {
            std.log.err("the endpoint in BOARDIE_FILES must be a full address", .{});
            return error.Closed;
        });
        const host = if (in_path) endpoint[at..] else try std.fmt.allocPrint(a, "{s}.{s}", .{ bucket, endpoint[at..] });
        return .{ .s = .{
            .gpa = gpa,
            .base = try std.mem.concat(a, u8, &.{ endpoint[0..at], host }),
            .host = host,
            .path = if (in_path) try std.fmt.allocPrint(a, "/{s}", .{bucket}) else "",
            .region = region,
            .id = id,
            .secret = secret,
            .token = env.get("AWS_SESSION_TOKEN") orelse "",
        } };
    }

    /// Returns nothing when there is no such file, and that may be.
    fn send(x: *S3, r: R, ask: s3.Ask, may_miss: bool) E!?[]const u8 {
        const answer = x.s.send(r.io, r.a, ask) catch |e| return switch (e) {
            error.Busy => r.busy(),
            error.OutOfMemory => error.OutOfMemory,
            else => r.internal("asking S3: {t}", .{e}),
        };
        if (answer.status / 100 == 2) return answer.body;
        if (answer.status == 404 and may_miss) return null;
        return r.internal("S3 answered {d}: {s}", .{ answer.status, answer.body[0..@min(answer.body.len, 500)] });
    }

    fn list(x: *S3, r: R, prefix: []const u8) E![]const Item {
        const no_list = "S3 gave a list that isn't one";
        var out: std.ArrayList(Item) = .empty;
        var next: []const u8 = "";
        while (true) {
            const xml = (try x.send(r, .{ .query = try s3.listing(r.a, prefix, next) }, false)).?;
            const page = s3.read(r.a, xml) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else r.internal(no_list, .{});
            for (page.items) |f| {
                const changed = m.Time.parse(f.changed) orelse return r.internal(no_list, .{});
                try out.append(r.a, .{ .key = f.key, .changed = .{ .nanoseconds = @as(i96, changed.us) * 1000 }, .size = f.size });
            }
            if (page.next.len == 0) return out.items;
            next = page.next;
        }
    }
};

test "what a server left behind when it stopped" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = io, .a = arena.allocator() };
    var f: Files = .{ .folder = .{ .dir = tmp.dir } };
    // Reading the folder has to start from its beginning each time.
    try f.tidy(&r);
    for ([_][]const u8{ ".new-old", ".new-now", "other" }) |name| {
        const x = try tmp.dir.createFile(io, name, .{});
        defer x.close(io);
        if (name.len != 8 or name[5] != 'n') try x.setTimestamps(io, .{ .modify_timestamp = .{ .new = .fromNanoseconds(0) } });
    }
    try f.tidy(&r);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, ".new-old", .{}));
    for ([_][]const u8{ ".new-now", "other" }) |name| _ = try tmp.dir.statFile(io, name, .{});
}
