//! HTTP/1.1 on the two sides of the filter. Upstream is always the loopback
//! server. Build a new request, never forward a visitor's request verbatim.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const A = u.A;
const Str = u.Str;
const eq = u.eq;
const fmt = u.fmt;
pub const inside = "127.0.0.1:8101";
pub const robots = "X-Robots-Tag: noindex, nofollow, noarchive\r\n";
pub const noStore = "Cache-Control: no-store\r\n";
pub const html = "Content-Type: text/html; charset=utf-8\r\n";
pub fn close(fd: c_int) void {
    _ = c.close(fd);
}
pub fn send(fd: c_int, bytes: Str) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = c.send(fd, rest.ptr, rest.len, c.MSG_NOSIGNAL);
        if (n <= 0) return error.Write;
        rest = rest[@intCast(n)..];
    }
}
/// All of it has to be taken in time, however slowly a visitor reads.
pub fn sendBy(fd: c_int, bytes: Str, until: i64) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = c.send(fd, rest.ptr, rest.len, c.MSG_NOSIGNAL | c.MSG_DONTWAIT);
        if (n > 0) {
            rest = rest[@intCast(n)..];
            continue;
        }
        if (n == 0 or c.__errno_location().* != c.EAGAIN) return error.Write;
        const ms = until - u.millis();
        var p = c.struct_pollfd{ .fd = fd, .events = c.POLLOUT };
        if (ms <= 0 or c.poll(&p, 1, @intCast(ms)) <= 0) return error.Timeout;
    }
}
/// Headers and body go separately, and the second must not wait for an answer to the first.
pub fn noDelay(fd: c_int) void {
    const yes: c_int = 1;
    _ = c.setsockopt(fd, c.IPPROTO_TCP, c.TCP_NODELAY, &yes, @sizeOf(c_int));
}
/// Closing with something unread can take back an answer that is on its way.
pub fn drain(fd: c_int) void {
    _ = c.shutdown(fd, c.SHUT_WR);
    const until = u.millis() + 1000;
    var buf: [4096]u8 = undefined;
    for (0..64) |_| {
        const ms = until - u.millis();
        if (ms <= 0) return;
        timeout(fd, c.SO_RCVTIMEO, ms) catch return;
        if (c.recv(fd, &buf, buf.len, 0) <= 0) return;
    }
}
pub fn timeout(fd: c_int, option: c_int, ms: i64) !void {
    const tv: c.struct_timeval = .{ .tv_sec = @divTrunc(ms, 1000), .tv_usec = @rem(ms, 1000) * 1000 };
    if (c.setsockopt(fd, c.SOL_SOCKET, option, &tv, @sizeOf(c.struct_timeval)) != 0) return error.Timeout;
}
fn socket() !c_int {
    const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.Socket;
    return fd;
}
pub fn listen(where: Str) !c_int {
    const host = u.before(where, ':');
    const port = try std.fmt.parseInt(u16, u.after(where, ':'), 10);
    var addr = c.struct_sockaddr_in{ .sin_family = c.AF_INET, .sin_port = c.htons(port) };
    if (host.len > 0) {
        var buf: [64]u8 = undefined;
        const name = try std.fmt.bufPrintSentinel(&buf, "{s}", .{if (eq(host, "localhost")) "127.0.0.1" else host}, 0);
        if (c.inet_pton(c.AF_INET, name.ptr, &addr.sin_addr) != 1) return error.Address;
    }
    const fd = try socket();
    errdefer close(fd);
    const yes: c_int = 1;
    if (c.setsockopt(fd, c.SOL_SOCKET, c.SO_REUSEADDR, &yes, @sizeOf(c_int)) != 0 or c.bind(fd, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) != 0 or c.listen(fd, 4096) != 0) return error.Listen;
    return fd;
}
fn connect(person: ?usize) !c_int {
    const fd = try socket();
    errdefer close(fd);
    noDelay(fd);
    try timeout(fd, c.SO_SNDTIMEO, 15000);
    try timeout(fd, c.SO_RCVTIMEO, 30000);
    var addr = c.struct_sockaddr_in{ .sin_family = c.AF_INET };
    if (person) |n| {
        addr.sin_addr.s_addr = c.htonl(@intCast(0x7f010001 + 256 * (n / 250) + n % 250));
        if (c.bind(fd, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) != 0) return error.Bind;
    }
    addr.sin_port = c.htons(8101);
    addr.sin_addr.s_addr = c.htonl(0x7f000001);
    if (c.connect(fd, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) != 0) return error.Connect;
    return fd;
}
pub fn header(headers: Str, key: Str) Str {
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(u.before(line, ':'), key)) return u.trim(u.after(line, ':'));
    return "";
}
pub fn cookie(headers: Str, key: Str) ?Str {
    var it = std.mem.splitScalar(u8, header(headers, "Cookie"), ';');
    while (it.next()) |piece| if (eq(u.trim(u.before(piece, '=')), key)) return u.trim(u.after(piece, '='));
    return null;
}
pub fn address(a: A, headers: Str, peer: u32) !Str {
    const given = header(headers, "Fly-Client-IP");
    var out: [64]u8 = undefined;
    if (given.len == 0) {
        const ptr = c.inet_ntop(c.AF_INET, &peer, &out, out.len) orelse return error.Peer;
        return a.dupe(u8, std.mem.span(ptr));
    }
    if (u.has(given, ":") and given.len < 64) {
        var bytes: [16]u8 = undefined;
        if (c.inet_pton(c.AF_INET6, (try a.dupeSentinel(u8, given, 0)).ptr, &bytes) == 1) {
            if (std.mem.allEqual(u8, bytes[0..10], 0) and bytes[10] == 255 and bytes[11] == 255) return given;
            @memset(bytes[8..], 0);
            const ptr = c.inet_ntop(c.AF_INET6, &bytes, &out, out.len) orelse return error.Peer;
            return a.dupe(u8, std.mem.span(ptr));
        }
    }
    return given;
}

pub const Input = struct {
    fd: c_int,
    buf: [16384]u8 = undefined,
    at: usize = 0,
    end: usize = 0,
    left: ?usize = null,
    chunked: bool = false,
    deadline: i64 = 0,
    fn fill(self: *Input) !void {
        if (self.at < self.end) return;
        if (self.deadline != 0) {
            const ms = self.deadline - u.millis();
            if (ms <= 0) return error.Timeout;
            try timeout(self.fd, c.SO_RCVTIMEO, ms);
        }
        const n = c.recv(self.fd, &self.buf, self.buf.len, 0);
        if (n < 0) return error.Read;
        if (n == 0) return error.Eof;
        self.at = 0;
        self.end = @intCast(n);
    }
    pub fn take(self: *Input) !u8 {
        try self.fill();
        self.at += 1;
        return self.buf[self.at - 1];
    }
    pub fn head(self: *Input, a: A) !Str {
        var out: u.Buffer = .empty;
        while (out.items.len < 16384) {
            const ch = try self.take();
            if ((ch < 32 and ch != '\r' and ch != '\n' and ch != '\t') or ch == 127) return error.Header;
            const cr = out.items.len > 0 and out.items[out.items.len - 1] == '\r';
            if ((ch == '\n') != cr) return error.Header;
            try out.append(a, ch);
            if (ch == '\n' and std.mem.endsWith(u8, out.items, "\r\n\r\n")) return out.items;
        }
        return error.Header;
    }
    fn begin(self: *Input, headers: Str) !void {
        const length = header(headers, "Content-Length");
        const enc = header(headers, "Transfer-Encoding");
        self.chunked = std.ascii.eqlIgnoreCase(enc, "chunked");
        if (enc.len > 0 and (!self.chunked or length.len > 0)) return error.BadFraming;
        if (length.len > 0) self.left = try std.fmt.parseInt(usize, length, 10);
    }
    fn chunk(self: *Input) !usize {
        var buf: [80]u8 = undefined;
        for (&buf, 0..) |*b, i| {
            b.* = try self.take();
            if (b.* == '\r') {
                if (try self.take() != '\n') return error.Chunk;
                return std.fmt.parseInt(usize, u.before(buf[0..i], ';'), 16);
            }
        }
        return error.Chunk;
    }
    pub fn piece(self: *Input) !Str {
        if (self.chunked and self.left == null) self.left = try self.chunk();
        if (self.left == 0) return "";
        self.fill() catch |err| {
            if (self.left == null and err == error.Eof) return "";
            return err;
        };
        const n = @min(self.end - self.at, self.left orelse self.buf.len);
        const part = self.buf[self.at..][0..n];
        self.at += n;
        if (self.left) |left| self.left = left - n;
        return part;
    }
    pub fn finishPiece(self: *Input) !void {
        if (self.chunked and self.left == 0) {
            if (try self.take() != '\r' or try self.take() != '\n') return error.Chunk;
            self.left = null;
        }
    }
    pub fn body(self: *Input, a: A, limit: usize) !Str {
        if (self.left != null and self.left.? > limit) return error.TooLarge;
        var b: u.Buffer = .empty;
        while (true) {
            const part = try self.piece();
            if (part.len == 0) return b.items;
            if (b.items.len + part.len > limit) return error.TooLarge;
            try b.appendSlice(a, part);
            try self.finishPiece();
        }
    }
    pub fn event(self: *Input, a: A) !Str {
        var text: u.Buffer = .empty;
        while (text.items.len < 1 << 20) {
            const part = try self.piece();
            if (part.len == 0) return error.Eof;
            const cut = if (text.items.len != 0 and text.items[text.items.len - 1] == '\n' and part[0] == '\n') 1 else if (std.mem.find(u8, part, "\n\n")) |n| n + 2 else 0;
            if (cut != 0) {
                self.at -= part.len - cut;
                if (self.left) |l| self.left = l + (part.len - cut);
                try text.appendSlice(a, part[0..cut]);
                try self.finishPiece();
                return text.items;
            }
            try text.appendSlice(a, part);
            try self.finishPiece();
        }
        return error.TooLarge;
    }
};
pub const Request = struct {
    verb: Str,
    path: Str,
    query: Str = "",
    headers: Str = "",
    body: Str = "",
    keep: bool = false,
    /// Where a body still has to be read from.
    rest: ?*Input = null,
    deadline: i64 = 0,
    pub fn read(input: *Input, a: A) !Request {
        const start = u.millis();
        input.deadline = start + 10000;
        const heads = try input.head(a);
        const line = u.trim(u.before(heads, '\n'));
        var words = std.mem.splitScalar(u8, line, ' ');
        const verb = words.next() orelse return error.Request;
        const uri = words.next() orelse return error.Request;
        const version = words.next() orelse return error.Request;
        if (words.next() != null or !u.any(version, "HTTP/1.1 HTTP/1.0")) return error.Request;
        for (uri) |ch| if (ch <= 32 or ch == 127) return error.Request;
        const h = u.after(heads, '\n');
        const keep = eq(version, "HTTP/1.1") and !std.ascii.eqlIgnoreCase(header(h, "Connection"), "close");
        var r = Request{ .verb = verb, .path = u.before(uri, '?'), .query = u.after(uri, '?'), .headers = h, .keep = keep };
        if (header(h, "Content-Length").len == 0 and header(h, "Transfer-Encoding").len == 0) return r;
        r.keep = false;
        r.rest = input;
        r.deadline = start + 20000;
        return r;
    }
    /// Only changes ask for the body, and only once they are within their limits. Nobody else
    /// waits for one.
    pub fn load(r: Request, a: A) !Str {
        const input = r.rest orelse return r.body;
        input.deadline = r.deadline;
        try input.begin(r.headers);
        if (std.ascii.eqlIgnoreCase(header(r.headers, "Expect"), "100-continue")) try sendBy(input.fd, "HTTP/1.1 100 Continue\r\n\r\n", r.deadline);
        return input.body(a, 8192);
    }
};
pub const Response = struct {
    status: u16 = 200,
    headers: Str = "",
    body: Str = "",
    pub fn wire(r: Response, a: A, keep: bool, length: usize) !Str {
        // These two never have a body, and a browser would take the length for that of its copy.
        const size: Str = if (r.status == 204 or r.status == 304) "" else try fmt(a, "Content-Length: {d}\r\n", .{length});
        return fmt(a, "HTTP/1.1 {d} {s}\r\n" ++ robots ++ "{s}{s}Connection: {s}\r\n\r\n", .{ r.status, reason(r.status), r.headers, size, if (keep) "keep-alive" else "close" });
    }
    pub fn problem(a: A, status: u16, detail: Str) !Response {
        return .{ .status = status, .headers = "Content-Type: application/problem+json\r\n", .body = try u.json(a, .{ .status = status, .title = reason(status), .detail = detail }) };
    }
    pub fn redirect(a: A, where: Str) !Response {
        return .{ .status = 302, .headers = try fmt(a, noStore ++ "Location: {s}\r\n", .{where}) };
    }
};
pub fn reason(status: u16) Str {
    return switch (status) {
        200 => "OK",
        201 => "Created",
        204 => "No Content",
        302 => "Found",
        304 => "Not Modified",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        409 => "Conflict",
        413 => "Request Entity Too Large",
        422 => "Unprocessable Entity",
        429 => "Too Many Requests",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        else => "Response",
    };
}
pub const Ask = struct {
    verb: Str = "GET",
    path: Str,
    auth: Str = "",
    encoding: Str = "identity",
    body: Str = "",
    kind: Str = "application/json",
    person: ?usize = null,
    pub fn open(q: Ask, a: A, input: *Input) !Response {
        const fd = try connect(q.person);
        errdefer close(fd);
        input.* = .{ .fd = fd };
        const head = try fmt(a, "{s} {s} HTTP/1.1\r\nHost: " ++ inside ++ "\r\nConnection: close\r\n{s}Accept-Encoding: {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n\r\n", .{ q.verb, q.path, q.auth, q.encoding, q.kind, q.body.len });
        try send(fd, head);
        try send(fd, q.body);
        const h = try input.head(a);
        const status = try std.fmt.parseInt(u16, u.before(u.after(h, ' '), ' '), 10);
        const headers = u.after(h, '\n');
        try input.begin(headers);
        return .{ .status = status, .headers = headers };
    }
    pub fn call(q: Ask, a: A) !Response {
        var input: Input = undefined;
        var resp = try q.open(a, &input);
        defer close(input.fd);
        resp.body = try input.body(a, 12 << 20);
        return resp;
    }
};
pub fn safeHeaders(a: A, headers: Str, personal: bool) !Str {
    var out: u.Buffer = .empty;
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    while (lines.next()) |line| {
        if (line.len == 0) break;
        const key = u.before(line, ':');
        for ([_]Str{ "Set-Cookie", "Transfer-Encoding", "Content-Length", "Connection", "Keep-Alive", "Trailer", "Date" }) |omit| {
            if (std.ascii.eqlIgnoreCase(key, omit)) break;
        } else {
            if (personal and (std.ascii.eqlIgnoreCase(key, "ETag") or std.ascii.eqlIgnoreCase(key, "Cache-Control") or std.ascii.eqlIgnoreCase(key, "Vary"))) continue;
            try out.print(a, "{s}\r\n", .{line});
        }
    }
    return out.items;
}
