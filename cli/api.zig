//! HTTP and file transfer. A redirect is only followed on the same host, and never away from https.
const std = @import("std");
const c = @import("main.zig");
const network = @import("network.zig");
const S = c.S;
const V = c.V;
const Io = std.Io;
const File = Io.File;
const Client = std.http.Client;
const Method = std.http.Method;
const cat = c.cat;
const str = c.str;
pub var url: S = "";
pub var bearer: S = "";
/// Where a redirect said that all of `url` is now, so that the key is only sent to the old address once.
pub var moved: struct { from: S = "", to: S = "" } = .{};

pub fn escape(s: S) S {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| {
        if (std.ascii.isAlphanumeric(ch) or std.mem.findScalar(u8, "-._~", ch) != null)
            out.append(c.a, ch) catch @panic("out of memory")
        else
            out.print(c.a, "%{X:0>2}", .{ch}) catch @panic("out of memory");
    }
    return out.items;
}

pub fn decode(s: S) !S {
    return (std.Uri.Component{ .percent_encoded = s }).toRawMaybeAlloc(c.a);
}

pub fn get(path: S) !V {
    return call(.GET, path, null);
}
pub fn me() !S {
    return str(c.field(try get("/session"), "person"), "id");
}
pub fn call(method: Method, path: S, body: ?V) !V {
    return request(method, cat(&.{ "/api/v1", path }), if (body) |b| c.encode(b) else null, "application/json", null);
}
pub fn post(path: S, body: anytype) !V {
    return request(.POST, cat(&.{ "/api/v1", path }), c.encode(body), "application/json", null);
}
pub fn request(method: Method, path: S, body: ?S, kind: S, file: ?Upload) !V {
    var req: Client.Request = undefined;
    var res = try ask(&req, method, path, kind, body, file);
    defer req.deinit();
    if (res.head.status == .no_content) {
        // A proxy can omit Content-Length on 204. The response ends at the
        // header, so don't drain an open keep-alive connection on deinit.
        req.response_content_length = 0;
        return .null;
    }
    var buf: [8192]u8 = undefined;
    const raw = res.reader(&buf).allocRemaining(c.a, .unlimited) catch |err| return c.fail(1, "{s} can't be reached: {s}.", .{ url, c.why(err) });
    return c.parse(raw) catch c.fail(1, "{s} didn't answer like Boardie does. Check the address.", .{url});
}

/// Sends a request, also where a redirect leads. The caller ends it with `req.deinit()`.
pub fn ask(req: *Client.Request, method: Method, path: S, kind: S, body: ?S, file: ?Upload) !Client.Response {
    if (std.mem.findAny(u8, bearer, "\r\n") != null) return c.fail(4, "The key contains a line break.", .{});
    const start = if (moved.from.len > 0 and c.eq(moved.from, url)) moved.to else url;
    var uri = try std.Uri.parse(cat(&.{ start, path }));
    const key = bearer.len > 0 and std.mem.startsWith(u8, path, "/api/");
    var again = false;
    for (0..10) |_| {
        if (again) try open(req, .GET, uri, key, kind, null, null) else try open(req, method, uri, key, kind, body, file);
        errdefer req.deinit();
        const res = receive(req) catch |err| switch (err) {
            error.Refused, error.Canceled => return err,
            error.HttpHeadersInvalid, error.HttpHeadersOversize => return c.fail(1, "{s} didn't answer like Boardie does. Check the address.", .{network.origin(uri)}),
            else => return c.fail(1, "{s} ended the connection without an answer.", .{network.origin(uri)}),
        };
        switch (res.head.status) {
            .moved_permanently, .found, .see_other, .temporary_redirect, .permanent_redirect => {},
            else => return checked(res),
        }
        const to = network.follow(uri, res.head.location orelse "") orelse {
            const location = std.Uri.parse(res.head.location orelse "") catch return checked(res);
            return c.fail(1, "{s} sends this to {s}, and your key only goes to the address where you signed in. If that is your Boardie too, sign in there.", .{ network.origin(uri), network.origin(location) });
        };
        // The same change is made at the new address, unless the server says to only look there.
        again = again or res.head.status == .see_other;
        const target = c.fmt("{f}", .{to.fmt(.{ .path = true, .query = true })});
        if (c.eq(target, path)) moved = .{ .from = url, .to = network.origin(to) };
        // What else it says isn't read.
        req.connection.?.closing = true;
        req.deinit();
        uri = to;
    }
    return c.fail(1, "{s} keeps sending this to another address.", .{url});
}

fn open(req: *Client.Request, method: Method, uri: std.Uri, key: bool, kind: S, body: ?S, file: ?Upload) !void {
    const connection = try network.connect(uri);
    req.* = c.http.request(method, uri, .{
        .connection = connection,
        .redirect_behavior = .unhandled,
        .headers = .{
            .authorization = if (key) .{ .override = cat(&.{ "Bearer ", bearer }) } else .omit,
            .user_agent = .{ .override = cat(&.{ "boardie-cli/", std.mem.sliceTo(c.version, ' ') }) },
            .content_type = if (body != null or file != null) .{ .override = kind } else .omit,
            .accept_encoding = .omit,
        },
    }) catch |err| return c.fail(1, "{s} can't be reached: {s}.", .{ url, c.why(err) });
    errdefer req.deinit();
    // A server can answer, and end the connection, before all of it was sent.
    send(req, body, file) catch |err| if (err == error.WriteFailed) {
        connection.closing = true;
    } else return err;
}
fn send(req: *Client.Request, body: ?S, file: ?Upload) !void {
    if (file) |f| {
        const size = (try f.handle.stat(c.io)).size;
        req.transfer_encoding = .{ .content_length = f.start.len + size + f.end.len };
        var buf: [32768]u8 = undefined;
        // From its beginning, also the second time.
        var r = f.handle.reader(c.io, &buf);
        var sendbuf: [8192]u8 = undefined;
        var w = try req.sendBodyUnflushed(&sendbuf);
        try w.writer.writeAll(f.start);
        try r.interface.streamExact64(&w.writer, size);
        try w.writer.writeAll(f.end);
        try w.end();
        try req.connection.?.flush();
    } else if (body) |payload| {
        req.transfer_encoding = .{ .content_length = payload.len };
        var w = try req.sendBodyUnflushed(&.{});
        try w.writer.writeAll(payload);
        try w.end();
        try req.connection.?.flush();
    } else try req.sendBodiless();
}
pub fn delay(ms: i64) void {
    Io.sleep(c.io, .fromMilliseconds(ms), .awake) catch {};
}
fn head(req: *Client.Request) anyerror!Client.Response {
    return req.receiveHead(&.{});
}
fn receive(req: *Client.Request) !Client.Response {
    const Result = union(enum) { response: anyerror!Client.Response, timeout: void };
    var buf: [2]Result = undefined;
    var race = Io.Select(Result).init(c.io, &buf);
    defer race.cancelDiscard();
    try race.concurrent(.timeout, delay, .{@as(i64, 60000)});
    try race.concurrent(.response, head, .{req});
    return switch (try race.await()) {
        .timeout => c.fail(1, "{s} took too long to answer.", .{url}),
        .response => |r| r,
    };
}
fn checked(answer: Client.Response) !Client.Response {
    var res = answer;
    const status = @backingInt(res.head.status);
    if (status < 300) return res;
    var transfer: [4096]u8 = undefined;
    const data = try res.reader(&transfer).allocRemaining(c.a, .limited(1 << 20));
    const v = c.parse(data) catch V.null;
    if (c.eq(str(v, "error"), "invalid_grant")) return c.fail(4, "Your sign-in has ended. Sign in again with: boardie login", .{});
    var detail = str(v, "detail");
    if (detail.len == 0) return c.fail(1, "{s} answered {d}. Is that the address of your Boardie?", .{ url, status });
    for (c.rows(v, "errors")) |e| {
        const loc = str(e, "location");
        detail = cat(&.{ detail, "\n  ", if (std.mem.startsWith(u8, loc, "body.")) loc[5..] else loc, ": ", str(e, "message") });
    }
    if (status == 401) return c.fail(4, "{s}\nSign in with: boardie login {s}", .{ detail, url });
    return c.fail(if (status == 404) 3 else 1, "{s}", .{detail});
}

const Upload = struct { handle: File, start: S, end: S };
pub fn upload(id: S, path: S) !V {
    const f = Io.Dir.cwd().openFile(c.io, path, .{}) catch |err| return c.fail(1, "{s} can't be read: {s}.", .{ path, c.why(err) });
    defer f.close(c.io);
    if ((try f.stat(c.io)).kind == .directory) return c.fail(1, "{s} can't be attached: it is a folder.", .{path});
    var random: [20]u8 = undefined;
    c.io.random(&random);
    const boundary = c.fmt("{x}", .{&random});
    const name = std.fs.path.basename(path);
    if (std.mem.findAny(u8, name, "\r\n") != null) return c.fail(2, "Choose a file name without line breaks.", .{});
    const quoted = try std.mem.replaceOwned(u8, c.a, try std.mem.replaceOwned(u8, c.a, name, "\\", "\\\\"), "\"", "\\\"");
    return request(.POST, cat(&.{ "/api/v1/cards/", id, "/attachments" }), null, cat(&.{ "multipart/form-data; boundary=", boundary }), .{
        .handle = f,
        .start = cat(&.{ "--", boundary, "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"", quoted, "\"\r\nContent-Type: application/octet-stream\r\n\r\n" }),
        .end = cat(&.{ "\r\n--", boundary, "--\r\n" }),
    });
}

fn fromHeader(header: S, id: S) !S {
    const name = if (std.mem.find(u8, header, "filename*=utf-8''")) |i| try decode(header[i + "filename*=utf-8''".len ..]) else if (std.mem.find(u8, header, "filename=")) |i| std.mem.trim(u8, header[i + 9 ..], "\"") else "";
    const base = c.clean(std.fs.path.basenameWindows(name));
    if (base.len == 0 or base[0] == '.' or std.mem.findAny(u8, base, ":/\\") != null) return cat(&.{ "file-", id });
    return base;
}
pub fn download(id: S) !void {
    var req: Client.Request = undefined;
    var res = try ask(&req, .GET, cat(&.{ "/api/v1/attachments/", id, "/file" }), "", null, null);
    defer req.deinit();
    const dest = c.opt("output");
    const path = if (dest.len > 0) dest else try fromHeader(res.head.content_disposition orelse "", id);
    var transfer: [32768]u8 = undefined;
    const body = res.reader(&transfer);
    const stdout = c.eq(path, "-");
    const dir = Io.Dir.cwd();
    const file = if (stdout) File.stdout() else dir.createFile(c.io, path, .{ .exclusive = true }) catch |err| switch (err) {
        error.PathAlreadyExists => return c.fail(1, "{s} already exists. Choose another name with --output.", .{path}),
        else => return c.fail(1, "{s} can't be written: {s}.", .{ path, c.why(err) }),
    };
    {
        errdefer if (!stdout) dir.deleteFile(c.io, path) catch {};
        defer if (!stdout) file.close(c.io);
        var buf: [32768]u8 = undefined;
        var out = file.writerStreaming(c.io, &buf);
        _ = try body.streamRemaining(&out.interface);
        try out.interface.flush();
    }
    if (!stdout) try c.say(.{ .path = path }, "Saved {s}", .{path});
}

test "attachment names stay inside the chosen folder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    c.a = arena.allocator();
    try std.testing.expectEqualStrings("notes.txt", try fromHeader("attachment; filename=../notes.txt", "abc"));
    try std.testing.expectEqualStrings("file-abc", try fromHeader("attachment; filename=.profile", "abc"));
    try std.testing.expectEqualStrings("café.txt", try fromHeader("attachment; filename*=utf-8''caf%C3%A9.txt", "abc"));
}
