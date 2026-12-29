const std = @import("std");
const Io = std.Io;
const Smith = std.testing.Smith;
const t = std.testing;
const odd = @import("odd");
const Body = @import("body").Body;
const network = @import("address").network;
const request = @import("request.zig");
const Headers = request.Headers;

const names = [_][]const u8{ "Host: x\r\n", "host:[::1]:80\r\n", "Cookie: a=b; c=\r\n", "Cookie:", "Authorization: Bearer \t x\r\n", "Origin: http://x\r\n", "Origin: ://", "X-Forwarded-For: ", "Transfer-Encoding: chunked\r\n", "Content-Length: 3\r\n", "Content-Length:", "Expect: 100-continue\r\n", "\r\n", ":", " ", ";", "=", ",", "\t", "\n" };

/// The lines before what is sent along.
fn head(s: *Smith, room: []u8) []const u8 {
    var w: Io.Writer = .fixed(room);
    w.writeAll(if (s.boolWeighted(1, 3)) "POST / HTTP/1.1\r\n" else "GET /a?b HTTP/1.0\r\n") catch unreachable;
    if (s.boolWeighted(1, 3)) w.writeAll("Host: x\r\n") catch unreachable;
    if (s.boolWeighted(3, 1)) w.print("Content-Length: {d}\r\n", .{odd.number(s, u64)}) catch unreachable;
    var some: [400]u8 = undefined;
    w.writeAll(odd.mix(s, &some, &names)) catch unreachable;
    w.writeAll("\r\n\r\n") catch unreachable;
    return w.buffered();
}

test "fuzz headers" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var room: [600]u8 = undefined;
            const all = head(s, &room);
            const h: Headers = try .read(arena.allocator(), all);
            // No line gets lost, and nothing is there that wasn't sent.
            var host: std.ArrayList(u8) = .empty;
            var lines = std.mem.splitSequence(u8, all, "\r\n");
            _ = lines.first();
            while (lines.next()) |line| if (Headers.of(line, "host")) |x| {
                if (host.items.len > 0) try host.append(arena.allocator(), ',');
                try host.appendSlice(arena.allocator(), x);
            };
            try t.expectEqualStrings(host.items, h.host);
            _ = h.cookieNamed("a");
            _ = h.bearer();
            _ = h.foreign("POST");
            _ = h.visit(network.Address.parse("::1") orelse unreachable);
            _ = try h.copy(arena.allocator());
            // What is clear to us is as clear to the standard library.
            if (!request.clear(all)) return;
            const end = std.mem.find(u8, all, "\r\n\r\n").? + 4;
            const x = std.http.Server.Request.Head.parse(all[0..end]) catch return;
            if (x.transfer_encoding == .chunked) try t.expectEqual(null, x.content_length);
        }
    }.f, .{});
}

test "fuzz queries" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var room: [100]u8 = undefined;
            var q: request.Query = .{ .text = odd.mix(s, &room, &.{ "a", "&", "=", "+", "%", "%4", "%41", "%zz", "%00", "%FF" }) };
            const size = q.text.len;
            _ = try q.get(arena.allocator(), "a");
            var n: usize = 0;
            while (try q.next(arena.allocator())) |x| n += x[0].len + x[1].len;
            try t.expect(n <= size);
        }
    }.f, .{});
}

test "fuzz the end of a request" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [3000]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            var lines: [600]u8 = undefined;
            const before = if (s.boolWeighted(1, 3)) "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" else head(s, &lines);
            w.writeAll(before) catch unreachable;
            odd.pieces(s, &w) catch {};
            const all = w.buffered();

            var once: request.Scan = .{};
            const found = once.look(all);
            // It finds the same when it comes bit by bit.
            var slow: request.Scan = .{};
            var n: usize = 0;
            const early = while (n < all.len) {
                n = @min(all.len, n + s.valueRangeAtMost(u16, 1, 200));
                const x = slow.look(all[0..n]);
                if (x != .more) break x;
            } else .more;
            try t.expectEqual(found, early);

            // Whoever gets a request that is complete never has to wait for more of it.
            if (found != .ready or !request.clear(before)) return;
            var buffer: [4096]u8 = undefined;
            var in: odd.Slow = .init(s, all, &buffer);
            var out_room: [100]u8 = undefined;
            var out: Io.Writer = .fixed(&out_room);
            var server: std.http.Server = .init(&in.reader, &out);
            var got = server.receiveHead() catch return;
            var body = Body.init(&got, &.{}, request.max_small) catch return;
            _ = body.reader.discardRemaining() catch {};
            try t.expect(!in.hungry);
        }
    }.f, .{});
}

const File = struct {
    a: std.mem.Allocator,
    to: Io.Writer.Allocating,
    starts: usize = 0,

    pub const Error = error{};

    pub fn start(x: *File) Error!*Io.Writer {
        x.starts += 1;
        return &x.to.writer;
    }
};

test "fuzz forms" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var room: [2000]u8 = undefined;
            const file = odd.mix(s, room[0..700], &.{ "\r\n--", "\r\n--x", "\r\n--xy-", "\r\n", "--", "\r", "\n", "a" });
            const id = odd.mix(s, room[700..900], &.{ "\r\n", "a", "-" });
            const good = std.mem.find(u8, file, "\r\n--xyz") == null and std.mem.find(u8, id, "\r\n--xyz") == null;
            var all: std.Io.Writer = .fixed(room[900..]);
            all.print("--xyz\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n{s}\r\n--xyz\r\ncontent-disposition: form-data; name=file; filename=\"a.b\"\r\nA: b\r\n\r\n{s}\r\n--xyz--\r\n", .{ id, file }) catch return;
            var buffer: [300]u8 = undefined;
            var in: odd.Slow = .init(s, all.buffered(), &buffer);
            var to: File = .{ .a = arena.allocator(), .to = .init(arena.allocator()) };
            const most = s.valueRangeAtMost(u16, 0, 800);
            const x = request.form.read(arena.allocator(), &in.reader, "multipart/form-data; boundary=xyz", &to, most) catch |e| {
                if (good) try t.expect(e == error.TooLarge and file.len > most);
                return;
            };
            try t.expect(to.to.written().len <= most);
            if (!good) return;
            try t.expectEqualStrings(file, to.to.written());
            try t.expectEqualStrings(id[0..@min(id.len, 100)], x.id);
            try t.expectEqualStrings("a.b", x.name);
        }
    }.f, .{});
}

test "fuzz broken forms" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            const words = [_][]const u8{ "--x\r\n", "\r\n--x\r\n", "\r\n--x--", "\r\n\r\n", "Content-Disposition:", "; name=", "file", "id", "; filename=", "\"", "\\", "a", ";", "=", " ", ":", "\n", "multipart/form-data; boundary=x", "boundary" };
            var kind: [100]u8 = undefined;
            var room: [1500]u8 = undefined;
            var buffer: [200]u8 = undefined;
            const called = if (s.boolWeighted(1, 7)) "a; boundary=x" else odd.mix(s, &kind, &words);
            const all = if (s.boolWeighted(1, 7)) std.mem.concat(arena.allocator(), u8, &.{ "--x\r\nContent-Disposition: a; name=file; filename=", odd.mix(s, &room, &words) }) catch unreachable else odd.mix(s, &room, &words);
            var in: odd.Slow = .init(s, all, &buffer);
            var to: File = .{ .a = arena.allocator(), .to = .init(arena.allocator()) };
            _ = request.form.read(arena.allocator(), &in.reader, called, &to, 200) catch return;
            try t.expectEqual(1, to.starts);
        }
    }.f, .{});
}
