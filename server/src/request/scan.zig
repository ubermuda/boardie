//! Finds where a request ends, before anything else looks at it.
const std = @import("std");
const Body = @import("body").Body;
const Headers = @import("head.zig").Headers;

/// What the lines before a request take at most.
pub const max_head = 16 << 10;
/// A request with more than this doesn't wait here until it is complete. It is all that somebody unknown
/// may send, so only those who are known can keep a thread waiting.
pub const max_small = 64 << 10;
/// Somebody could send a small request in a great many pieces.
const max_pieces = 4 * max_small;

/// Finds out whether a request is complete. It goes on where it stopped, because somebody could send
/// one byte at a time. What is wrong with a request is for whoever answers it.
pub const Scan = struct {
    pub const Found = enum {
        more,
        /// Complete, or too large to wait for here, or wrong.
        ready,
        /// Not worth an answer.
        bad,
    };

    at: usize = 0,
    /// How long the lines before the body are, once they are complete.
    head: usize = 0,
    body: union(enum) { wrong, sized: u64, pieces } = .wrong,
    /// Whether the sender waits until they are told to go on.
    asks: bool = false,
    pieces: usize = 0,

    pub fn look(s: *Scan, got: []const u8) Found {
        if (s.head == 0) {
            const end = std.mem.findPos(u8, got, s.at, "\r\n\r\n") orelse {
                s.at = got.len -| 3;
                return if (got.len >= max_head) .bad else .more;
            };
            s.head = end + 4;
            s.at = s.head;
            if (s.head > max_head) return .bad;
            s.read(got[0..s.head]);
        }
        switch (s.body) {
            .wrong => return .ready,
            .sized => |n| return if (n > max_small or got.len - s.head >= n) .ready else .more,
            .pieces => {},
        }
        while (true) {
            if (got.len > max_pieces) return .bad;
            if (got.len <= s.at) return .more;
            const line = std.mem.findPos(u8, got, s.at, "\r\n") orelse return if (got.len - s.at > 4096) .ready else .more;
            const n = Body.size(got[s.at..line]) catch return .ready;
            if (n == 0) {
                if (std.mem.findPos(u8, got, line, "\r\n\r\n") != null) return .ready;
                return if (got.len - line > 4096) .ready else .more;
            }
            if (n > max_small) return .ready;
            s.pieces += @intCast(n);
            if (s.pieces > max_small) return .ready;
            s.at = line + 2 + @as(usize, @intCast(n)) + 2;
        }
    }

    fn read(s: *Scan, head: []const u8) void {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        _ = lines.first();
        s.body = .{ .sized = 0 };
        var said = false;
        while (lines.next()) |line| {
            if (Headers.of(line, "content-length")) |x| {
                s.body = if (said) .wrong else if (std.fmt.parseInt(u64, x, 10)) |n| .{ .sized = n } else |_| .wrong;
                said = true;
            } else if (Headers.of(line, "transfer-encoding") != null) {
                s.body = if (said) .wrong else .pieces;
                said = true;
            } else if (Headers.of(line, "expect") != null) s.asks = true;
            if (s.body == .wrong) return;
        }
    }
};

test Scan {
    const t = std.testing;
    const post = "POST / HTTP/1.1\r\nHost: x\r\n";
    const chunked = post ++ "Transfer-Encoding: chunked\r\n\r\n";
    const large: [max_small + 1]u8 = @splat('a');
    for ([_]struct { []const u8, Scan.Found }{
        .{ "", .more },
        .{ "GET / HTTP/1.1\r\n\r", .more },
        .{ "GET / HTTP/1.1\r\n\r\n", .ready },
        .{ post ++ "Content-Length: 3\r\n\r\nab", .more },
        .{ post ++ "Content-Length: 3\r\n\r\nabc", .ready },
        .{ post ++ "Content-Length: 65537\r\n\r\n", .ready }, // not waited for here
        .{ post ++ "Content-Length: 99999999999999999999999\r\n\r\n", .ready }, // wrong
        .{ post ++ "Content-Length: 3\r\nContent-Length: 3\r\n\r\n", .ready },
        .{ chunked, .more },
        .{ chunked ++ "3\r\nabc\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\n\r\n", .ready },
        .{ chunked ++ "3\r\nabc\r\n0\r\nafter: all\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\nafter: all\r\n\r\n", .ready },
        .{ chunked ++ "ffffffffffffffff\r\n", .ready },
        .{ chunked ++ "x", .more },
        .{ chunked ++ "x\r\n", .ready },
        .{ chunked ++ "10001\r\n", .ready },
        .{ "GET / HTTP/1.1\r\na: " ++ large, .bad },
        .{ chunked ++ large, .ready },
    }) |x| {
        // At once, and byte for byte.
        var s: Scan = .{};
        try t.expectEqual(x[1], s.look(x[0]));
        var slow: Scan = .{};
        for (0..x[0].len) |i| if (slow.look(x[0][0..i]) != .more) break;
        try t.expectEqual(x[1], slow.look(x[0]));
    }
}
