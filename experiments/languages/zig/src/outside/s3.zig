//! Requests to S3, or a service like it. The server signs them, so the process that sends them never gets
//! to know the secret.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const eql = std.mem.eql;
const Body = @import("body").Body;
const apart = @import("apart.zig");
const fetch = @import("fetch.zig");

/// How long one may take, in seconds.
pub const patience = 300;
/// How much of an answer is kept in memory. A list has 1,000 files at most.
const max_answer = 4 << 20;
/// How many requests may wait at a time.
const most = 64;

pub const Item = struct { key: []const u8, changed: []const u8, size: u64 };
pub const Page = struct { items: []const Item, next: []const u8 };

pub const Ask = struct {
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
};

/// A request that only has to be sent.
pub const Signed = struct {
    method: std.http.Method,
    url: []const u8,
    host: []const u8,
    authorization: []const u8,
    kind: []const u8,
    headers: []const std.http.Header,
    length: u64,
};

pub const S3 = struct {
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

    /// Asks, and waits a limited time for the whole answer.
    pub fn send(s: *S3, io: Io, a: Allocator, ask: Ask) anyerror!fetch.Answer {
        // Each of them keeps a thread, and S3 may not answer.
        defer _ = s.waiting.fetchSub(1, .acq_rel);
        if (s.waiting.fetchAdd(1, .acq_rel) >= most) return error.Busy;
        var job: Job = .{ .s = s, .io = io, .a = a, .ask = ask };
        var future = io.concurrent(Job.run, .{&job}) catch return error.OutOfMemory;
        job.done.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(patience), .clock = .awake } }) catch {};
        // Stops it when it is still busy.
        return future.cancel(io);
    }

    const Job = struct {
        s: *S3,
        io: Io,
        a: Allocator,
        ask: Ask,
        done: Io.Event = .unset,

        fn run(j: *Job) anyerror!fetch.Answer {
            defer j.done.set(j.io);
            const signed = try j.s.sign(j.io, j.a, j.ask, Io.Clock.real.now(j.io).toSeconds());
            const more: apart.More = .{ .bytes = j.ask.bytes, .file = j.ask.file, .length = signed.length, .limit = max_answer, .to = j.ask.to };
            if (builtin.is_test) return here(j.s.gpa, j.io, j.a, signed, more);
            return apart.ask(j.s.gpa, j.io, j.a, .{ .file = signed }, more);
        }
    };

    /// Signs all of it: what is asked, when, and what is sent along.
    fn sign(s: *const S3, io: Io, a: Allocator, ask: Ask, now: i64) !Signed {
        const print = std.fmt.allocPrint;
        var sum: Sha256 = .init(.{});
        var length: u64 = ask.bytes.len;
        sum.update(ask.bytes);
        if (ask.file) |f| {
            var room: [32 << 10]u8 = undefined;
            length = 0;
            while (true) {
                const n = try f.readPositionalAll(io, &room, length);
                sum.update(room[0..n]);
                length += n;
                if (n < room.len) break;
            }
        }
        const content = try a.dupe(u8, &std.fmt.bytesToHex(sum.finalResult(), .lower));
        const day = std.time.epoch.EpochSeconds{ .secs = @intCast(now) };
        const date = day.getEpochDay().calculateYearDay();
        const month = date.calculateMonthDay();
        const time = day.getDaySeconds();
        const at = try print(a, "{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}Z", .{ date.year, month.month.numeric(), @as(u8, month.day_index) + 1, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute() });

        var headers: std.ArrayList(std.http.Header) = .empty; // in the order of their names
        try headers.append(a, .{ .name = "x-amz-content-sha256", .value = content });
        if (ask.copy.len > 0) try headers.append(a, .{ .name = "x-amz-copy-source", .value = try print(a, "{s}/{s}", .{ if (s.path.len > 0) s.path else try print(a, "/{s}", .{s.host[0..std.mem.findScalar(u8, s.host, '.').?]}), ask.copy }) });
        try headers.append(a, .{ .name = "x-amz-date", .value = at });
        if (s.token.len > 0) try headers.append(a, .{ .name = "x-amz-security-token", .value = s.token });
        var names: std.ArrayList(u8) = .empty;
        try names.appendSlice(a, "host");
        var said: std.ArrayList(u8) = .empty;
        const path = try print(a, "{s}/{s}", .{ s.path, ask.key });
        try said.print(a, "{t}\n{s}\n{s}\nhost:{s}\n", .{ ask.method, path, ask.query, s.host });
        for (headers.items) |h| {
            try names.print(a, ";{s}", .{h.name});
            try said.print(a, "{s}:{s}\n", .{ h.name, h.value });
        }
        try said.print(a, "\n{s}\n{s}", .{ names.items, content });
        const scope = try print(a, "{s}/{s}/s3/aws4_request", .{ at[0..8], s.region });
        var hash: [32]u8 = undefined;
        Sha256.hash(said.items, &hash, .{});
        const to_sign = try print(a, "AWS4-HMAC-SHA256\n{s}\n{s}\n{x}", .{ at, scope, hash });
        var key: [32]u8 = undefined;
        Hmac.create(&key, at[0..8], try print(a, "AWS4{s}", .{s.secret}));
        for ([_][]const u8{ s.region, "s3", "aws4_request", to_sign }) |part| {
            const before = key;
            Hmac.create(&key, part, &before);
        }
        return .{
            .method = ask.method,
            .url = try print(a, "{s}{s}{s}{s}", .{ s.base, path, if (ask.query.len > 0) "?" else "", ask.query }),
            .host = s.host,
            .authorization = try print(a, "AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders={s}, Signature={x}", .{ s.id, scope, names.items, key }),
            .kind = ask.kind,
            .headers = headers.items,
            .length = length,
        };
    }
};

/// Sends a request in this process. What goes along comes from a reader, and the answer goes to something
/// with head and some.
pub fn direct(gpa: Allocator, io: Io, x: Signed, from: *Io.Reader, to: anytype) !void {
    var client = try fetch.client(gpa, io);
    defer client.deinit();
    var request = try client.request(x.method, try .parse(x.url), .{
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = .{
            .host = .{ .override = x.host },
            .accept_encoding = .omit,
            .user_agent = .{ .override = "Boardie" },
            .authorization = .{ .override = x.authorization },
            .content_type = if (x.kind.len > 0) .{ .override = x.kind } else .omit,
        },
        .extra_headers = x.headers,
    });
    defer request.deinit();
    if (x.method == .PUT) {
        request.transfer_encoding = .{ .content_length = x.length };
        var out: [16 << 10]u8 = undefined;
        var body = try request.sendBody(&out);
        try from.streamExact64(&body.writer, x.length);
        try body.end();
        try request.connection.?.flush();
    } else try request.sendBodiless();
    var response = try request.receiveHead(&.{});
    try to.head(@backingInt(response.head.status));
    var transfer: [4096]u8 = undefined;
    var body: Body = .of(&response, &transfer, std.math.maxInt(u64));
    var room: [32 << 10]u8 = undefined;
    while (true) {
        const n = try body.reader.readSliceShort(&room);
        try to.some(room[0..n]);
        if (n < room.len) return;
    }
}

/// The same as with another process, for tests.
fn here(gpa: Allocator, io: Io, a: Allocator, x: Signed, more: apart.More) !fetch.Answer {
    const Kept = struct {
        io: Io,
        a: Allocator,
        more: apart.More,
        status: u16 = 0,
        all: std.ArrayList(u8) = .empty,
        at: u64 = 0,

        pub fn head(k: *@This(), status: u16) !void {
            k.status = status;
        }

        pub fn some(k: *@This(), bytes: []const u8) !void {
            if (k.more.to) |f| if (k.status == 200) {
                try f.writePositionalAll(k.io, bytes, k.at);
                k.at += bytes.len;
                return;
            };
            if (bytes.len > k.more.limit - k.all.items.len) return error.TooLarge;
            try k.all.appendSlice(k.a, bytes);
        }
    };
    var kept: Kept = .{ .io = io, .a = a, .more = more };
    var room: [4096]u8 = undefined;
    if (more.file) |f| {
        var from = f.reader(io, &room);
        try direct(gpa, io, x, &from.interface, &kept);
    } else {
        var from: Io.Reader = .fixed(more.bytes);
        try direct(gpa, io, x, &from, &kept);
    }
    return .{ .status = kept.status, .body = kept.all.items };
}

/// What to ask for a page of the list of everything whose key starts with a prefix.
pub fn listing(a: Allocator, prefix: []const u8, next: []const u8) Allocator.Error![]const u8 {
    var query: std.ArrayList(u8) = .empty;
    if (next.len > 0) try query.print(a, "continuation-token={s}&", .{try escaped(a, next)});
    try query.print(a, "list-type=2&prefix={s}", .{try escaped(a, prefix)});
    return query.items;
}

/// Reads a page of a list. After the last page, there is no next.
pub fn read(a: Allocator, xml: []const u8) error{ OutOfMemory, NotAList }!Page {
    var out: std.ArrayList(Item) = .empty;
    var rest = xml;
    while (within(rest, "Contents")) |x| {
        try out.append(a, .{
            .key = try std.mem.replaceOwned(u8, a, within(x, "Key") orelse return error.NotAList, "&amp;", "&"),
            .changed = within(x, "LastModified") orelse return error.NotAList,
            .size = std.fmt.parseInt(u64, within(x, "Size") orelse "", 10) catch return error.NotAList,
        });
        rest = rest[@intFromPtr(x.ptr) + x.len - @intFromPtr(rest.ptr) ..];
    }
    const more = eql(u8, within(xml, "IsTruncated") orelse "", "true");
    return .{ .items = out.items, .next = if (more) within(xml, "NextContinuationToken") orelse "" else "" };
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

test "a list" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = "<Contents><Key>a&amp;b</Key><LastModified>2026-12-28T10:00:00.000Z</LastModified><Size>12</Size></Contents>";
    const page = try read(a, "<ListBucketResult><IsTruncated>true</IsTruncated>" ++ one ++ one ++ "<NextContinuationToken>x/y=</NextContinuationToken></ListBucketResult>");
    try t.expectEqualDeep(Page{ .items = &.{ .{ .key = "a&b", .changed = "2026-12-28T10:00:00.000Z", .size = 12 }, .{ .key = "a&b", .changed = "2026-12-28T10:00:00.000Z", .size = 12 } }, .next = "x/y=" }, page);
    try t.expectEqualStrings("continuation-token=x%2Fy%3D&list-type=2&prefix=files%2F", try listing(a, "files/", page.next));
    try t.expectEqualDeep(Page{ .items = &.{}, .next = "" }, try read(a, "<ListBucketResult></ListBucketResult>"));
    for ([_][]const u8{ "<Contents></Contents>", "<Contents><Key>a</Key><LastModified>x</LastModified><Size>-1</Size></Contents>" }) |x| try t.expectError(error.NotAList, read(a, x));
}

test "a signature" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    // From Amazon's own examples: "GET Bucket (List Objects)" in the documentation of Signature Version 4.
    const s: S3 = .{ .gpa = t.allocator, .base = "https://examplebucket.s3.amazonaws.com", .host = "examplebucket.s3.amazonaws.com", .path = "", .region = "us-east-1", .id = "AKIAIOSFODNN7EXAMPLE", .secret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", .token = "" };
    const x = try s.sign(t.io, arena.allocator(), .{ .query = "max-keys=2&prefix=J" }, 1369353600);
    try t.expectEqualStrings("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7", x.authorization);
    try t.expectEqualStrings("https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J", x.url);
}
