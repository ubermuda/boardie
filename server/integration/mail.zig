//! Loopback SMTP server. Only the listener writes the queue. Publish each
//! message before acknowledging DATA so a synchronous sender can be tested.
const std = @import("std");
const h = @import("h.zig");
const S = h.S;
const c = h.c;

pub const Box = struct {
    fd: c_int,
    port: u16,
    thread: std.Thread = undefined,
    messages: [256]S = undefined,
    sent: std.atomic.Value(usize) = .init(0),
    read: usize = 0,

    pub fn start() !*Box {
        const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = c.close(fd);
        var addr = std.mem.zeroes(c.struct_sockaddr_in);
        addr.sin_family = c.AF_INET;
        addr.sin_addr.s_addr = c.htonl(0x7f000001);
        var size: c.socklen_t = @sizeOf(@TypeOf(addr));
        if (c.bind(fd, @ptrCast(&addr), size) != 0 or c.getsockname(fd, @ptrCast(&addr), &size) != 0 or c.listen(fd, 32) != 0) return error.Listen;
        const self = try h.a.create(Box);
        self.* = .{ .fd = fd, .port = c.ntohs(addr.sin_port) };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }
    pub fn env(self: *Box) [3]h.Pair {
        return .{ .{ "BOARDIE_SMTP_HOST", "127.0.0.1" }, .{ "BOARDIE_SMTP_PORT", h.fmt("{d}", .{self.port}) }, .{ "BOARDIE_SMTP_FROM", "Boardie <boardie@example.com>" } };
    }
    pub fn stop(self: *Box) void {
        _ = c.shutdown(self.fd, c.SHUT_RDWR);
        self.thread.join();
        _ = c.close(self.fd);
    }
    pub fn empty(self: *Box) bool {
        return self.read == self.sent.load(.acquire);
    }
    pub fn next(self: *Box) !S {
        for (0..500) |_| {
            if (!self.empty()) {
                defer self.read += 1;
                return self.messages[self.read];
            }
            h.sleep(10);
        }
        return error.NoMail;
    }
    fn serve(self: *Box) void {
        while (true) {
            const fd = c.accept(self.fd, null, null);
            if (fd < 0) return;
            defer _ = c.close(fd);
            self.receive(fd) catch continue;
        }
    }
    fn reply(fd: c_int, line: S) !void {
        if (c.send(fd, line.ptr, line.len, c.MSG_NOSIGNAL) != line.len) return error.SmtpWrite;
    }
    fn receive(self: *Box, fd: c_int) !void {
        try reply(fd, "220 test\r\n");
        var msg: std.ArrayList(u8) = .empty;
        var data = false;
        while (true) {
            var line: [4096]u8 = undefined;
            var i: usize = 0;
            while (i < line.len) {
                if (c.read(fd, &line[i], 1) != 1) return;
                i += 1;
                if (line[i - 1] == '\n') break;
            }
            const s = line[0..i];
            if (data) {
                if (!h.eq(s, ".\r\n")) {
                    try msg.appendSlice(h.a, if (std.mem.startsWith(u8, s, "..")) s[1..] else s);
                    continue;
                }
                const n = self.sent.load(.monotonic);
                if (n == self.messages.len) return error.MailboxFull;
                var decoded: S = msg.items;
                // The equals sign comes last, or a code that starts with 2E is read as a dot.
                for ([_]h.Pair{ .{ "=\r\n", "" }, .{ "=2E", "." }, .{ "=3D", "=" } }) |kv| decoded = try std.mem.replaceOwned(u8, h.a, decoded, kv[0], kv[1]);
                self.messages[n] = decoded;
                self.sent.store(n + 1, .release);
                msg = .empty;
                data = false;
            } else if (std.ascii.startsWithIgnoreCase(s, "DATA")) {
                data = true;
                try reply(fd, "354 go on\r\n");
                continue;
            } else if (std.ascii.startsWithIgnoreCase(s, "QUIT")) {
                return reply(fd, "221 bye\r\n");
            }
            try reply(fd, "250 ok\r\n");
        }
    }
};
