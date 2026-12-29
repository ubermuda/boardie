const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Smith = std.testing.Smith;
const odd = @import("odd");
const apart = @import("apart.zig");
const fetch = @import("fetch.zig");
const page = @import("page.zig");
const s3 = @import("s3.zig");
const smtp = @import("smtp.zig");
const titles = @import("titles.zig");

/// Runs a test with memory that is gone after it.
fn fuzz(comptime one: fn (Allocator, *Smith) anyerror!void) !void {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            return one(arena.allocator(), s);
        }
    }.f, .{});
}

const html = [_][]const u8{ "<title>", "</title>", "<title/>", "<meta ", "charset=", "http-equiv=\"content-type\" ", "content=\"text/html; charset=", "<!--", "-->", "--!>", "<!", "<?", "<script>", "</script>", "<body>", "<svg>", "<textarea>", "<noscript>", "&#x", "&#128;", "&#1114112;", "&amp", "&notit;", "&", ";", "utf-8", "utf-16", "gbk", "shift_jis", "windows-1252", "euc-kr", "iso-2022-jp", "\"", "'", ">", "<", "/", "=", "\xfe\xff", "\xef\xbb\xbf", "\x81", "\xc2" };

const entities = [_][]const u8{ "&", "&#", "&#x", "&amp", "&notit", "&#128", "1114112", "99999", "ffff", ";", "=", " ", "a", "\xc2", "é" };

/// An answer over HTTP, from its first line on.
fn answer(a: Allocator, s: *Smith) ![]const u8 {
    const room = try a.alloc(u8, 4000);
    var w: Io.Writer = .fixed(room);
    write(s, &w) catch {};
    return w.buffered();
}

fn write(s: *Smith, w: *Io.Writer) !void {
    var b: [600]u8 = undefined;
    if (s.boolWeighted(15, 1)) return w.writeAll(odd.mix(s, &b, &.{ "HTTP/1.1 200 OK\r\n", "HTTP/1.0 ", "999", "\r\n", "\r\n\r\n", ":", " " }));
    try w.print("HTTP/1.1 {d} X\r\n", .{([_]u16{ 200, 204, 301, 304, 404, 103 })[s.index(6)]});
    while (!s.eosWeightedSimple(3, 1)) try w.writeAll(([_][]const u8{ "Content-Type: text/html\r\n", "Content-Type: text/html; charset=gbk\r\n", "Content-Encoding: gzip\r\n", "Content-Encoding: zstd\r\n", "Location: /a\r\n", "Location: \r\n", "Transfer-Encoding: chunked\r\n", "Cache-Control: max-age=1\r\n", "X:\r\n", "Connection: close\r\n" })[s.index(10)]);
    if (s.value(bool)) try w.print("Content-Length: {d}\r\n", .{odd.number(s, u64)});
    try w.writeAll("\r\n");
    if (s.value(bool)) try w.writeAll("\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03");
    if (s.value(bool)) try odd.pieces(s, w) else try w.writeAll(odd.mix(s, &b, &html));
}

fn response(a: Allocator, bytes: []const u8) !*std.http.Client.Response {
    const in = try a.create(Io.Reader);
    in.* = .fixed(bytes);
    const request = try a.create(std.http.Client.Request);
    request.reader = .{ .in = in, .state = .ready, .interface = undefined, .max_head_len = 2000, .side = .response };
    const r = try a.create(std.http.Client.Response);
    r.* = .{ .request = request, .head = try .parse(try request.reader.receiveHead()) };
    return r;
}

test "fuzz answers" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            const r = response(a, try answer(a, s)) catch return;
            const got = fetch.read(a, r, 200) catch |e| return if (e == error.OutOfMemory) e;
            try std.testing.expect(got.body.len <= 200);
        }
    }.f);
}

test "fuzz titles in answers" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            const r = response(a, try answer(a, s)) catch return;
            _ = titles.Job.read(a, r) catch |e| return if (e == error.OutOfMemory) e;
        }
    }.f);
}

test "fuzz pages" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            var rooms: [2][2000]u8 = undefined;
            const kind = odd.mix(s, rooms[1][0..80], &.{ "text/html", ";", "charset=", "gbk", "\"", "\\", "windows-1252", "euc-jp", " " });
            // What ends right where the title does needs its own way there.
            const x = if (s.value(bool)) odd.mix(s, &rooms[0], &html) else try std.mem.concat(a, u8, &.{ "<title>", odd.mix(s, rooms[0][0..200], &entities), "</title>" });
            var in: Io.Reader = .fixed(x);
            _ = try page.title(a, &in, kind);
            _ = try page.mediaType(a, kind);
        }
    }.f);
}

test "fuzz lists of S3" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            var room: [2000]u8 = undefined;
            const xml = odd.mix(s, &room, &.{ "<Contents>", "</Contents>", "<Key>", "</Key>", "<LastModified>", "</LastModified>", "<Size>", "</Size>", "1", "&amp;", "<IsTruncated>true</IsTruncated>", "<NextContinuationToken>", "</NextContinuationToken>", "<Contents><Key>a</Key><LastModified>b</LastModified><Size>1</Size></Contents>" });
            const got = s3.read(a, xml) catch |e| return if (e == error.OutOfMemory) e;
            // Each of them is there, and none is counted twice.
            try std.testing.expect(got.items.len <= std.mem.count(u8, xml, "<Contents>"));
            _ = try s3.listing(a, "x/", got.next);
        }
    }.f);
}

test "fuzz mail servers" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            var room: [2000]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            // Mostly what is hoped for, so that it gets further.
            for ([_][]const u8{ "220 hi\r\n", "250-a\r\n250-AUTH PLAIN LOGIN\r\n250 b\r\n", "235 ok\r\n", "250 ok\r\n", "250 ok\r\n", "354 go\r\n", "250 ok\r\n" }) |x| {
                var b: [200]u8 = undefined;
                w.writeAll(if (s.boolWeighted(7, 1)) odd.mix(s, &b, &.{ "250", "-", " ", "\r\n", "\n", "AUTH", "=", "LOGIN", "334 x\r\n", "250-\r\n", "+20 ", "2_0 ", "STARTTLS" }) else x) catch break;
            }
            var in: Io.Reader = .fixed(w.buffered());
            var pass: [100]u8 = undefined;
            var out: Io.Writer.Discarding = .init(&pass);
            var said: []const u8 = "";
            // It counts as safe, because encryption would need a server that can do it.
            var talk: smtp.Session = .{ .a = a, .in = &in, .out = &out.writer, .said = &said, .safe = true };
            const text = "Subject: x\r\n\r\nHi\r\n";
            var from: Io.Reader = .fixed(text);
            talk.deliver(std.testing.io, .{ .server = .{ .host = "a", .port = 25, .username = if (s.value(bool)) "sam" else "", .password = "b" }, .host = "h", .from = "a@b", .to = "c@d", .length = text.len, .seconds = 1 }, &from) catch |e| return if (e == error.OutOfMemory) e;
        }
    }.f);
}

test "fuzz the other process" {
    try fuzz(struct {
        fn f(a: Allocator, s: *Smith) !void {
            const room = try a.alloc(u8, 4000);
            var w: Io.Writer = .fixed(room);
            const to: apart.Sender = .{ .w = &w };
            var b: [300]u8 = undefined;
            if (s.boolWeighted(3, 1)) {
                w.print("{s}\n", .{odd.mix(s, &b, &.{ "{", "}", "\"problem\":", "\"said\":", "\"answer\":", "\"status\":", "200", "\"body\":", "\"\"", ",", "[", "]", "\"TooLarge\"", "null", "70000" })}) catch {};
            } else to.head(s.value(u16)) catch {};
            while (!s.eosWeightedSimple(7, 1)) {
                if (s.boolWeighted(3, 1)) w.writeInt(u32, odd.number(s, u32), .little) catch break;
                to.some(b[0..s.slice(&b)]) catch break;
            }
            if (s.value(bool)) w.writeInt(u32, 0, .little) catch {};
            // As large as that of the server.
            const buffer = try a.alloc(u8, 32 << 10);
            var calls = [_]std.testing.Reader.Call{.{ .buffer = w.buffered() }};
            var in: std.testing.Reader = .init(buffer, &calls);
            const got = apart.receive(std.testing.io, a, &in.interface, .{ .limit = 200 }) catch |e| return if (e == error.OutOfMemory) e;
            try std.testing.expect(got.body.len <= 200);
        }
    }.f);
}
