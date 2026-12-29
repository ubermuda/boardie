//! Linux load test. The only server address comes from inspecting the
//! container we started. A single curl multi loop drives all simulated pages.
const std = @import("std");
const c = @import(".zig-cache/system.zig");
const S = []const u8;
const Buffer = std.ArrayList(u8);
const heap = std.heap.c_allocator;
const Atomic = std.atomic.Value(i64);
const name = "boardie-load";
const demo = "/api/v1/boards/DEMO";
const browser = "gzip, deflate, br, zstd";
var base: S = undefined;
var a: std.mem.Allocator = undefined;
var opt: Options = .{};
var why = false;
fn fmt(comptime pattern: S, args: anytype) [:0]const u8 {
    return std.fmt.allocPrintSentinel(a, pattern, args, 0) catch @panic("oom");
}
fn z(s: S) [:0]const u8 {
    return fmt("{s}", .{s});
}
fn print(comptime pattern: S, args: anytype) void {
    const s = fmt(pattern, args);
    _ = c.write(1, s.ptr, s.len);
}
fn eq(x: S, y: S) bool {
    return std.mem.eql(u8, x, y);
}
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \t\r\n");
}
fn num(x: anytype) f64 {
    return @floatFromInt(x);
}
fn now() i64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return ts.sec * 1_000_000_000 + ts.nsec;
}
fn sleep(delay: usize) void {
    _ = c.usleep(@intCast(delay * 1000));
}
fn duration(s: S) !i64 {
    var rest = s;
    var total: f64 = 0;
    while (rest.len > 0) {
        var i: usize = 0;
        while (i < rest.len and (std.ascii.isDigit(rest[i]) or rest[i] == '.')) i += 1;
        const n = try std.fmt.parseFloat(f64, rest[0..i]);
        rest = rest[i..];
        inline for (.{ "ns", "us", "µs", "ms", "s", "m", "h" }, .{ 1, 1000, 1000, 1e6, 1e9, 60e9, 3600e9 }) |suffix, multiplier| {
            if (std.mem.startsWith(u8, rest, suffix)) {
                total += n * @as(f64, multiplier);
                rest = rest[suffix.len..];
                break;
            }
        } else if (n != 0 or rest.len > 0) return error.Duration;
    }
    return @intFromFloat(total);
}
const Options = struct {
    image: S = "demo140",
    env: S = "",
    visitors: S = "200,500,1000,2000",
    mb: usize = 215,
    balance: f64 = 500,
    changes: usize = 20,
    every: i64 = 1_000_000_000,
    visits: usize = 100,
    reset: bool = false,
    idle: i64 = 0,
    settle: i64 = 5_000_000_000,
    stalled: usize = 0,
    json: bool = false,
    port: usize = 8190,

    fn parse(self: *Options, args: []const [:0]const u8) !bool {
        var i: usize = 0;
        outer: while (i < args.len) : (i += 1) {
            var parts = std.mem.splitScalar(u8, std.mem.trimStart(u8, args[i], "-"), '=');
            const key = parts.first();
            if (eq(key, "h") or eq(key, "help")) {
                print("load [-image name] [-env settings] [-visitors 200,500,...] [-mb 215] [-balance 500] [-changes 20] [-every 1s] [-visits 100] [-reset] [-idle 0] [-settle 5s] [-stalled 0] [-json] [-port 8190]\n", .{});
                return false;
            }
            inline for (.{ "image", "env", "visitors", "mb", "balance", "changes", "every", "visits", "reset", "idle", "settle", "stalled", "json", "port" }) |keyName| {
                if (eq(key, keyName)) {
                    const T = @TypeOf(@field(self, keyName));
                    const value = parts.next() orelse if (T == bool) "true" else blk: {
                        i += 1;
                        if (i == args.len) return error.MissingValue;
                        break :blk args[i];
                    };
                    @field(self, keyName) = switch (T) {
                        bool => if (eq(value, "true")) true else if (eq(value, "false")) false else return error.InvalidBoolean,
                        usize => try std.fmt.parseInt(usize, value, 10),
                        f64 => try std.fmt.parseFloat(f64, value),
                        i64 => try duration(value),
                        S => value,
                        else => unreachable,
                    };
                    continue :outer;
                }
            }
            return error.UnknownOption;
        }
        if (self.changes == 0 or self.port > 65535 or self.image.len == 0 or self.image[0] == '-') return error.BadOption;
        return true;
    }
};

// Only remove a container identified by the successful run. In particular,
// progress messages from an image pull must never be part of its ID.
fn containerId(output: S) !S {
    const text = trim(output);
    const id = if (std.mem.findScalarLast(u8, text, '\n')) |i| trim(text[i + 1 ..]) else text;
    if (id.len != 64) return error.InvalidContainerId;
    for (id) |ch| if (!std.ascii.isHex(ch)) return error.InvalidContainerId;
    return id;
}
fn docker(args: []const S) !S {
    const argv = try a.alloc([*c]const u8, args.len + 2);
    argv[0] = "docker";
    for (args, 1..) |x, i| argv[i] = z(x).ptr;
    argv[args.len + 1] = null;
    var pipe: [2]c_int = undefined;
    if (c.pipe(&pipe) != 0) return error.Pipe;
    defer _ = c.close(pipe[0]);
    const pid = c.fork();
    if (pid == 0) {
        _ = c.close(pipe[0]);
        _ = c.dup2(pipe[1], 1);
        if (!eq(args[0], "run")) _ = c.dup2(pipe[1], 2);
        _ = c.close(pipe[1]);
        _ = c.execvp(argv[0], @ptrCast(argv.ptr));
        c._exit(127);
    }
    _ = c.close(pipe[1]);
    if (pid < 0) return error.Fork;
    var out: Buffer = .empty;
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = c.read(pipe[0], &buf, buf.len);
        if (n <= 0) break;
        try out.appendSlice(a, buf[0..@intCast(n)]);
    }
    var result: c_int = 0;
    if (c.waitpid(pid, &result, 0) != pid or result != 0) {
        std.debug.print("docker {s}: {s}\n", .{ args[0], out.items });
        return error.Docker;
    }
    return trim(out.items);
}
fn alive() bool {
    return eq(docker(&.{ "inspect", "-f", "{{.State.Running}}", name }) catch return false, "true");
}
fn read(path: [:0]const u8, buf: []u8) S {
    const fd = c.open(path.ptr, c.O_RDONLY | c.O_CLOEXEC);
    if (fd < 0) return "";
    defer _ = c.close(fd);
    const n = c.read(fd, buf.ptr, buf.len);
    return if (n > 0) trim(buf[0..@intCast(n)]) else "";
}
fn field(dir: S, file: S, key: S) f64 {
    var path: [512]u8 = undefined;
    var buf: [16384]u8 = undefined;
    const text = read(std.fmt.bufPrintSentinel(&path, "{s}/{s}", .{ dir, file }, 0) catch unreachable, &buf);
    if (key.len == 0) return std.fmt.parseFloat(f64, text) catch 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var kv = std.mem.tokenizeAny(u8, line, " \t");
        if (eq(kv.next() orelse continue, key)) return std.fmt.parseFloat(f64, kv.next() orelse continue) catch 0;
    }
    return 0;
}
fn exists(path: [:0]const u8) bool {
    return c.access(path.ptr, 0) == 0;
}
const Box = struct {
    cpu: S,
    mem: S,
    acct: S,
    quota: [:0]const u8,
    v1: bool,
    left: Atomic = .init(0),
    peak: Atomic = .init(0),
    stop: Atomic = .init(0),
    failed: Atomic = .init(0),
    fn open(id: S) !Box {
        const root = "/sys/fs/cgroup/";
        var cpu = fmt(root ++ "cpu/docker/{s}", .{id});
        const v1 = exists(cpu);
        if (!v1) {
            cpu = fmt(root ++ "system.slice/docker-{s}.scope", .{id});
            if (!exists(cpu)) cpu = fmt(root ++ "docker/{s}", .{id});
        }
        const quota = fmt("{s}/{s}", .{ cpu, if (v1) @as(S, "cpu.cfs_quota_us") else "cpu.max" });
        if (!exists(quota)) return error.NoCgroup;
        return .{ .v1 = v1, .quota = quota, .cpu = cpu, .mem = if (v1) fmt(root ++ "memory/docker/{s}", .{id}) else cpu, .acct = fmt(root ++ "cpuacct/docker/{s}", .{id}) };
    }
    fn seconds(b: *Box) f64 {
        return if (b.v1) field(b.acct, "cpuacct.usage", "") / 1e9 else field(b.cpu, "cpu.stat", "usage_usec") / 1e6;
    }
    fn held(b: *Box) f64 {
        const m = b.mem;
        return if (b.v1) (field(m, "memory.usage_in_bytes", "") - field(m, "memory.stat", "total_active_file") - field(m, "memory.stat", "total_inactive_file") + field(m, "memory.kmem.tcp.usage_in_bytes", "")) / 1e6 else (field(m, "memory.current", "") - field(m, "memory.stat", "file")) / 1e6;
    }
    fn each(b: *Box) S {
        var buf: [8192]u8 = undefined;
        var it = std.mem.tokenizeAny(u8, read(fmt("{s}/cgroup.procs", .{b.mem}), &buf), " \n");
        var out: Buffer = .empty;
        while (it.next()) |pid| {
            const dir = fmt("/proc/{s}", .{pid});
            var comm: [256]u8 = undefined;
            const kb = field(dir, "status", "RssAnon:");
            if (kb > 0) out.print(a, "{s} {d} ", .{ read(fmt("{s}/comm", .{dir}), &comm), @as(usize, @intFromFloat(kb / 1000)) }) catch unreachable;
        }
        return trim(out.items);
    }
    fn fly(b: *Box) void {
        var saved = opt.balance;
        var full = true;
        var last = b.seconds();
        var at = now();
        while (b.stop.load(.acquire) == 0) {
            sleep(80);
            const used = b.seconds();
            const tick = now();
            saved = @min(500, saved + num(tick - at) / 16e9 - (used - last));
            last = used;
            at = tick;
            b.left.store(@intFromFloat(saved * 1000), .release);
            _ = b.peak.fetchMax(@intFromFloat(b.held()), .monotonic);
            if ((full and saved <= 0) or (!full and saved > 0.05)) {
                full = !full;
                const data: S = if (b.v1) (if (full) "80000" else "5000") else (if (full) "80000 80000" else "5000 80000");
                const fd = c.open(b.quota.ptr, c.O_WRONLY | c.O_CLOEXEC);
                if (fd < 0 or c.write(fd, data.ptr, data.len) != data.len) b.failed.store(1, .release);
                if (fd >= 0) _ = c.close(fd);
            }
        }
    }
};

fn ip(who: usize) S {
    return fmt("10.{d}.{d}.{d}", .{ (who >> 16) & 255, (who >> 8) & 255, who & 255 });
}
fn status(easy: *c.CURL) c_long {
    var code: c_long = 0;
    _ = c.curl_easy_getinfo(easy, c.CURLINFO_RESPONSE_CODE, &code);
    return code;
}
fn collect(ptr: [*]u8, size: usize, count: usize, out: *Buffer) callconv(.c) usize {
    out.appendSlice(heap, ptr[0 .. size * count]) catch return 0;
    return size * count;
}
const Request = struct {
    easy: *c.CURL,
    headers: [*c]c.struct_curl_slist,
    fn open(easy: *c.CURL, who: usize, path: S, encoding: S, method: S, body: S) Request {
        c.curl_easy_reset(easy);
        const url = fmt("http://{s}{s}", .{ base, path });
        var headers = c.curl_slist_append(null, fmt("Fly-Client-IP: {s}", .{ip(who)}).ptr);
        headers = c.curl_slist_append(headers, fmt("Accept-Encoding: {s}", .{encoding}).ptr);
        _ = c.curl_easy_setopt(easy, c.CURLOPT_URL, url.ptr);
        _ = c.curl_easy_setopt(easy, c.CURLOPT_NOPROXY, "*");
        _ = c.curl_easy_setopt(easy, c.CURLOPT_TIMEOUT, @as(c_long, 60));
        _ = c.curl_easy_setopt(easy, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, 30));
        _ = c.curl_easy_setopt(easy, c.CURLOPT_CUSTOMREQUEST, z(method).ptr);
        if (body.len != 0) {
            headers = c.curl_slist_append(headers, "Content-Type: application/json");
            _ = c.curl_easy_setopt(easy, c.CURLOPT_POSTFIELDS, z(body).ptr);
        }
        _ = c.curl_easy_setopt(easy, c.CURLOPT_HTTPHEADER, headers);
        return .{ .easy = easy, .headers = headers };
    }
    fn close(r: Request) void {
        c.curl_slist_free_all(r.headers);
    }
};
var plain: *c.CURL = undefined;
fn request(who: usize, path: S, encoding: S, body: S, out: *Buffer) c_long {
    const req = Request.open(plain, who, path, encoding, if (body.len > 0) "POST" else "GET", body);
    defer req.close();
    _ = c.curl_easy_setopt(plain, c.CURLOPT_WRITEFUNCTION, &collect);
    _ = c.curl_easy_setopt(plain, c.CURLOPT_WRITEDATA, out);
    if (c.curl_easy_perform(plain) != 0) return 0;
    return status(plain);
}
fn get(path: S) !S {
    var out: Buffer = .empty;
    defer out.deinit(heap);
    if (request(0, path, "identity", "", &out) != 200) return error.Get;
    return a.dupe(u8, out.items);
}
fn digits(text: S, prefix: S, suffix: S) ?usize {
    const i = std.mem.find(u8, text, prefix) orelse return null;
    const rest = trim(text[i + prefix.len ..]);
    var n: usize = 0;
    while (n < rest.len and std.ascii.isDigit(rest[n])) n += 1;
    if (!std.mem.startsWith(u8, rest[n..], suffix)) return null;
    return std.fmt.parseInt(usize, rest[0..n], 10) catch null;
}
const Sample = struct { sent: i64 = 0, arrived: std.ArrayList(i64) = .empty };
const Page = struct { who: usize, seq: usize, tries: u8 = 0, retry: i64 = 0, reload: bool = false };
const Job = struct {
    req: Request,
    kind: enum { stream, session, refresh, change },
    crowd: *Crowd,
    page: ?*Page = null,
    buf: Buffer = .empty,
    connected: bool = false,
    event: enum { change, reset, other } = .other,
    fn line(j: *Job, text: S) void {
        const p = j.page.?;
        const crowd = j.crowd;
        if (std.mem.cutPrefix(u8, text, "event: ")) |kind| {
            if (!j.connected) {
                j.connected = true;
                crowd.live += 1;
                p.tries = 0;
            }
            j.event = if (eq(trim(kind), "change")) .change else if (eq(trim(kind), "reset")) .reset else .other;
        } else if (digits(text, "id: ", "")) |id| {
            p.seq = id;
        } else if (std.mem.cutPrefix(u8, text, "data: ")) |data| switch (j.event) {
            .change => if (digits(data, "change-", "-")) |n| {
                if (n >= crowd.first and n - crowd.first < crowd.samples.len) {
                    const sample = &crowd.samples[n - crowd.first];
                    if (sample.sent != 0) sample.arrived.append(a, now() - sample.sent) catch @panic("oom");
                }
            },
            .reset => {
                p.seq = digits(data, "\"seq\":", "") orelse 0;
                crowd.resets += 1;
                p.reload = true;
            },
            .other => {},
        };
    }
    fn write(ptr: [*]u8, size: usize, count: usize, j: *Job) callconv(.c) usize {
        const n = size * count;
        if (j.kind != .stream) return n;
        j.buf.appendSlice(heap, ptr[0..n]) catch return 0;
        var rest = j.buf.items;
        while (std.mem.findScalar(u8, rest, '\n')) |i| {
            j.line(rest[0..i]);
            rest = rest[i + 1 ..];
        }
        std.mem.copyForwards(u8, j.buf.items[0..rest.len], rest);
        j.buf.items.len = rest.len;
        return n;
    }
    fn received(_: *c.CURL, kind: c.curl_infotype, _: [*]u8, size: usize, j: *Job) callconv(.c) c_int {
        if (kind == c.CURLINFO_DATA_IN or kind == c.CURLINFO_HEADER_IN) j.crowd.bytes += size;
        return 0;
    }
    fn finish(j: *Job) void {
        const crowd = j.crowd;
        _ = c.curl_multi_remove_handle(crowd.multi, j.req.easy);
        _ = crowd.jobs.remove(j);
        j.req.close();
        c.curl_easy_cleanup(j.req.easy);
        j.buf.deinit(heap);
        heap.destroy(j);
    }
};
const Crowd = struct {
    multi: *c.CURLM,
    jobs: std.AutoHashMapUnmanaged(*Job, void) = .empty,
    pages: std.ArrayList(*Page) = .empty,
    samples: []Sample = &.{},
    first: usize = 1,
    live: usize = 0,
    lost: usize = 0,
    resets: usize = 0,
    bytes: usize = 0,
    failed: usize = 0,
    fn close(self: *Crowd) void {
        while (self.jobs.count() > 0) {
            var it = self.jobs.keyIterator();
            it.next().?.*.finish();
        }
        _ = c.curl_multi_cleanup(self.multi);
    }
    fn send(self: *Crowd, p: ?*Page, who: usize, path: S, body: S, kind: @FieldType(Job, "kind")) !void {
        const easy = c.curl_easy_init() orelse return error.Curl;
        const j = try heap.create(Job);
        j.* = .{ .req = Request.open(easy, who, path, if (kind == .stream) browser else if (kind == .change) "identity" else "gzip", if (kind == .change) "PATCH" else "GET", body), .kind = kind, .page = p, .crowd = self };
        errdefer j.finish();
        if (kind == .stream) {
            j.req.headers = c.curl_slist_append(j.req.headers, "Accept: text/event-stream");
            _ = c.curl_easy_setopt(easy, c.CURLOPT_HTTPHEADER, j.req.headers);
            _ = c.curl_easy_setopt(easy, c.CURLOPT_ACCEPT_ENCODING, "gzip");
            _ = c.curl_easy_setopt(easy, c.CURLOPT_TIMEOUT, @as(c_long, 0));
            _ = c.curl_easy_setopt(easy, c.CURLOPT_LOW_SPEED_LIMIT, @as(c_long, 1));
            _ = c.curl_easy_setopt(easy, c.CURLOPT_LOW_SPEED_TIME, @as(c_long, 35));
            _ = c.curl_easy_setopt(easy, c.CURLOPT_VERBOSE, @as(c_long, 1));
            _ = c.curl_easy_setopt(easy, c.CURLOPT_DEBUGFUNCTION, &Job.received);
            _ = c.curl_easy_setopt(easy, c.CURLOPT_DEBUGDATA, j);
        }
        _ = c.curl_easy_setopt(easy, c.CURLOPT_PRIVATE, j);
        _ = c.curl_easy_setopt(easy, c.CURLOPT_WRITEFUNCTION, &Job.write);
        _ = c.curl_easy_setopt(easy, c.CURLOPT_WRITEDATA, j);
        try self.jobs.put(a, j, {});
        if (c.curl_multi_add_handle(self.multi, easy) != 0) return error.Curl;
    }
    fn follow(self: *Crowd, p: *Page) !void {
        try self.send(p, p.who, fmt("/api/v1/events?after={d}", .{p.seq}), "", .stream);
    }
    fn process(self: *Crowd) !void {
        var count: c_int = 0;
        if (c.curl_multi_perform(self.multi, &count) != 0) return error.Curl;
        while (true) {
            const msg = c.curl_multi_info_read(self.multi, &count);
            if (msg == null) break;
            const easy = msg.*.easy_handle.?;
            var j: *Job = undefined;
            _ = c.curl_easy_getinfo(easy, c.CURLINFO_PRIVATE, &j);
            defer j.finish();
            const code = status(easy);
            const success = code == 200 and msg.*.data.result == 0;
            switch (j.kind) {
                .refresh => {},
                .change => if (!success) {
                    self.failed += 1;
                    if (why) print("change failed, status {d}\n", .{code});
                },
                .stream, .session => {
                    const p = j.page.?;
                    if (j.kind == .session and success) {
                        try self.follow(p);
                        continue;
                    }
                    if (j.kind == .stream) {
                        self.lost += 1;
                        if (j.connected) self.live -= 1;
                        if (why and p.who % 50 == 0) print("lost {d}, status {d}\n", .{ p.who, code });
                    }
                    p.retry = now() + @min(10_000_000_000, @as(i64, 250_000_000) << @intCast(p.tries));
                    p.tries = @min(6, p.tries + 1);
                },
            }
        }
        const tick = now();
        for (self.pages.items) |p| {
            if (p.retry > 0 and tick >= p.retry) {
                p.retry = 0;
                try self.send(p, p.who, "/api/v1/session", "", .session);
            }
            if (p.reload) {
                p.reload = false;
                try self.send(p, p.who, demo, "", .refresh);
                try self.send(p, p.who, "/api/v1/boards", "", .refresh);
            }
        }
    }
    fn until(self: *Crowd, deadline: i64) !void {
        while (true) {
            try self.process();
            const remaining = deadline - now();
            if (remaining <= 0) return;
            if (c.curl_multi_poll(self.multi, null, 0, @intCast(@min(100, @divTrunc(remaining, 1_000_000) + 1)), null) != 0) return error.Curl;
        }
    }
    fn wait(self: *Crowd, ns: i64) !void {
        try self.until(now() + ns);
    }
};

fn addFile(names: *std.ArrayList(S), file: S) !void {
    for (names.items) |item| if (eq(file, item)) return;
    try names.append(a, file);
}
fn assetChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-';
}
// Page references include paths. Dynamic imports in scripts only name the
// bundle, with an eight-character content hash after the dash.
fn assets(names: *std.ArrayList(S), text: S, source: enum { page, script }) !void {
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const rest = text[i..];
        if (source == .page) {
            if (rest[0] != '/') continue;
            for ([_]S{ "/demo.css", "/icon.svg" }) |file| if (std.mem.startsWith(u8, rest, file)) try addFile(names, file);
            if (!std.mem.startsWith(u8, rest, "/assets/")) continue;
            var end: usize = "/assets/".len;
            while (end < rest.len and (assetChar(rest[end]) or rest[end] == '.')) end += 1;
            if (end > "/assets/".len) try addFile(names, rest[0..end]);
            i += end - 1;
        } else {
            if (!std.ascii.isLower(rest[0])) continue;
            var end: usize = 1;
            while (end < rest.len and std.ascii.isLower(rest[end])) end += 1;
            i += end - 1;
            if (end + 12 > rest.len or rest[end] != '-') continue;
            for (rest[end + 1 .. end + 9]) |ch| {
                if (!assetChar(ch)) break;
            } else {
                for ([_]S{ ".js", ".css" }) |ext| if (std.mem.startsWith(u8, rest[end + 9 ..], ext)) {
                    try addFile(names, fmt("/assets/{s}", .{rest[0 .. end + 9 + ext.len]}));
                    i += 9 + ext.len;
                    break;
                };
            }
        }
    }
}
const Cost = struct { ms: f64, kb: f64 };
fn cost(b: *Box, paths: []const S) Cost {
    const before = b.seconds();
    var bytes: usize = 0;
    for (0..opt.visits) |i| {
        for (paths) |path| {
            var buf: Buffer = .empty;
            defer buf.deinit(heap);
            const code = request(1_000_000 + i, path, browser, "", &buf);
            if (code != 200) print("visit failed: {s} {d}\n", .{ path, code });
            bytes += buf.items.len;
        }
    }
    return .{ .ms = (b.seconds() - before) * 1000 / num(opt.visits), .kb = num(bytes) / 1000 / num(opt.visits) };
}
fn visit(b: *Box) !void {
    var files: std.ArrayList(S) = .empty;
    try assets(&files, try get("/b/DEMO"), .page);
    const count = files.items.len;
    for (0..count) |i| {
        const file = files.items[i];
        if (std.mem.endsWith(u8, file, ".js")) try assets(&files, get(file) catch continue, .script);
    }
    const page = cost(b, &.{"/b/DEMO"});
    const api = cost(b, &.{ "/api/v1/boards", demo ++ "/activity?unseen=true" });
    const static = cost(b, files.items);
    print("a first visit: page {d:.2} ms of processor and {d:.1} KB, API {d:.2} ms and {d:.1} KB, {d} files {d:.2} ms and {d:.1} KB\n", .{ page.ms, page.kb, api.ms, api.kb, files.items.len, static.ms, static.kb });
}
fn percentile(items: []const i64, p: f64) f64 {
    if (items.len == 0) return -0.000001;
    return num(items[@min(items.len - 1, @as(usize, @intFromFloat(p * num(items.len))))]) / 1e6;
}
fn ms(delay: f64) S {
    return if (delay < 0) "-" else fmt("{d:.0}", .{delay});
}
const Card = struct { id: S };
fn step(b: *Box, crowd: *Crowd, cards: []const Card, seq: usize, want: usize) !bool {
    const began = now();
    const start = b.seconds();
    while (crowd.pages.items.len < want) {
        for (0..20) |_| {
            if (crowd.pages.items.len >= want) break;
            const p = try a.create(Page);
            p.* = .{ .who = crowd.pages.items.len + 1, .seq = seq };
            try crowd.pages.append(a, p);
            try crowd.follow(p);
        }
        try crowd.wait(20_000_000);
    }
    for (0..600) |i| {
        if (crowd.live >= want or (i % 10 == 0 and !alive())) break;
        try crowd.wait(100_000_000);
    }
    const joined = num(now() - began) / 1e9;
    const joinCost = (b.seconds() - start) * 1000 / num(@max(1, want));
    try crowd.wait(opt.settle);
    b.peak.store(@intFromFloat(b.held()), .monotonic);
    var idle: f64 = 0;
    if (opt.idle > 0) {
        const baseline = b.seconds();
        try crowd.wait(opt.idle);
        idle = (b.seconds() - baseline) * 1e11 / num(opt.idle);
    }
    const lost = crowd.lost;
    const before = b.seconds();
    const bytes = crowd.bytes;
    crowd.failed = 0;
    crowd.samples = try a.alloc(Sample, opt.changes);
    @memset(crowd.samples, .{});
    const at = now();
    for (crowd.samples, 0..) |*sample, index| {
        const n = index + crowd.first;
        sample.sent = now();
        try crowd.send(null, 2_000_000 + n, fmt("/api/v1/cards/{s}", .{cards[n % cards.len].id}), fmt("{{\"title\":\"change-{d}-\"}}", .{n}), .change);
        try crowd.until(at + opt.every * @as(i64, @intCast(index + 1)));
    }
    for (0..100) |_| {
        if (crowd.samples[opt.changes - 1].arrived.items.len >= want) break;
        try crowd.wait(100_000_000);
    }
    const spent = (b.seconds() - before - idle * num(now() - at) / 1e11) * 1000 / num(opt.changes);
    const kb = num(crowd.bytes - bytes) / 1000 / num(want) / num(opt.changes);
    var all: std.ArrayList(i64) = .empty;
    var missed: usize = 0;
    for (crowd.samples) |s| {
        try all.appendSlice(a, s.arrived.items);
        missed += want -| s.arrived.items.len;
    }
    crowd.first += opt.changes;
    crowd.samples = &.{};
    std.mem.sort(i64, all.items, {}, std.sort.asc(i64));
    const p50 = percentile(all.items, 0.5);
    const p95 = percentile(all.items, 0.95);
    const last = @max(0, percentile(all.items, 1));
    const balance = num(b.left.load(.acquire)) / 1000;
    const peak = b.peak.load(.monotonic);
    const mb = b.held();
    print("{d:8} | {d:9} | {d:.0} ({s}) | {d} | {s}, {s}, {s} | {d} | {d:.1} | {d:.2} | {d:.1} | {d:.0} | {d}\n", .{ want, crowd.live, mb, b.each(), peak, ms(p50), ms(p95), ms(last), missed, spent, kb, idle, balance, crowd.lost - lost });
    print("         | joined in {d:.1} s, {d:.2} ms of processor each{s}\n", .{ joined, joinCost, if (crowd.failed > 0) fmt(", changes refused: {d}", .{crowd.failed}) else "" });
    if (opt.json) print("{s}\n", .{try std.json.Stringify.valueAlloc(a, .{ .image = opt.image, .env = opt.env, .visitors = want, .mb = mb, .peak = peak, .p50 = p50, .p95 = p95, .last = last, .missed = missed, .msPerChange = spent, .idle = idle, .balance = balance }, .{})});
    if (!alive() or crowd.live < want * 9 / 10) {
        const logs = try docker(&.{ "logs", "--tail", "4", name });
        const oom = try docker(&.{ "inspect", "-f", "out of memory: {{.State.OOMKilled}}", name });
        print("this was too many. {s}\n{s}\n", .{ oom, logs });
        return false;
    }
    if (b.failed.load(.acquire) != 0) return error.CannotSetQuota;
    return true;
}
fn reset(b: *Box, crowd: *Crowd) !void {
    var wall: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.REALTIME, &wall);
    const wait = 300 - @mod(wall.sec, 300);
    print("waiting {d} s for the board to start again\n", .{wait});
    try crowd.wait(wait * 1_000_000_000 - wall.nsec - 500_000_000);
    const before = b.seconds();
    const lost = crowd.lost;
    var peak: f64 = 0;
    var low = crowd.live;
    const began = now();
    var back: f64 = 0;
    while (now() - began < 40_000_000_000) {
        peak = @max(peak, b.held());
        low = @min(low, crowd.live);
        if (crowd.live >= crowd.pages.items.len and (crowd.lost > lost or crowd.resets > 0)) {
            if (back == 0) back = num(now() - began) / 1e9 - 0.5;
        } else back = 0;
        try crowd.wait(50_000_000);
    }
    print("after the reset: everybody back {d:.1} s after the hour, at the lowest {d} connected, {d:.0} MB at most, {d:.1} s of processor, running: {}, lost {d}, told to start over {d}\n", .{ back, low, peak, b.seconds() - before, alive(), crowd.lost - lost, crowd.resets });
}

fn stall(b: *Box, card: S, address: c.struct_sockaddr_in) !void {
    var text: Buffer = .empty;
    for (0..1990) |_| try text.appendSlice(a, "🌱");
    const body = try std.json.Stringify.valueAlloc(a, .{ .text = text.items }, .{});
    const comment = fmt("/api/v1/cards/{s}/comments", .{card});
    for (0..300) |i| {
        var buf: Buffer = .empty;
        defer buf.deinit(heap);
        _ = request(3_000_000 + i, comment, "identity", body, &buf);
        sleep(50);
    }
    var sockets: std.ArrayList(c_int) = .empty;
    defer for (sockets.items) |fd| {
        _ = c.close(fd);
    };
    var peak = b.held();
    for (0..opt.stalled) |i| {
        const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
        if (fd < 0) break;
        const size: c_int = 4096;
        _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_RCVBUF, &size, @sizeOf(c_int));
        const limit = std.os.linux.timeval{ .sec = 5, .usec = 0 };
        _ = c.setsockopt(fd, c.SOL_SOCKET, c.SO_SNDTIMEO, &limit, @sizeOf(@TypeOf(limit)));
        if (c.connect(fd, @ptrCast(&address), @sizeOf(@TypeOf(address))) != 0) {
            _ = c.close(fd);
            break;
        }
        try sockets.append(a, fd);
        const req = fmt("GET /api/v1/cards/{s}?n={d} HTTP/1.1\r\nHost: {s}\r\nFly-Client-IP: {s}\r\n\r\n", .{ card, i, base, ip(4_000_000 + i) });
        _ = c.send(fd, req.ptr, req.len, c.MSG_NOSIGNAL);
        peak = @max(peak, b.held());
    }
    for (0..20) |_| {
        sleep(100);
        peak = @max(peak, b.held());
    }
    const began = now();
    var out: Buffer = .empty;
    defer out.deinit(heap);
    const code = request(5_000_000, demo, "gzip", "", &out);
    const delay = num(now() - began) / 1e6;
    print("{d} who don't take their answer: {d:.0} MB at most, running: {}, somebody else gets {d} after {d:.0} ms\n", .{ sockets.items.len, peak, alive(), code, delay });
}

pub fn main(init: std.process.Init.Minimal) !void {
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    a = arena.allocator();
    if (!try opt.parse((try init.args.toSlice(a))[1..])) return;
    why = c.getenv("WHY") != null;
    if (c.curl_global_init(c.CURL_GLOBAL_DEFAULT) != 0) return error.Curl;
    defer c.curl_global_cleanup();
    plain = c.curl_easy_init() orelse return error.Curl;
    defer c.curl_easy_cleanup(plain);
    const mb = fmt("{d}m", .{opt.mb});
    var args: std.ArrayList(S) = .empty;
    try args.appendSlice(a, &.{ "run", "-d", "--name", name, "--cpuset-cpus", "0", "--cpu-period", "80000", "--cpu-quota", "80000", "-m", mb, "--memory-swap", mb, "--ulimit", "nofile=20000:20000", "-p", fmt("127.0.0.1:{d}:8080", .{opt.port}), "-e", "DEMO_VISITORS=1000000", "-e", "DEMO_TRAFFIC_GB=100000", "-e", if (opt.reset) "DEMO_RESET_MINUTES=5" else "DEMO_RESET_MINUTES=50000" });
    var env = std.mem.tokenizeAny(u8, opt.env, " \n\t");
    while (env.next()) |setting| try args.appendSlice(a, &.{ "-e", setting });
    try args.append(a, opt.image);
    const id = try containerId(try docker(args.items));
    defer _ = docker(&.{ "rm", "-f", id }) catch {};
    var b = try Box.open(id);
    const host = try docker(&.{ "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", id });
    var address = std.mem.zeroes(c.struct_sockaddr_in);
    address.sin_family = c.AF_INET;
    address.sin_port = c.htons(8080);
    if (c.inet_pton(c.AF_INET, z(host).ptr, &address.sin_addr) != 1) return error.BadContainerAddress;
    base = fmt("{s}:8080", .{host});
    for (0..300) |_| {
        _ = get("/api/v1/boards") catch {
            sleep(100);
            continue;
        };
        break;
    } else {
        print("{s}\n", .{try docker(&.{ "logs", id })});
        return error.Startup;
    }
    const monitor = try std.Thread.spawn(.{}, Box.fly, .{&b});
    defer {
        b.stop.store(1, .release);
        monitor.join();
    }
    sleep(3000);
    const board = try std.json.parseFromSliceLeaky(struct { cards: []Card }, a, try get(demo), .{ .ignore_unknown_fields = true });
    if (board.cards.len == 0) return error.NoCards;
    print("{s} {s}: {d} MB, {d:.0} s of full speed saved up\nnobody there: {d:.0} MB held ({s})\n", .{ opt.image, opt.env, opt.mb, opt.balance, b.held(), b.each() });
    if (opt.visits > 0) try visit(&b);
    const seq = digits(try get(demo), "\"seq\":", "") orelse 0;
    print("visitors | connected | MB held (each program) | peak MB | change reaches everyone: median, 95%, last ms | missed | ms of processor per change | KB each per change | idle % | seconds left | lost\n", .{});
    {
        var crowd = Crowd{ .multi = c.curl_multi_init() orelse return error.Curl };
        defer crowd.close();
        var counts = std.mem.splitScalar(u8, opt.visitors, ',');
        while (counts.next()) |count| {
            const want = try std.fmt.parseInt(usize, count, 10);
            if (want == 0) return error.NoVisitors;
            if (!try step(&b, &crowd, board.cards, seq, want)) break;
        }
        if (opt.reset and alive()) try reset(&b, &crowd);
    }
    if (opt.stalled > 0 and alive()) try stall(&b, board.cards[0].id, address);
    sleep(200);
}
test "visitor options, budget, and assets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    var args = Options{};
    try std.testing.expect(try args.parse(&.{ "-every", "0.5s", "--balance=0", "-reset", "-idle", "1m20ms", "-env", "X=a=b" }));
    try std.testing.expect(args.every == 500000000 and args.balance == 0 and args.reset and args.idle == 60020000000 and eq(args.env, "X=a=b"));
    try std.testing.expectEqualStrings("10.1.2.3", ip(66051));
    var names: std.ArrayList(S) = .empty;
    try assets(&names, "/assets/a.js /assets/a.js /demo.css", .page);
    try std.testing.expect(names.items.len == 2);
    try std.testing.expectEqual(@as(f64, 3), percentile(&.{ 1000000, 2000000, 3000000 }, 0.95));
}

test "scripts name JS and CSS chunks only once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    var names: std.ArrayList(S) = .empty;
    try assets(&names, "'ui-aBC_0d-1.js' 'small-123.css' 'ui-aBC_0d-1.js' 'app-12345678.css'", .script);
    try std.testing.expectEqual(@as(usize, 2), names.items.len);
    try std.testing.expectEqualStrings("/assets/ui-aBC_0d-1.js", names.items[0]);
    try std.testing.expectEqualStrings("/assets/app-12345678.css", names.items[1]);
}
test "a visitor tracks change latency, sequence numbers and disconnects" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC | c.SOCK_NONBLOCK, 0);
    if (fd < 0) return error.Socket;
    defer _ = c.close(fd);
    var addr = std.mem.zeroes(c.struct_sockaddr_in);
    addr.sin_family = c.AF_INET;
    addr.sin_addr.s_addr = c.htonl(0x7f000001);
    var size: c.socklen_t = @sizeOf(@TypeOf(addr));
    if (c.bind(fd, @ptrCast(&addr), size) != 0 or c.getsockname(fd, @ptrCast(&addr), &size) != 0 or c.listen(fd, 1) != 0) return error.Listen;
    base = fmt("127.0.0.1:{d}", .{c.ntohs(addr.sin_port)});
    if (c.curl_global_init(c.CURL_GLOBAL_DEFAULT) != 0) return error.Curl;
    defer c.curl_global_cleanup();
    var page = Page{ .who = 1, .seq = 7 };
    var samples = [_]Sample{.{ .sent = now() }};
    var crowd = Crowd{ .multi = c.curl_multi_init() orelse return error.Curl, .samples = &samples };
    defer crowd.close();
    try crowd.follow(&page);
    try crowd.wait(50_000_000);
    const client = c.accept(fd, null, null);
    if (client < 0) return error.Accept;
    defer _ = c.close(client);
    var buf: [4096]u8 = undefined;
    const n = c.recv(client, &buf, buf.len, c.MSG_DONTWAIT);
    try std.testing.expect(n > 0);
    const req = buf[0..@intCast(n)];
    try std.testing.expect(std.mem.find(u8, req, "GET /api/v1/events?after=7 ") != null);
    try std.testing.expect(std.mem.find(u8, req, "Fly-Client-IP: 10.0.0.1") != null);
    const response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\nevent: change\nid: 8\ndata: change-1-\n\n";
    try std.testing.expect(c.send(client, response.ptr, response.len, c.MSG_NOSIGNAL) == response.len);
    try crowd.wait(20_000_000);
    try std.testing.expect(crowd.live == 1 and page.seq == 8 and samples[0].arrived.items.len == 1 and crowd.bytes >= response.len);
    _ = c.shutdown(client, c.SHUT_WR);
    try crowd.wait(20_000_000);
    try std.testing.expect(crowd.live == 0 and crowd.lost == 1 and page.retry > 0);
}
test "container ID follows pull output" {
    const id = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    try std.testing.expectEqualStrings(id, try containerId("Pulled image\n" ++ id ++ "\n"));
    try std.testing.expectError(error.InvalidContainerId, containerId("warning: not started"));
    try std.testing.expectError(error.InvalidContainerId, containerId("z" ++ id[1..]));
}
