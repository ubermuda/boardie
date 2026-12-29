//! Every page shows whether something needs attention. The report is shared for ten
//! seconds and owns all of its strings until a reader copies them.
const std = @import("std");
const Io = std.Io;
const Admin = @import("admin.zig").Admin;
const rules = @import("rules.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const S = []const u8;
const gpa = std.heap.smp_allocator;
const size = @import("admin_pages.zig").size;

const Line = struct {
    name: S,
    ok: bool = false,
    text: S,
    more: S = "",
};
const Disk = struct {
    used: i64 = 0,
    free: i64 = 0,
    all: i64 = 0,
    ok: bool = false,
    full: i64 = 0,
    teams: i64 = 0,
    pub fn percent(d: Disk) i64 {
        return @divTrunc(d.used * 100, @max(d.all, 1));
    }
};
pub const Report = struct {
    lines: [2]Line,
    disk: ?Disk,
    pub fn wrong(h: Report) usize {
        var n: usize = 0;
        for (h.lines) |l| if (!l.ok) {
            n += 1;
        };
        if (h.disk) |d| if (!d.ok) {
            n += 1;
        };
        return n;
    }
};

pub const Cache = struct {
    lock: Io.Mutex = .init,
    at: ?i64 = null,
    arena: std.heap.ArenaAllocator = .init(gpa),
    report: Report = undefined,
    ready: Io.Event = .unset,
    checking: ?Io.Future(Database) = null,

    // A database call can be stuck inside a C library. Give the page its answer
    // after three seconds, without starting more probes behind a blocked one.
    fn probe(c: *Cache, a: *Admin) Database {
        if (c.checking) |*pending| {
            if (!c.ready.isSet()) return .{};
            _ = pending.await(a.io);
            c.checking = null;
        }
        c.ready.reset();
        c.checking = a.io.concurrent(database, .{ a, &c.ready }) catch return .{};
        c.ready.waitTimeout(a.io, .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } }) catch return .{};
        const result = c.checking.?.await(a.io);
        c.checking = null;
        return result;
    }

    pub fn look(c: *Cache, a: *Admin, r: R) E!Report {
        c.lock.lockUncancelable(r.io);
        defer c.lock.unlock(r.io);
        if (c.at == null or now(r) - c.at.? > 10000) {
            c.at = null;
            _ = c.arena.reset(.free_all);
            var own: rules.Request = .{ .io = r.io, .a = c.arena.allocator() };
            const site = try boardie(a, &own);
            const db = c.probe(a);
            c.report = .{ .lines = .{ site, try db.line(&own) }, .disk = try disk(a, &own, db.teams) };
            c.at = now(r);
        }
        var report = c.report;
        for (&report.lines) |*line| {
            line.text = try r.a.dupe(u8, line.text);
            line.more = try r.a.dupe(u8, line.more);
        }
        return report;
    }
};
fn now(r: R) i64 {
    return Io.Clock.awake.now(r.io).toMilliseconds();
}

fn boardie(a: *Admin, r: R) E!Line {
    const start = now(r);
    const res = a.fetch.get(r.a, .{ .url = try r.print("{s}/api/v1/session", .{a.config.url}), .limit = 64 << 10, .seconds = 3 }) catch return .{ .name = "Boardie", .text = try r.print("Doesn’t answer at {s}", .{a.config.url}) };
    const failed: Line = .{ .name = "Boardie", .text = try r.print("Answers with an error at {s}", .{a.config.url}) };
    if (res.status != 200) return failed;
    const value = std.json.parseFromSliceLeaky(struct { version: S = "" }, r.a, res.body, .{ .ignore_unknown_fields = true }) catch return failed;
    return .{ .name = "Boardie", .ok = true, .text = try r.print("Answers in {d} ms", .{@max(1, now(r) - start)}), .more = try r.print("Version {s}", .{value.version}) };
}

const Database = struct {
    elapsed: ?i64 = null,
    bytes: ?i64 = null,
    teams: i64 = 0,
    fn line(d: Database, r: R) E!Line {
        const ms = d.elapsed orelse return .{ .name = "Database", .text = "Doesn’t answer" };
        return .{ .name = "Database", .ok = true, .text = try r.print("Answers in {d} ms", .{ms}), .more = if (d.bytes) |n| try size(r, n) else "" };
    }
};

fn database(a: *Admin, ready: *Io.Event) Database {
    defer ready.set(a.io);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var request: rules.Request = .{ .a = arena.allocator(), .io = a.io };
    const r = &request;
    const d = &a.boards.db;
    const start = now(r);
    d.ping(r) catch return .{};
    var result: Database = .{ .elapsed = @max(1, now(r) - start) };
    const c = d.read(r) catch return result;
    defer d.done(r, c);
    result.bytes = c.maybe(r, i64, .{ .sqlite = "SELECT page_count * page_size FROM pragma_page_count, pragma_page_size", .postgres = "SELECT pg_database_size(current_database())" }, .{}) catch null;
    if (a.config.team_files_mb > 0 and a.config.team_text_mb > 0) {
        result.teams = (c.maybe(r, i64, "SELECT count(DISTINCT owner_id) FROM people WHERE removed_at IS NULL AND (password_hash <> '' OR oidc_subject <> '')", .{}) catch null) orelse 0;
    }
    return result;
}

extern fn admin_disk(path: [*:0]const u8, used: *i64, free: *i64) c_int;
fn disk(a: *Admin, r: R, teams: i64) E!?Disk {
    const config = a.config;
    if (std.mem.find(u8, config.files, "://") != null) return null;
    var d: Disk = .{};
    switch (admin_disk(try r.a.dupeSentinel(u8, config.files, 0), &d.used, &d.free)) {
        0 => return null,
        1 => {},
        else => return d,
    }
    d.all = d.used + d.free;
    d.ok = d.free * 100 >= d.all * 10;
    if (config.team_files_mb > 0 and config.team_text_mb > 0) {
        d.teams = teams;
        // Allow the same space again for trash and events.
        d.full = 2 *| d.teams *| (@as(i64, config.team_files_mb) + config.team_text_mb) *| (1 << 20);
    }
    return d;
}
