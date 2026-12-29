const std = @import("std");
pub const c = @import(".zig-cache/system.zig");
pub const S = []const u8;
pub const Pair = struct { S, S };
pub const V = std.json.Value;
pub const email = "sam@example.com";
pub const password = "correct horse battery";
pub const home = "192.168.1.20";
pub const outside = "203.0.113.7";
pub var a: std.mem.Allocator = undefined;
pub var postgres = false;
pub const expect = std.testing.expect;
pub const equal = std.testing.expectEqualStrings;
pub fn fmt(comptime format: S, args: anytype) S {
    return std.fmt.allocPrint(a, format, args) catch @panic("oom");
}
pub fn z(s: S) [:0]const u8 {
    return std.fmt.allocPrintSentinel(a, "{s}", .{s}, 0) catch @panic("oom");
}
pub fn eq(x: S, y: S) bool {
    return std.mem.eql(u8, x, y);
}
pub fn has(x: S, y: S) bool {
    return std.mem.find(u8, x, y) != null;
}
pub fn json(x: anytype) S {
    return std.json.Stringify.valueAlloc(a, x, .{}) catch @panic("json");
}
pub fn parse(x: S) V {
    return std.json.parseFromSliceLeaky(V, a, x, .{ .allocate = .alloc_always, .duplicate_field_behavior = .use_last }) catch {
        std.debug.print("Bad JSON: {s}\n", .{x[0..@min(x.len, 500)]});
        @panic("json");
    };
}
pub fn field(x: V, name: S) V {
    return if (x == .object) x.object.get(name) orelse .null else .null;
}
pub fn string(x: V) S {
    return if (x == .string) x.string else "";
}
pub fn str(x: V, name: S) S {
    return string(field(x, name));
}
pub fn num(x: V, name: S) i64 {
    const n = field(x, name);
    return if (n == .integer) n.integer else 0;
}
pub fn flag(x: V, name: S) bool {
    const n = field(x, name);
    return n == .bool and n.bool;
}
pub fn list(x: V) []const V {
    return if (x == .array) x.array.items else &.{};
}
pub fn rows(x: V, name: S) []const V {
    return list(field(x, name));
}
pub fn escape(x: S) S {
    const hex = "0123456789ABCDEF";
    var b: Buffer = .empty;
    for (x) |ch| if (std.ascii.isAlphanumeric(ch) or std.mem.findScalar(u8, "-._~", ch) != null) {
        b.append(a, ch) catch unreachable;
    } else {
        b.appendSlice(a, &.{ '%', hex[ch >> 4], hex[ch & 15] }) catch unreachable;
    };
    return b.items;
}
pub fn sleep(ms: usize) void {
    _ = c.usleep(@intCast(ms * 1000));
}
pub fn env(name: S) S {
    const x = c.getenv(z(name).ptr);
    return if (x == null) "" else std.mem.span(x);
}
pub fn tmp() S {
    const p = z("/tmp/boardie.XXXXXX");
    if (c.mkdtemp(@constCast(p.ptr)) == null) @panic("mkdtemp");
    return p;
}
pub fn read(path: S) !S {
    const fd = c.open(z(path).ptr, c.O_RDONLY | c.O_CLOEXEC);
    if (fd < 0) return error.Open;
    defer _ = c.close(fd);
    var b: Buffer = .empty;
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n == 0) return b.items;
        if (n < 0) return error.Read;
        try b.appendSlice(a, buf[0..@intCast(n)]);
    }
}
pub fn write(path: S, data: S) !void {
    const fd = c.open(z(path).ptr, c.O_WRONLY | c.O_CLOEXEC | c.O_CREAT | c.O_TRUNC, @as(c_uint, 0o600));
    if (fd < 0) return error.Open;
    defer _ = c.close(fd);
    var rest = data;
    while (rest.len > 0) {
        const n = c.write(fd, rest.ptr, rest.len);
        if (n <= 0) return error.Write;
        rest = rest[@intCast(n)..];
    }
}
const Buffer = std.ArrayList(u8);
pub const Result = struct { code: u8, out: S, err: S };
pub const Process = struct {
    pid: c_int,
    out: S,
    err: S,
    pub fn stop(p: Process) void {
        if (p.pid <= 0) return;
        _ = c.kill(p.pid, c.SIGKILL);
        _ = c.waitpid(p.pid, null, 0);
    }
    pub fn wait(p: Process) !Result {
        var status: c_int = 0;
        if (c.waitpid(p.pid, &status, 0) != p.pid) return error.Wait;
        return .{ .code = if (status & 127 != 0) 128 + @as(u8, @intCast(status & 127)) else @intCast(status >> 8), .out = try read(p.out), .err = try read(p.err) };
    }
};
pub fn spawn(args: []const S, overrides: []const Pair, stdin: S) !Process {
    const dir = tmp();
    const in = fmt("{s}/in", .{dir});
    const out = fmt("{s}/out", .{dir});
    const err = fmt("{s}/err", .{dir});
    try write(in, stdin);
    try write(out, "");
    try write(err, "");
    const fds = [_]c_int{ c.open(z(in).ptr, c.O_RDONLY | c.O_CLOEXEC), c.open(z(out).ptr, c.O_WRONLY | c.O_CLOEXEC), c.open(z(err).ptr, c.O_WRONLY | c.O_CLOEXEC) };
    defer for (fds) |fd| {
        _ = c.close(fd);
    };
    for (fds) |fd| if (fd < 0) return error.Open;
    const argv = try a.alloc([*c]const u8, args.len + 1);
    for (args, 0..) |x, i| argv[i] = z(x).ptr;
    argv[args.len] = null;
    var envp: std.ArrayList([*c]const u8) = .empty;
    var i: usize = 0;
    outer: while (c.environ[i] != null) : (i += 1) {
        const x = std.mem.span(c.environ[i]);
        for (overrides) |kv| if (eq(before(x, '='), kv[0])) continue :outer;
        try envp.append(a, c.environ[i]);
    }
    for (overrides, 0..) |kv, j| {
        for (overrides[j + 1 ..]) |later| {
            if (eq(later[0], kv[0])) break;
        } else try envp.append(a, z(fmt("{s}={s}", kv)).ptr);
    }
    try envp.append(a, null);
    const pid = c.fork();
    if (pid < 0) return error.Fork;
    if (pid == 0) {
        for (fds, 0..) |fd, j| if (c.dup2(fd, @intCast(j)) < 0) c._exit(126);
        c.environ = @ptrCast(envp.items.ptr);
        _ = c.execvp(argv[0], @ptrCast(argv.ptr));
        c._exit(127);
    }
    return .{ .pid = pid, .out = out, .err = err };
}
pub fn run(args: []const S, overrides: []const Pair, stdin: S) !Result {
    return (try spawn(args, overrides, stdin)).wait();
}
fn before(s: S, ch: u8) S {
    return s[0 .. std.mem.findScalar(u8, s, ch) orelse s.len];
}
fn after(s: S, ch: u8) S {
    return s[(std.mem.findScalar(u8, s, ch) orelse return "") + 1 ..];
}
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \t\r\n");
}
var servers: std.ArrayList(*Server) = .empty;
var streams: std.ArrayList(*Stream) = .empty;
var database_index: usize = 0;
pub fn cleanup() void {
    for (streams.items) |s| s.close();
    for (servers.items) |s| s.stop();
    streams = .empty;
    servers = .empty;
}
pub fn freeAddress() !S {
    const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.Socket;
    defer _ = c.close(fd);
    var sa = c.struct_sockaddr_in{ .sin_family = c.AF_INET, .sin_addr = .{ .s_addr = c.inet_addr("127.0.0.1") } };
    var len: c.socklen_t = @sizeOf(c.struct_sockaddr_in);
    if (c.bind(fd, @ptrCast(&sa), len) != 0 or c.getsockname(fd, @ptrCast(&sa), &len) != 0) return error.Bind;
    return fmt("127.0.0.1:{d}", .{c.ntohs(sa.sin_port)});
}
pub fn start(overrides: []const Pair) !*Server {
    const s = try a.create(Server);
    const address = try freeAddress();
    const url = fmt("http://{s}", .{address});
    var files = tmp();
    var database: S = "";
    for (overrides) |kv| {
        if (eq(kv[0], "BOARDIE_DATABASE_URL")) database = kv[1];
        if (eq(kv[0], "BOARDIE_FILES")) files = kv[1];
    }
    if (database.len == 0) {
        if (postgres) {
            const base = env("BOARDIE_TEST_POSTGRES_URL");
            const slash = std.mem.findScalarLast(u8, base, '/') orelse return error.BadDatabase;
            database_index += 1;
            const name = fmt("boardie_{d}_{d}", .{ c.getpid(), database_index });
            const res = try run(&.{ "psql", base, "-Xq", "-c", fmt("CREATE DATABASE {s}", .{name}) }, &.{}, "");
            if (res.code != 0) {
                std.debug.print("{s}", .{res.err});
                return error.Database;
            }
            database = fmt("{s}/{s}?sslmode=disable", .{ base[0..slash], name });
        } else database = fmt("sqlite:{s}/board.db", .{tmp()});
    }
    const defaults = [_]Pair{
        .{ "BOARDIE_URL", url },               .{ "BOARDIE_LISTEN", address },               .{ "BOARDIE_DATABASE_URL", database }, .{ "BOARDIE_FILES", files },
        .{ "BOARDIE_MAX_UPLOAD_MB", "1" },     .{ "BOARDIE_REQUESTS_PER_MINUTE", "100000" }, .{ "BOARDIE_LINK_TITLES", "off" },     .{ "BOARDIE_TRUSTED_PROXIES", "127.0.0.1" },
        .{ "BOARDIE_TEAMS", "false" },         .{ "BOARDIE_TEAM_FILES_MB", "0" },            .{ "BOARDIE_TEAM_TEXT_MB", "0" },      .{ "BOARDIE_BOARD_PEOPLE", "0" },
        .{ "BOARDIE_BETA_INVITES_EACH", "0" },
    };
    s.* = .{ .url = url, .address = address, .files = files, .database = database, .settings = try std.mem.concat(a, Pair, &.{ &defaults, overrides }) };
    try servers.append(a, s);
    try s.restart();
    return s;
}
pub const Server = struct {
    url: S,
    address: S,
    files: S,
    database: S,
    settings: []const Pair,
    child: ?Process = null,
    pub fn stop(s: *Server) void {
        if (s.child) |p| p.stop();
        s.child = null;
    }
    pub fn logs(s: *Server) S {
        return read((s.child orelse return "").err) catch "";
    }
    pub fn restart(s: *Server) !void {
        s.stop();
        s.child = try spawn(&.{env("BOARDIE_TEST_SERVER")}, s.settings, "");
        const cl = s.from("");
        for (0..200) |_| {
            const res = cl.send("GET", "/healthz", null) catch {
                sleep(25);
                continue;
            };
            if (res.status == 200) return;
            sleep(25);
        }
        std.debug.print("Server startup: {s}\n", .{s.logs()});
        return error.Start;
    }
    pub fn sql(s: *Server, query: S) !S {
        const result = if (std.mem.startsWith(u8, s.database, "sqlite:")) try run(&.{ "sqlite3", "-cmd", ".timeout 5000", "-tabs", s.database[7..] }, &.{}, query) else try run(&.{ "psql", s.database, "-XqAt", "-F", "\t", "-v", "ON_ERROR_STOP=1" }, &.{}, query);
        if (result.code != 0) {
            std.debug.print("SQL: {s}\n{s}", .{ query, result.err });
            return error.Sql;
        }
        return std.mem.trimEnd(u8, result.out, "\r\n");
    }
    pub fn command(s: *Server, args: []const S) !Result {
        return s.commandEnv(args, &.{});
    }
    pub fn commandEnv(s: *Server, args: []const S, overrides: []const Pair) !Result {
        return run(try std.mem.concat(a, S, &.{ &.{env("BOARDIE_TEST_SERVER")}, args }), try std.mem.concat(a, Pair, &.{ s.settings, overrides }), "");
    }
    pub fn from(s: *Server, addr: S) *Client {
        const cl = a.create(Client) catch unreachable;
        cl.* = .{ .server = s, .from = addr };
        return cl;
    }
    pub fn withKey(s: *Server, key: S) *Client {
        const cl = s.from(outside);
        cl.key = key;
        return cl;
    }
    pub fn setup(s: *Server) !*Client {
        const cl = s.from(outside);
        _ = try cl.ok("POST", "/api/v1/setup", .{ .email = email, .password = password });
        return cl;
    }
    pub fn agent(s: *Server, owner: *Client, name: S) !struct { *Client, S } {
        const res = try owner.ok("POST", "/api/v1/agents", .{ .name = name });
        return .{ s.withKey(str(res, "key")), str(field(res, "agent"), "id") };
    }
    pub fn inside(s: *Server, query: S) !void {
        const r = try s.from("").raw("POST", fmt("/testing?{s}", .{query}), "", &.{.{ "Content-Type", "text/plain" }});
        if (r.status != 204) {
            std.debug.print("testing {s} -> {d} {s}\n", .{ query, r.status, r.body });
            return error.Inside;
        }
    }
};
pub const Response = struct {
    status: usize,
    body: S,
    headers: S,
    pub fn header(r: Response, name: S) S {
        return lookup(r.headers, name);
    }
};
fn lookup(headers: S, name: S) S {
    var lines = std.mem.splitScalar(u8, headers, '\n');
    while (lines.next()) |line| {
        if (std.ascii.eqlIgnoreCase(before(line, ':'), name)) return trim(after(line, ':'));
    }
    return "";
}
fn collect(data: [*]u8, size: usize, count: usize, ctx: *Buffer) callconv(.c) usize {
    ctx.appendSlice(a, data[0 .. size * count]) catch return 0;
    return size * count;
}
pub const Client = struct {
    server: *Server,
    from: S,
    key: S = "",
    host: S = "",
    head: []const Pair = &.{},
    cookies: std.array_hash_map.String(S) = .empty,
    pub fn setCookie(cl: *Client, name: S, value: S) void {
        cl.cookies.put(a, name, value) catch unreachable;
    }
    pub fn cookie(cl: *Client, name: S) S {
        return cl.cookies.get(name) orelse "";
    }
    pub fn headers(cl: *Client, extra: []const Pair) ![]const S {
        var out: std.ArrayList(S) = .empty;
        if (cl.from.len > 0) try out.append(a, fmt("X-Forwarded-For: {s}", .{cl.from}));
        if (cl.key.len > 0) try out.append(a, fmt("Authorization: Bearer {s}", .{cl.key}));
        if (cl.host.len > 0) try out.append(a, fmt("Host: {s}", .{cl.host}));
        var ck: Buffer = .empty;
        for (cl.cookies.keys(), cl.cookies.values()) |name, value| if (value.len > 0) {
            try ck.print(a, "{s}{s}={s}", .{ if (ck.items.len == 0) "Cookie: " else "; ", name, value });
        };
        if (ck.items.len > 0) try out.append(a, ck.items);
        for ([_][]const Pair{ cl.head, extra }) |pairs| for (pairs) |kv| try out.append(a, fmt("{s}: {s}", kv));
        return out.items;
    }
    pub fn raw(cl: *Client, method: S, path: S, body: S, extra: []const Pair) !Response {
        const curl = c.curl_easy_init() orelse return error.Curl;
        defer c.curl_easy_cleanup(curl);
        var b: Buffer = .empty;
        var hd: Buffer = .empty;
        var hs: [*c]c.struct_curl_slist = c.curl_slist_append(null, "Expect:");
        defer c.curl_slist_free_all(hs);
        for (try cl.headers(extra)) |line| hs = c.curl_slist_append(hs, z(line).ptr);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_HTTPHEADER, hs);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_URL, z(fmt("{s}{s}", .{ cl.server.url, path })).ptr);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_PATH_AS_IS, @as(c_long, 1));
        _ = c.curl_easy_setopt(curl, c.CURLOPT_TIMEOUT, @as(c_long, 30));
        _ = c.curl_easy_setopt(curl, c.CURLOPT_CUSTOMREQUEST, z(method).ptr);
        if (eq(method, "HEAD")) _ = c.curl_easy_setopt(curl, c.CURLOPT_NOBODY, @as(c_long, 1));
        if (body.len > 0) {
            _ = c.curl_easy_setopt(curl, c.CURLOPT_POSTFIELDS, body.ptr);
            _ = c.curl_easy_setopt(curl, c.CURLOPT_POSTFIELDSIZE, @as(c_long, @intCast(body.len)));
        }
        _ = c.curl_easy_setopt(curl, c.CURLOPT_WRITEFUNCTION, &collect);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_WRITEDATA, &b);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_HEADERFUNCTION, &collect);
        _ = c.curl_easy_setopt(curl, c.CURLOPT_HEADERDATA, &hd);
        const code = c.curl_easy_perform(curl);
        var status: c_long = 0;
        _ = c.curl_easy_getinfo(curl, c.CURLINFO_RESPONSE_CODE, &status);
        if (code != 0 and !(status == 413 and code == c.CURLE_SEND_ERROR)) return error.Http;
        var lines = std.mem.splitScalar(u8, hd.items, '\n');
        while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(before(line, ':'), "Set-Cookie")) {
            const pair = before(trim(after(line, ':')), ';');
            cl.setCookie(before(pair, '='), after(pair, '='));
        };
        return .{ .status = @intCast(status), .body = b.items, .headers = hd.items };
    }
    pub fn send(cl: *Client, method: S, path: S, body: anytype) !Response {
        return if (@TypeOf(body) == @TypeOf(null)) cl.raw(method, path, "", &.{}) else cl.raw(method, path, json(body), &.{.{ "Content-Type", "application/json" }});
    }
    pub fn ok(cl: *Client, method: S, path: S, body: anytype) !V {
        const r = try cl.send(method, path, body);
        if (r.status >= 300) {
            std.debug.print("{s} {s}: {d} {s}\n", .{ method, path, r.status, r.body[0..@min(r.body.len, 300)] });
            return error.Status;
        }
        return if (trim(r.body).len == 0) .null else parse(r.body);
    }
    pub fn fails(cl: *Client, status: usize, method: S, path: S, body: anytype) !S {
        const r = try cl.send(method, path, body);
        if (r.status != status) {
            std.debug.print("{s} {s}: got {d}, want {d} {s}\n", .{ method, path, r.status, status, r.body[0..@min(r.body.len, 300)] });
            return error.Status;
        }
        return r.body;
    }
    pub fn follow(cl: *Client, query: S) !*Stream {
        const st = try cl.followRaw(query);
        st.pings = false;
        return st;
    }
    pub fn followRaw(cl: *Client, query: S) !*Stream {
        return cl.stream(fmt("/api/v1/events{s}", .{query}));
    }
    pub fn stream(cl: *Client, path: S) !*Stream {
        const hd = fmt("{s}/headers", .{tmp()});
        var args: std.ArrayList(S) = .empty;
        try args.appendSlice(a, &.{ "curl", "-sSN", "-D", hd, fmt("{s}{s}", .{ cl.server.url, path }) });
        for (try cl.headers(&.{})) |line| try args.appendSlice(a, &.{ "-H", line });
        const st = try a.create(Stream);
        st.* = .{ .p = try spawn(args.items, &.{}, "") };
        try streams.append(a, st);
        for (0..500) |_| {
            const h = read(hd) catch {
                sleep(10);
                continue;
            };
            if (has(h, "\r\n\r\n")) {
                try expect(has(before(h, '\n'), " 200 "));
                st.headers = h;
                return st;
            }
            sleep(10);
        }
        return error.Timeout;
    }
};
pub const Event = struct { event: S = "", id: S = "", data: S = "" };
pub const Stream = struct {
    p: Process,
    headers: S = "",
    pings: bool = true,
    at: usize = 0,
    pub fn close(st: *Stream) void {
        st.p.stop();
        st.p.pid = 0;
    }
    pub fn header(st: *Stream, name: S) S {
        return lookup(st.headers, name);
    }
    pub fn next(st: *Stream) !Event {
        return st.nextMs(5000);
    }
    pub fn nextMs(st: *Stream, ms: usize) !Event {
        const fd = c.open(z(st.p.out).ptr, c.O_RDONLY | c.O_CLOEXEC);
        if (fd < 0) return error.Open;
        defer _ = c.close(fd);
        _ = c.lseek(fd, @intCast(st.at), c.SEEK_SET);
        var b: Buffer = .empty;
        var buf: [8192]u8 = undefined;
        for (0..ms / 5 + 1) |_| {
            const n = c.read(fd, &buf, buf.len);
            if (n < 0) return error.Read;
            if (n == 0) {
                if (st.p.pid <= 0 or c.waitpid(st.p.pid, null, c.WNOHANG) > 0) {
                    st.p.pid = 0;
                    return error.Closed;
                }
                sleep(5);
                continue;
            }
            try b.appendSlice(a, buf[0..@intCast(n)]);
            while (std.mem.find(u8, b.items, "\n\n")) |end| {
                var items = std.mem.splitScalar(u8, b.items[0..end], '\n');
                var e: Event = .{};
                while (items.next()) |line| {
                    const key = before(line, ':');
                    const v = trim(after(line, ':'));
                    if (eq(key, "event")) e.event = v;
                    if (eq(key, "id")) e.id = v;
                    if (eq(key, "data")) e.data = v;
                }
                st.at += end + 2;
                if (st.pings or !eq(e.event, "ping")) return e;
                b = .fromOwnedSlice(try a.dupe(u8, b.items[end + 2 ..]));
            }
        }
        return error.Timeout;
    }
};
