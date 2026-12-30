//! The public demo. Idle connections and live updates share one poll set.
//! Only requests that are ready to read get a worker.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const A = u.A;
const http = @import("http.zig");
const visit = @import("visitors.zig");
const proxy = @import("app.zig");
const App = proxy.App;
const Server = @import("boardie.zig").Server;
const Live = @import("live.zig");
pub const std_options: std.Options = .{ .signal_stack_size = null, .log_level = .info };
var stopping = std.atomic.Value(bool).init(false);
fn stop(_: c_int) callconv(.c) void {
    stopping.store(true, .monotonic);
}

fn leaveRoot(a: A, path: [:0]const u8) !void {
    if (c.geteuid() != 0) return;
    const uid = 65532;
    const dir = std.fs.path.dirname(path) orelse return error.Directory;
    for ([_][:0]const u8{ try a.dupeSentinel(u8, dir, 0), path, try std.fmt.allocPrintSentinel(a, "{s}.new", .{path}, 0) }) |file| {
        if (c.chown(file.ptr, uid, uid) != 0 and c.__errno_location().* != c.ENOENT) return error.Owner;
    }
    if (c.setgroups(0, null) != 0 or c.setgid(uid) != 0 or c.setuid(uid) != 0) return error.Privileges;
}

/// Each visitor who is connected takes one. The usual limit is far lower than what is allowed.
fn manyFiles() void {
    var limit: c.struct_rlimit = undefined;
    if (c.getrlimit(c.RLIMIT_NOFILE, &limit) != 0) return;
    limit.rlim_cur = limit.rlim_max;
    if (c.setrlimit(c.RLIMIT_NOFILE, &limit) != 0) std.log.warn("the limit of open files stays low", .{});
}

/// More than one address can keep busy, with bodies that never end or answers they don't take.
const most_workers = 1000;

fn dispatch(app: *App, fd: c_int, now: i64, polls: *std.ArrayList(c.struct_pollfd)) !void {
    var wait: c_int = 100;
    {
        app.lock.lock();
        defer app.lock.unlock();
        polls.clearRetainingCapacity();
        try polls.append(u.gpa, .{ .fd = fd, .events = c.POLLIN });
        try polls.append(u.gpa, .{ .fd = app.wake, .events = c.POLLIN });
        // Without a worker for them, those who have asked something would only wake this up.
        if (app.workers >= most_workers) wait = 10 else for (app.idle.keys()) |client| try polls.append(u.gpa, .{ .fd = client, .events = c.POLLIN });
        for (app.live.followers.keys()) |client| try polls.append(u.gpa, .{ .fd = client, .events = c.POLLIN });
    }
    if (c.poll(polls.items.ptr, polls.items.len, wait) < 0) {
        if (c.__errno_location().* == c.EINTR) return;
        return error.Poll;
    }
    if (polls.items[1].revents != 0) {
        var n: u64 = 0;
        _ = c.read(app.wake, &n, 8);
    }
    app.lock.lock();
    defer app.lock.unlock();
    for (polls.items[2..]) |p| {
        if (app.idle.get(p.fd)) |idle| {
            if (now >= idle.until) {
                _ = app.idle.swapRemove(p.fd);
                http.close(p.fd);
            } else if (p.revents != 0 and app.workers < most_workers) {
                _ = app.idle.swapRemove(p.fd);
                const worker = std.Thread.spawn(.{ .stack_size = 512 << 10 }, proxy.serve, .{ app, p.fd, idle.peer }) catch {
                    http.close(p.fd);
                    continue;
                };
                app.workers += 1;
                worker.detach();
            }
        } else if (p.revents != 0) app.live.leave(app, p.fd);
    }
    if (polls.items[0].revents != 0) {
        var addr: c.struct_sockaddr_in = .{};
        var len: c.socklen_t = @sizeOf(c.struct_sockaddr_in);
        const client = c.accept4(fd, @ptrCast(&addr), &len, c.SOCK_CLOEXEC);
        if (client >= 0) http.noDelay(client);
        if (client >= 0) proxy.tryIdle(app, client, addr.sin_addr.s_addr) catch http.close(client);
    }
}
fn reset(app: *App, a: A) !void {
    app.lock.lock();
    app.epoch += 1;
    app.ready = false;
    app.lock.unlock();
    while (true) {
        app.lock.lock();
        const busy = app.asking != 0;
        app.lock.unlock();
        if (!busy) break;
        _ = c.usleep(10000);
    }
    try app.board.reset(a);
    app.lock.lock();
    defer app.lock.unlock();
    try app.back(a);
    std.log.info("the board is back as it was, {d} bytes sent this month", .{app.used.bytes});
}

fn run(app: *App) !void {
    const listen = u.env("DEMO_LISTEN", ":8080");
    const fd = try http.listen(listen);
    defer http.close(fd);
    app.wake = c.eventfd(0, c.EFD_NONBLOCK | c.EFD_CLOEXEC);
    if (app.wake < 0) return error.Wake;
    var polls: std.ArrayList(c.struct_pollfd) = .empty;
    defer polls.deinit(u.gpa);
    const every: i64 = @intCast(60 * u.number("DEMO_RESET_MINUTES", 60));
    var hour = @divFloor(u.now(), every);
    var saved = u.millis();
    var tick: i64 = 0;
    const listener = try std.Thread.spawn(.{}, Live.run, .{app});
    listener.detach();
    std.log.info("the demo is ready at {s}", .{listen});
    var arena = std.heap.ArenaAllocator.init(u.gpa);
    defer arena.deinit();
    defer app.save(arena.allocator()) catch |err| std.log.err("saving failed: {t}", .{err});
    while (!stopping.load(.monotonic)) {
        if (!app.board.alive()) return error.ChildStopped;
        const now = u.millis();
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const current = @divFloor(u.now(), every);
        if (current != hour) {
            try reset(app, a);
            hour = current;
        }
        if (now - saved >= 30000) {
            app.save(a) catch |err| std.log.warn("saving failed: {t}", .{err});
            saved = now;
        }
        if (now - tick >= 1000) {
            app.lock.lock();
            defer app.lock.unlock();
            app.used.roll(u.now());
            try app.live.tick(app, a);
            tick = now;
        }
        try dispatch(app, fd, now, &polls);
    }
}
pub fn main(init: std.process.Init.Minimal) !void {
    const a = u.gpa;
    const visitors = u.env("DEMO_VISITORS_FILE", "/data/visitors.json");
    const args = try init.args.toSlice(a);
    if (args.len > 1 and u.eq(args[1], "visitors")) {
        var people = try visit.Visitors.init(a, visitors, true);
        const text = try people.show(a);
        if (c.write(1, text.ptr, text.len) != text.len) return error.Write;
        return;
    }
    const traffic = u.env("DEMO_TRAFFIC_FILE", "/data/traffic.json");
    try leaveRoot(a, traffic);
    manyFiles();
    _ = c.signal(c.SIGTERM, stop);
    _ = c.signal(c.SIGINT, stop);
    const app = try a.create(App);
    app.* = .{
        .board = .{ .dir = u.env("DEMO_DIR", "/tmp/boardie") },
        .guests = undefined,
        .people = try visit.Visitors.init(a, visitors, false),
        .used = try .init(a, traffic, @as(f64, @floatFromInt(u.number("DEMO_TRAFFIC_CENTS", 200))) / 100),
        .visitors = u.number("DEMO_VISITORS", 200),
        .home = u.env("DEMO_HOME", ""),
        .also = u.env("DEMO_ALSO", ""),
        .uncounted = u.env("DEMO_UNCOUNTED", ""),
    };
    defer app.board.stop() catch |err| std.log.err("stopping failed: {t}", .{err});
    var init_memory = std.heap.ArenaAllocator.init(a);
    try app.board.prepare(init_memory.allocator());
    app.guests = .init(app.board.all);
    try run(app);
}
test {
    _ = @import("tests.zig");
}
