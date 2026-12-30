//! A stored key or a browser sign-in with a loopback redirect and PKCE.
const std = @import("std");
const os = @import("builtin").os.tag;
const Io = std.Io;
const File = Io.File;
const c = @import("main.zig");
const S = c.S;
const V = c.V;
const api = @import("api.zig");
const time = @import("time.zig");
const esc = api.escape;
const cat = c.cat;
const eq = c.eq;
const str = c.str;
const cwd = Io.Dir.cwd;
const permissions: File.Permissions = if (os == .windows) .default_file else @fromBackingInt(0o600);

fn path() !S {
    var base = c.env.get("XDG_CONFIG_HOME") orelse "";
    if (base.len == 0) {
        const home = c.env.get(if (os == .windows) "USERPROFILE" else "HOME") orelse return error.NoHomeDirectory;
        base = try std.fs.path.join(c.a, &.{ home, ".config" });
    }
    return std.fs.path.join(c.a, &.{ base, "boardie", "login.json" });
}
fn load() !V {
    const p = try path();
    const data = cwd().readFileAlloc(c.io, p, c.a, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => return c.object(),
        else => return c.fail(1, "{s} can't be read: {s}.", .{ p, c.why(err) }),
    };
    const v = c.parse(data) catch V.null;
    if (v != .object) return c.fail(4, "{s} can't be read. Sign in again with: boardie login", .{p});
    return v;
}
pub fn replace(p: S, text: S) !void {
    var out = try cwd().createFileAtomic(c.io, p, .{ .replace = true, .permissions = permissions });
    defer out.deinit(c.io);
    try out.file.writeStreamingAll(c.io, text);
    try out.replace(c.io);
}
fn lock() !File {
    const p = try path();
    return locked(p) catch |err| if (err == error.Refused) err else c.fail(1, "{s} can't be written: {s}.", .{ p, c.why(err) });
}
fn locked(p: S) !File {
    const dir = std.fs.path.dirname(p).?;
    try cwd().createDirPath(c.io, std.fs.path.dirname(dir) orelse ".");
    cwd().createDir(c.io, dir, if (os == .windows) .default_dir else @fromBackingInt(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
    const file = try cwd().createFile(c.io, cat(&.{ p, ".lock" }), .{ .truncate = false, .permissions = permissions });
    errdefer file.close(c.io);
    for (0..1200) |_| {
        if (try file.tryLock(c.io, .exclusive)) return file;
        try Io.sleep(c.io, .fromMilliseconds(50), .awake);
    }
    return c.fail(1, "Another boardie command is taking too long to renew the sign-in. Try again.", .{});
}
fn address(raw: S) !S {
    if (std.mem.findAny(u8, raw, "\r\n\t ") != null) return c.fail(2, "\"{s}\" isn't an address.", .{raw});
    const host = std.mem.sliceTo(raw, ':');
    const value = if (std.mem.find(u8, raw, "://") != null) raw else cat(&.{ if (eq(host, "localhost") or std.mem.startsWith(u8, host, "127.")) "http://" else "https://", raw });
    const u = std.Uri.parse(value) catch return c.fail(2, "\"{s}\" isn't an address.", .{value});
    if (u.host == null or u.host.?.isEmpty() or u.user != null or !(eq(u.scheme, "http") or eq(u.scheme, "https"))) return c.fail(2, "\"{s}\" isn't an address. It looks like https://boardie.example.com", .{value});
    const start = u.scheme.len + 3;
    if (start > value.len) return error.InvalidAddress;
    return value[0 .. std.mem.findAnyPos(u8, value, start, "/?#") orelse value.len];
}
fn token(saved: *V, form: S) !void {
    var t = try api.request(.POST, "/oauth/token", cat(&.{ form, "&client_id=", esc(str(saved.*, "clientId")) }), "application/x-www-form-urlencoded", null);
    if (str(t, "access_token").len == 0 or c.num(t, "expires_in") <= 0) return c.fail(4, "This server didn't issue a sign-in.", .{});
    if (str(t, "refresh_token").len == 0) c.set(&t, "refresh_token", str(c.field(saved.*, "token"), "refresh_token"));
    const seconds = c.num(t, "expires_in");
    if (seconds > 315360000) return error.InvalidExpiry;
    c.set(&t, "expiry", time.format(time.now() + seconds));
    c.put(saved, "token", t);
}
fn expired(s: V) bool {
    return time.parse(str(c.field(s, "token"), "expiry")) <= time.now() + 60;
}
fn fresh(s: *V) !void {
    if (!expired(s.*)) return;
    const l = try lock();
    defer l.close(c.io);
    s.* = try load();
    if (!eq(str(s.*, "url"), api.url) or c.field(s.*, "token") != .object) return c.fail(4, "You are not signed in any more. Sign in with: boardie login", .{});
    if (!expired(s.*)) return;
    try token(s, cat(&.{ "grant_type=refresh_token&refresh_token=", esc(str(c.field(s.*, "token"), "refresh_token")) }));
    try replace(try path(), c.encode(s.*));
}
pub fn connect() !void {
    var s = try load();
    const raw = c.first(c.env.get("BOARDIE_URL") orelse "", str(s, "url"));
    if (raw.len == 0) return c.fail(4, "Sign in first, with the address of your Boardie. For example: boardie login https://boardie.example.com", .{});
    api.url = try address(raw);
    api.bearer = c.trim(c.env.get("BOARDIE_KEY") orelse "");
    if (api.bearer.len == 0 and eq(api.url, str(s, "url"))) {
        if (c.field(s, "token") == .object) {
            try fresh(&s);
            api.bearer = str(c.field(s, "token"), "access_token");
        } else api.bearer = str(s, "key");
    }
    if (api.bearer.len == 0) return c.fail(4, "You are not signed in to {s}. Sign in with: boardie login {s}", .{ api.url, api.url });
}

fn random() !S {
    var bytes: [32]u8 = undefined;
    try c.io.randomSecure(&bytes);
    return base64(&bytes);
}
fn base64(s: S) !S {
    const enc = std.base64.url_safe_no_pad.Encoder;
    return enc.encode(try c.a.alloc(u8, enc.calcSize(s.len)), s);
}
fn param(q: S, key: S) !S {
    var parts = std.mem.splitScalar(u8, q, '&');
    while (parts.next()) |pair| {
        const name = std.mem.sliceTo(pair, '=');
        if (eq(name, key) and name.len < pair.len) return api.decode(pair[name.len + 1 ..]);
    }
    return "";
}
const Head = union(enum) { timeout: void, request: anyerror!std.http.Server.Request };
fn receive(http: *std.http.Server) anyerror!std.http.Server.Request {
    return http.receiveHead();
}
fn listen(server: *Io.net.Server, s: *V, state: S, proof: S, back: S) anyerror!void {
    while (true) {
        const stream = try server.accept(c.io);
        defer stream.close(c.io);
        var ib: [8192]u8 = undefined;
        var ob: [2048]u8 = undefined;
        var reader = stream.reader(c.io, &ib);
        var writer = stream.writer(c.io, &ob);
        var http = std.http.Server.init(&reader.interface, &writer.interface);
        // A browser can open a connection before it needs one, and say nothing on it.
        var buf: [2]Head = undefined;
        var race = Io.Select(Head).init(c.io, &buf);
        defer race.cancelDiscard();
        try race.concurrent(.timeout, api.delay, .{@as(i64, 1000)});
        try race.concurrent(.request, receive, .{&http});
        var req = switch (try race.await()) {
            .timeout => continue,
            .request => |r| r catch |err| if (err == error.Canceled) return err else continue,
        };
        const target = req.head.target;
        if (!std.mem.startsWith(u8, target, "/callback?") or !eq(try param(target[10..], "state"), state)) {
            try req.respond("", .{ .status = .not_found, .keep_alive = false });
            continue;
        }
        const code = try param(target[10..], "code");
        const result: anyerror!void = if (code.len == 0) c.fail(4, "The sign-in was refused in the browser.", .{}) else token(s, cat(&.{ "grant_type=authorization_code&code=", esc(code), "&redirect_uri=", esc(back), "&code_verifier=", proof }));
        const location = cat(&.{ api.url, "/sign-in?cli=", if (result) "connected" else |_| "failed" });
        try req.respond("", .{ .status = .see_other, .keep_alive = false, .extra_headers = &.{.{ .name = "location", .value = location }} });
        return result;
    }
}
fn approve(s: *V) !void {
    const ip = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var server = try ip.listen(c.io, .{});
    defer server.deinit(c.io);
    const back = c.fmt("http://127.0.0.1:{d}/callback", .{server.socket.address.getPort()});
    const reg = try api.request(.POST, "/oauth/register", c.encode(.{ .client_name = c.first(c.opt("name"), "Boardie CLI"), .redirect_uris = [_]S{back} }), "application/json", null);
    const client = str(reg, "client_id");
    if (client.len == 0) return error.InvalidClient;
    c.set(s, "clientId", client);
    const proof = try random();
    const state = try random();
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(proof, &digest, .{});
    const at = cat(&.{ api.url, "/oauth/authorize?response_type=code&client_id=", esc(client), "&redirect_uri=", esc(back), "&resource=", esc(api.url), "&state=", state, "&code_challenge_method=S256&code_challenge=", try base64(&digest), if (c.flag("read-only")) "&scope=read" else "" });
    try c.note("Approve this in your browser:\n{s}\n", .{at});
    const argv: []const S = switch (os) {
        .macos => &.{ "open", at },
        .windows => &.{ "rundll32", "url.dll,FileProtocolHandler", at },
        else => &.{ "xdg-open", at },
    };
    if (std.process.spawn(c.io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore })) |_| {} else |_| {}
    const Result = union(enum) { timeout: void, callback: anyerror!void };
    var buf: [2]Result = undefined;
    var race = Io.Select(Result).init(c.io, &buf);
    defer race.cancelDiscard();
    try race.concurrent(.timeout, api.delay, .{@as(i64, 300000)});
    try race.concurrent(.callback, listen, .{ &server, s, state, proof, back });
    switch (try race.await()) {
        .timeout => return c.fail(4, "Nobody approved it within 5 minutes. Without a browser on this computer, use a key: boardie login --with-key", .{}),
        .callback => |res| try res,
    }
}
extern "kernel32" fn GetConsoleMode(handle: std.os.windows.HANDLE, mode: *u32) callconv(.winapi) i32;
extern "kernel32" fn SetConsoleMode(handle: std.os.windows.HANDLE, mode: u32) callconv(.winapi) i32;
fn readKey() !S {
    const file = File.stdin();
    if (!try file.isTty(c.io)) return c.trim(try c.read(.limited(4096)));
    try c.note("Key: ", .{});
    defer c.note("\n", .{}) catch {};
    if (os == .windows) {
        var mode: u32 = undefined;
        if (GetConsoleMode(file.handle, &mode) == 0 or SetConsoleMode(file.handle, mode & ~@as(u32, 4)) == 0) return error.CannotHideKey;
        defer _ = SetConsoleMode(file.handle, mode);
        return c.trim(try c.read(.limited(4096)));
    }
    const saved = try std.posix.tcgetattr(file.handle);
    var mode = saved;
    mode.lflag.ECHO = false;
    try std.posix.tcsetattr(file.handle, .NOW, mode);
    defer std.posix.tcsetattr(file.handle, .NOW, saved) catch {};
    return c.trim(try c.read(.limited(4096)));
}
pub fn run() !void {
    if (c.is("logout")) {
        const l = try lock();
        defer l.close(c.io);
        const s = load() catch c.object();
        if (c.field(s, "token") == .object) {
            api.url = try address(str(s, "url"));
            _ = api.request(.POST, "/oauth/revoke", cat(&.{ "token=", esc(str(c.field(s, "token"), "refresh_token")), "&client_id=", esc(str(s, "clientId")) }), "application/x-www-form-urlencoded", null) catch {};
        }
        cwd().deleteFile(c.io, try path()) catch |err| if (err != error.FileNotFound) return err;
        return c.say(.{ .ok = true }, "You are signed out on this computer. Its name stays in Settings, under \"Agents and scripts\", until you disconnect it there.", .{});
    }
    const login = c.is("login");
    var saved = c.object();
    if (login) {
        const old = load() catch c.object();
        const dest = c.first(c.arg(), c.first(c.env.get("BOARDIE_URL") orelse "", str(old, "url")));
        if (dest.len == 0) return c.fail(2, "Say which address to sign in to. For example: boardie login https://boardie.example.com", .{});
        api.url = try address(dest);
        c.set(&saved, "url", api.url);
        if (c.flag("with-key")) {
            api.bearer = try readKey();
            if (api.bearer.len == 0) return c.fail(2, "There was no key on the input.", .{});
            c.set(&saved, "key", api.bearer);
        } else {
            try approve(&saved);
            api.bearer = str(c.field(saved, "token"), "access_token");
        }
    } else try connect();
    const boards = c.list(try api.get("/boards")).len;
    const session = try api.get("/session");
    const person = str(c.field(session, "person"), "name");
    const ro = c.yes(session, "readOnly");
    const access: S = if (ro) "read-only access" else "full access";
    if (login) {
        const l = try lock();
        defer l.close(c.io);
        const p = try path();
        replace(p, c.encode(saved)) catch |err| return c.fail(1, "{s} can't be written: {s}.", .{ p, c.why(err) });
        return c.say(.{ .ok = true, .readOnly = ro }, "You are signed in to {s}, with {s}.", .{ api.url, access });
    }
    try c.say(.{ .url = api.url, .boards = boards, .person = person, .readOnly = ro }, "You are signed in to {s} for {s}, with {s} to {d} board{s}.", .{ api.url, person, access, boards, if (boards == 1) "" else "s" });
}
test {
    _ = time;
}
