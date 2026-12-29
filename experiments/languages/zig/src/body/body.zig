//! Reads what comes with a request, or with the answer of another server. The standard library can do that
//! too, but it adds to the size of a piece before it looks at it, and has no limit for all of them together.
const std = @import("std");
const Io = std.Io;
const Request = std.http.Server.Request;

pub const Body = struct {
    http: *std.http.Reader,
    pieces: bool,
    /// What is left of this piece, or of everything when it doesn't come in pieces.
    left: u64,
    /// How much may still come.
    most: u64,
    /// Whether it only ends when the connection does.
    endless: bool = false,
    started: bool = false,
    over: bool = false,
    too_large: bool = false,
    reader: Io.Reader,

    /// Tells the sender to go on, when they wait for that. The buffer belongs to the reader.
    pub fn init(request: *Request, buffer: []u8, most: u64) !Body {
        const waits = request.head.expect != null;
        try request.writeExpectContinue();
        if (waits) try request.server.out.flush();
        const pieces = request.head.transfer_encoding == .chunked;
        const length = if (pieces) 0 else request.head.content_length orelse 0;
        // Until everything was read, no other request can follow.
        request.server.reader.state = if (!pieces and length == 0) .ready else .closing;
        return .{
            .http = &request.server.reader,
            .pieces = pieces,
            .left = length,
            .most = most,
            .over = !pieces and length == 0,
            .too_large = length > most,
            .reader = .{ .vtable = &.{ .stream = stream }, .buffer = buffer, .seek = 0, .end = 0 },
        };
    }

    /// The same for an answer. The buffer belongs to the reader.
    pub fn of(response: *std.http.Client.Response, buffer: []u8, most: u64) Body {
        const head = &response.head;
        const status = @backingInt(head.status);
        const none = status < 200 or status == 204 or status == 304;
        const pieces = !none and head.transfer_encoding == .chunked;
        const length: u64 = if (none or pieces) 0 else head.content_length orelse 0;
        const endless = !none and !pieces and head.content_length == null;
        const http = &response.request.reader;
        // Whatever is left unread is never looked at.
        http.state = .closing;
        return .{
            .http = http,
            .pieces = pieces,
            .endless = endless,
            .left = if (endless) most else length,
            .most = most,
            .over = !pieces and !endless and length == 0,
            .too_large = length > most,
            .reader = .{ .vtable = &.{ .stream = stream }, .buffer = buffer, .seek = 0, .end = 0 },
        };
    }

    fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        const b: *Body = @alignCast(@fieldParentPtr("reader", r));
        if (b.over) return error.EndOfStream;
        if (b.too_large) return error.ReadFailed;
        if (b.left == 0) {
            if (b.endless) {
                b.too_large = true;
                return error.ReadFailed;
            }
            b.piece() catch return error.ReadFailed;
            if (b.over) return error.EndOfStream;
            if (b.left > b.most) {
                b.too_large = true;
                return error.ReadFailed;
            }
        }
        const n = b.http.in.stream(w, limit.min(.limited64(b.left))) catch |e| {
            if (e != error.EndOfStream) return e;
            if (!b.endless) return error.ReadFailed;
            b.over = true;
            return error.EndOfStream;
        };
        b.left -= n;
        b.most -= n;
        if (b.left == 0 and !b.pieces and !b.endless) b.end();
        return n;
    }

    /// Everything was read, so another request can follow.
    fn end(b: *Body) void {
        b.over = true;
        b.http.state = .ready;
    }

    /// Reads how large the next piece is.
    fn piece(b: *Body) !void {
        const in = b.http.in;
        if (b.started and (try line(in)).len > 0) return error.NotABody;
        b.started = true;
        b.left = try size(try line(in));
        if (b.left > 0) return;
        // Anything can follow the last one, up to an empty line.
        for (0..100) |_| if ((try line(in)).len == 0) return b.end();
        return error.NotABody;
    }

    fn line(in: *Io.Reader) ![]const u8 {
        const all = try in.takeDelimiterInclusive('\n');
        if (!std.mem.endsWith(u8, all, "\r\n")) return error.NotABody;
        return all[0 .. all.len - 2];
    }

    /// The size at the start of a piece.
    pub fn size(text: []const u8) !u64 {
        const digits = std.mem.trimEnd(u8, text[0 .. std.mem.findScalar(u8, text, ';') orelse text.len], " \t");
        if (digits.len == 0 or digits.len > 15) return error.NotABody;
        for (digits) |c| if (!std.ascii.isHex(c)) return error.NotABody;
        return std.fmt.parseInt(u64, digits, 16);
    }
};

test "a body in pieces" {
    const t = std.testing;
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "3\r\nabc\r\n0\r\n\r\n", "abc" },
        .{ "3;x=y\r\nabc\r\n0A\r\n0123456789\r\n0\r\nafter: all\r\n\r\n", "abc0123456789" },
        .{ "0\r\n\r\n", "" },
        .{ "ffffffffffffffff\r\nabc", null },
        .{ "fffffffffffffff\r\nabc", null },
        .{ "15\r\n012345678901234567890\r\n0\r\n\r\n", null }, // more than allowed
        .{ "3\r\nabcd\r\n0\r\n\r\n", null },
        .{ "3\r\nabc\r\n", null },
        .{ "3\nabc\n0\n\n", null },
        .{ "-1\r\nabc", null },
        .{ "+3\r\nabc\r\n0\r\n\r\n", null },
        .{ "1_0\r\n0123456789abcdef\r\n0\r\n\r\n", null },
        .{ "\r\n", null },
        .{ "", null },
    }) |x| {
        var in: Io.Reader = .fixed(x[0]);
        var http: std.http.Reader = .{ .in = &in, .state = .received_head, .interface = undefined, .max_head_len = 100, .side = .request };
        var b: Body = .{ .http = &http, .pieces = true, .left = 0, .most = 20, .reader = .{ .vtable = &.{ .stream = Body.stream }, .buffer = &.{}, .seek = 0, .end = 0 } };
        const got = b.reader.allocRemaining(t.allocator, .unlimited);
        defer if (got) |s| t.allocator.free(s) else |_| {};
        if (x[1]) |right| {
            try t.expectEqualStrings(right, try got);
            try t.expect(http.state == .ready);
        } else try t.expectError(error.ReadFailed, got);
    }
}

test "the body of an answer" {
    const t = std.testing;
    const Head = std.http.Client.Response.Head;
    for ([_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "200 OK", "all of it", "all of it" },
        .{ "200 OK\r\nContent-Length: 3", "abcdef", "abc" },
        .{ "200 OK\r\nContent-Length: 0", "abcdef", "" },
        .{ "200 OK\r\nContent-Length: 9", "abc", null },
        .{ "200 OK\r\nContent-Length: 21", "012345678901234567890", null }, // more than allowed
        .{ "200 OK", "012345678901234567890", null },
        .{ "200 OK\r\nTransfer-Encoding: chunked", "3\r\nabc\r\n0\r\n\r\n", "abc" },
        .{ "200 OK\r\nTransfer-Encoding: chunked", "ffffffffffffffff\r\nabc", null },
        .{ "204 No Content\r\nTransfer-Encoding: chunked", "ffffffffffffffff\r\nabc", "" },
        .{ "304 Not Modified\r\nContent-Length: 3", "abc", "" },
        .{ "103 Early Hints", "abc", "" },
    }) |x| {
        errdefer std.debug.print("{s}\n", .{x[0]});
        const head = try std.fmt.allocPrint(t.allocator, "HTTP/1.1 {s}\r\n\r\n", .{x[0]});
        defer t.allocator.free(head);
        var in: Io.Reader = .fixed(x[1]);
        var request: std.http.Client.Request = undefined;
        request.reader = .{ .in = &in, .state = .received_head, .interface = undefined, .max_head_len = 100, .side = .response };
        var response: std.http.Client.Response = .{ .request = &request, .head = try Head.parse(head) };
        var b: Body = .of(&response, &.{}, 20);
        const got = b.reader.allocRemaining(t.allocator, .unlimited);
        defer if (got) |s| t.allocator.free(s) else |_| {};
        if (x[2]) |right| try t.expectEqualStrings(right, try got) else try t.expectError(error.ReadFailed, got);
    }
}

test {
    _ = @import("fuzz.zig");
}
