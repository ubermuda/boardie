const std = @import("std");
const Io = std.Io;
const Smith = std.testing.Smith;
const odd = @import("odd");
const Body = @import("body.zig").Body;

const most = 300;

/// Reads it all, in steps of different sizes. It is never more than allowed.
fn read(s: *Smith, body: *Body) !void {
    var n: usize = 0;
    while (true) {
        var room: [50]u8 = undefined;
        const to = room[0..s.valueRangeAtMost(u8, 1, room.len)];
        const some = body.reader.readSliceShort(to) catch break;
        n += some;
        if (some < to.len) break;
    }
    try std.testing.expect(n <= most);
}

test "fuzz what comes with a request" {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [2000]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            w.writeAll("POST / HTTP/1.1\r\n") catch unreachable;
            if (s.value(bool)) w.writeAll("Transfer-Encoding: chunked\r\n") catch unreachable else w.print("Content-Length: {d}\r\n", .{odd.number(s, u64)}) catch unreachable;
            w.writeAll("\r\n") catch unreachable;
            odd.pieces(s, &w) catch {};
            var in: Io.Reader = .fixed(w.buffered());
            var out_room: [200]u8 = undefined;
            var out: Io.Writer = .fixed(&out_room);
            var server: std.http.Server = .init(&in, &out);
            var request = server.receiveHead() catch return;
            var buffer: [16]u8 = undefined;
            var body = try Body.init(&request, buffer[0..s.value(u4)], most);
            try read(s, &body);
        }
    }.f, .{});
}

test "fuzz what comes with an answer" {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [2000]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            odd.pieces(s, &w) catch {};
            var in: Io.Reader = .fixed(w.buffered());
            var head_room: [100]u8 = undefined;
            const status = ([_]u16{ 200, 204, 304, 103, 404 })[s.index(5)];
            const head = switch (s.value(enum { pieces, length, neither })) {
                .pieces => std.fmt.bufPrint(&head_room, "HTTP/1.1 {d} X\r\nTransfer-Encoding: chunked\r\n\r\n", .{status}),
                .length => std.fmt.bufPrint(&head_room, "HTTP/1.1 {d} X\r\nContent-Length: {d}\r\n\r\n", .{ status, odd.number(s, u64) }),
                .neither => std.fmt.bufPrint(&head_room, "HTTP/1.1 {d} X\r\n\r\n", .{status}),
            } catch unreachable;
            var request: std.http.Client.Request = undefined;
            request.reader = .{ .in = &in, .state = .received_head, .interface = undefined, .max_head_len = 100, .side = .response };
            var response: std.http.Client.Response = .{ .request = &request, .head = try .parse(head) };
            var buffer: [16]u8 = undefined;
            var body: Body = .of(&response, buffer[0..s.value(u4)], most);
            try read(s, &body);
        }
    }.f, .{});
}
