//! Where attachments are kept: in a folder, or in S3 or a service like it.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const eql = std.mem.eql;
const rules = @import("rules.zig");
const Body = @import("body.zig").Body;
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
            .s3 => |*x| _ = try x.send(r, .{ .method = .PUT, .key = key, .kind = kind, .file = d.file }),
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
            .s3 => |*x| _ = try x.send(r, .{ .method = .PUT, .key = key, .kind = kind, .bytes = bytes }),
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
                if (try x.send(r, .{ .key = key, .to = d.file, .may_miss = true }) == null) {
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
                if (try x.send(r, .{ .method = .PUT, .key = to, .copy = from, .may_miss = true }) == null) return;
                try f.delete(r, from);
            },
        }
    }

    pub fn delete(f: *Files, r: R, key: []const u8) E!void {
        switch (f.*) {
            .folder => |x| x.dir.deleteFile(r.io, key) catch |e| if (e != error.FileNotFound) return r.internal("deleting {s}: {t}", .{ key, e }),
            .s3 => |*x| _ = try x.send(r, .{ .method = .DELETE, .key = key, .may_miss = true }),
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
    /// How many requests may wait for it at a time.
    const most = 64;

    gpa: Allocator,
    waiting: std.atomic.Value(u32) = .init(0),
    /// Such as https://bucket.s3.us-east-1.amazonaws.com, with the bucket at the end for some services.
    base: []const u8,
    host: []const u8,
    path: []const u8,
    region: []const u8,
    id: []const u8,
    secret: []const u8,
    token: []const u8,

    const Ask = struct {
        method: std.http.Method = .GET,
        key: []const u8 = "",
        /// The names have to be in order.
        query: []const u8 = "",
        kind: []const u8 = "",
        copy: []const u8 = "",
        bytes: []const u8 = "",
        file: ?Io.File = null,
        /// Where the answer goes, when it isn't short.
        to: ?Io.File = null,
        may_miss: bool = false,
    };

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
        return .{
            .gpa = gpa,
            .base = try std.mem.concat(a, u8, &.{ endpoint[0..at], host }),
            .host = host,
            .path = if (in_path) try std.fmt.allocPrint(a, "/{s}", .{bucket}) else "",
            .region = region,
            .id = id,
            .secret = secret,
            .token = env.get("AWS_SESSION_TOKEN") orelse "",
        };
    }

    const Job = struct {
        s: *S3,
        r: R,
        ask: Ask,
        done: Io.Event = .unset,

        fn run(j: *Job) anyerror!struct { u16, []const u8 } {
            defer j.done.set(j.r.io);
            return j.s.exchange(j.r, j.ask);
        }
    };

    /// Asks, and waits a limited time for the whole answer. Returns nothing when there is no such file.
    fn send(s: *S3, r: R, ask: Ask) E!?[]const u8 {
        // Each of them keeps a thread, and S3 may not answer.
        if (s.waiting.fetchAdd(1, .acq_rel) >= most) {
            _ = s.waiting.fetchSub(1, .acq_rel);
            return r.busy();
        }
        defer _ = s.waiting.fetchSub(1, .acq_rel);
        var job: Job = .{ .s = s, .r = r, .ask = ask };
        var future = r.io.concurrent(Job.run, .{&job}) catch return error.OutOfMemory;
        job.done.waitTimeout(r.io, .{ .duration = .{ .raw = .fromSeconds(300), .clock = .awake } }) catch {};
        const status, const body = future.cancel(r.io) catch |e| return r.internal("asking S3: {t}", .{e});
        if (status / 100 == 2) return body;
        if (status == 404 and ask.may_miss) return null;
        return r.internal("S3 answered {d}: {s}", .{ status, body[0..@min(body.len, 500)] });
    }

    fn exchange(s: *S3, r: R, ask: Ask) !struct { u16, []const u8 } {
        const io = r.io;
        // Everything is signed: what is asked, when, and what is sent along.
        var sum: Sha256 = .init(.{});
        var length: u64 = ask.bytes.len;
        sum.update(ask.bytes);
        var room: [32 << 10]u8 = undefined;
        if (ask.file) |f| {
            length = 0;
            while (true) {
                const n = try f.readPositionalAll(io, &room, length);
                sum.update(room[0..n]);
                length += n;
                if (n < room.len) break;
            }
        }
        const content = std.fmt.bytesToHex(sum.finalResult(), .lower);
        const now = Io.Clock.real.now(io).toSeconds();
        const day = std.time.epoch.EpochSeconds{ .secs = @intCast(now) };
        const date = day.getEpochDay().calculateYearDay();
        const month = date.calculateMonthDay();
        const time = day.getDaySeconds();
        const at = try r.print("{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}Z", .{ date.year, month.month.numeric(), @as(u8, month.day_index) + 1, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute() });

        var headers: std.ArrayList(std.http.Header) = .empty; // in the order of their names
        try headers.append(r.a, .{ .name = "x-amz-content-sha256", .value = &content });
        if (ask.copy.len > 0) try headers.append(r.a, .{ .name = "x-amz-copy-source", .value = try r.print("{s}/{s}", .{ if (s.path.len > 0) s.path else try r.print("/{s}", .{s.host[0..std.mem.findScalar(u8, s.host, '.').?]}), ask.copy }) });
        try headers.append(r.a, .{ .name = "x-amz-date", .value = at });
        if (s.token.len > 0) try headers.append(r.a, .{ .name = "x-amz-security-token", .value = s.token });
        var names: std.ArrayList(u8) = .empty;
        try names.appendSlice(r.a, "host");
        var said: std.ArrayList(u8) = .empty;
        const path = try r.print("{s}/{s}", .{ s.path, ask.key });
        try said.print(r.a, "{t}\n{s}\n{s}\nhost:{s}\n", .{ ask.method, path, ask.query, s.host });
        for (headers.items) |h| {
            try names.print(r.a, ";{s}", .{h.name});
            try said.print(r.a, "{s}:{s}\n", .{ h.name, h.value });
        }
        try said.print(r.a, "\n{s}\n{s}", .{ names.items, content });
        const scope = try r.print("{s}/{s}/s3/aws4_request", .{ at[0..8], s.region });
        var hash: [32]u8 = undefined;
        Sha256.hash(said.items, &hash, .{});
        const to_sign = try r.print("AWS4-HMAC-SHA256\n{s}\n{s}\n{x}", .{ at, scope, hash });
        var key: [32]u8 = undefined;
        Hmac.create(&key, at[0..8], try r.print("AWS4{s}", .{s.secret}));
        for ([_][]const u8{ s.region, "s3", "aws4_request", to_sign }) |part| {
            const before = key;
            Hmac.create(&key, part, &before);
        }
        const authorization = try r.print("AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders={s}, Signature={x}", .{ s.id, scope, names.items, key });

        const address = try r.print("{s}{s}{s}{s}", .{ s.base, path, if (ask.query.len > 0) "?" else "", ask.query });
        var client = try @import("fetch.zig").client(s.gpa, io);
        defer client.deinit();
        var request = try client.request(ask.method, try .parse(address), .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .host = .{ .override = s.host },
                .accept_encoding = .omit,
                .user_agent = .{ .override = "Boardie" },
                .authorization = .{ .override = authorization },
                .content_type = if (ask.kind.len > 0) .{ .override = ask.kind } else .omit,
            },
            .extra_headers = headers.items,
        });
        defer request.deinit();
        if (ask.method == .PUT) {
            request.transfer_encoding = .{ .content_length = length };
            var out: [16 << 10]u8 = undefined;
            var body = try request.sendBody(&out);
            if (ask.file) |f| {
                var sent: u64 = 0;
                while (sent < length) {
                    const n = try f.readPositionalAll(io, &room, sent);
                    if (n == 0) return error.EndOfStream;
                    try body.writer.writeAll(room[0..n]);
                    sent += n;
                }
            } else try body.writer.writeAll(ask.bytes);
            try body.end();
            try request.connection.?.flush();
        } else try request.sendBodiless();
        var response = try request.receiveHead(&.{});
        const status = @backingInt(response.head.status);
        var transfer: [4096]u8 = undefined;
        var body: Body = .of(&response, &transfer, std.math.maxInt(u64));
        const answer = &body.reader;
        if (ask.to) |f| if (status == 200) {
            var out: [32 << 10]u8 = undefined;
            var w = f.writer(io, &out);
            _ = try answer.streamRemaining(&w.interface);
            try w.interface.flush();
            return .{ status, "" };
        };
        return .{ status, try answer.allocRemaining(r.a, .limited(4 << 20)) };
    }

    fn list(s: *S3, r: R, prefix: []const u8) E![]const Item {
        var out: std.ArrayList(Item) = .empty;
        var next: []const u8 = "";
        while (true) {
            var query: std.ArrayList(u8) = .empty;
            if (next.len > 0) try query.print(r.a, "continuation-token={s}&", .{try escaped(r.a, next)});
            try query.print(r.a, "list-type=2&prefix={s}", .{try escaped(r.a, prefix)});
            const xml = (try s.send(r, .{ .query = query.items })).?;
            var rest = xml;
            while (within(rest, "Contents")) |x| {
                const key = try std.mem.replaceOwned(u8, r.a, within(x, "Key") orelse return r.internal("S3 gave a list that isn't one", .{}), "&amp;", "&");
                const changed = @import("model.zig").Time.parse(within(x, "LastModified") orelse "") orelse return r.internal("S3 gave a list that isn't one", .{});
                const size = std.fmt.parseInt(u64, within(x, "Size") orelse "", 10) catch return r.internal("S3 gave a list that isn't one", .{});
                try out.append(r.a, .{ .key = key, .changed = .{ .nanoseconds = @as(i96, changed.us) * 1000 }, .size = size });
                rest = rest[@intFromPtr(x.ptr) + x.len - @intFromPtr(rest.ptr) ..];
            }
            if (!eql(u8, within(xml, "IsTruncated") orelse "", "true")) return out.items;
            next = within(xml, "NextContinuationToken") orelse return out.items;
        }
    }

    fn within(xml: []const u8, comptime name: []const u8) ?[]const u8 {
        const from = (std.mem.find(u8, xml, "<" ++ name ++ ">") orelse return null) + name.len + 2;
        return xml[from .. std.mem.findPos(u8, xml, from, "</" ++ name ++ ">") orelse return null];
    }

    fn escaped(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s) |x| if (std.ascii.isAlphanumeric(x) or std.mem.findScalar(u8, "-._~", x) != null) try out.append(a, x) else try out.print(a, "%{X:0>2}", .{x});
        return out.items;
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
