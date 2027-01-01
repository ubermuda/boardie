//! Finds out about new versions. The server only looks when asked to, or once a day when the person
//! turned that on. The request says nothing about this install.
const std = @import("std");
const Io = std.Io;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const boards = @import("boards.zig");
const Fetch = @import("outside").fetch.Fetch;
const Tx = boards.Tx;
const R = *rules.Request;
const E = rules.Request.Error;

const day = std.time.us_per_day;
/// Clicking again sooner gives the same answer.
const fresh = std.time.us_per_min;

pub const Release = struct { version: []const u8, url: []const u8, notes: []const u8, publishedAt: m.Time };

pub const State = struct {
    daily: bool,
    checked_at: ?m.Time,
    /// Null when nothing has been released, or nobody has asked yet.
    latest: ?Release,
    /// The version the person has seen the message about.
    dismissed: []const u8,
};

pub const View = struct { daily: bool, checkedAt: ?m.Time, latest: ?Release, newer: bool };

/// A message that a newer version is out.
pub const Notice = struct { version: []const u8, url: []const u8 };

pub const Updates = struct {
    b: *boards.Boards,
    fetch: *Fetch,
    url: []const u8,
    /// Empty when it isn't known which release this is based on.
    version: []const u8,
    asking: Io.Mutex = .init,
    /// When GitHub last gave no answer to somebody who wanted to read what is new here.
    failed_at: i64 = 0,
    wake: Io.Event = .unset,

    fn newer(x: *const Updates, latest: ?Release) bool {
        const mine = std.SemanticVersion.parse(x.version) catch return false;
        const last = std.SemanticVersion.parse((latest orelse return false).version) catch return false;
        return last.order(mine) == .gt;
    }

    fn view(x: *const Updates, s: State) View {
        return .{ .daily = s.daily, .checkedAt = s.checked_at, .latest = s.latest, .newer = x.newer(s.latest) };
    }

    fn noticeOf(x: *const Updates, s: State) ?Notice {
        const latest = s.latest orelse return null;
        if (!s.daily or !x.newer(latest) or eql(u8, latest.version, s.dismissed)) return null;
        return .{ .version = latest.version, .url = latest.url };
    }

    fn state(x: *Updates, r: R) E!State {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.knownUpdates(c, r);
    }

    pub fn get(x: *Updates, r: R) E!View {
        return x.view(try x.state(r));
    }

    pub fn notice(x: *Updates, r: R) E!?Notice {
        return x.noticeOf(try x.state(r));
    }

    /// Asks for the latest release. Whoever clicked has seen the answer, so it needs no message.
    pub fn check(x: *Updates, r: R, owner: m.Id, seen: bool) E!View {
        x.asking.lockUncancelable(r.io);
        defer x.asking.unlock(r.io);
        const s = try x.state(r);
        var to: Change = .{ .dismissed = null };
        if (s.checked_at == null or r.now().us - s.checked_at.?.us > fresh) {
            to.checked = .{ .latest = try x.ask(r), .at = r.now() };
            if (seen) if (to.checked.?.latest) |l| {
                to.dismissed = l.version;
            };
        } else if (seen) if (s.latest) |l| {
            to.dismissed = l.version;
        };
        return x.save(r, owner, to);
    }

    /// What is new in the version that runs here, for anybody who uses it. GitHub is only asked when that
    /// isn't known yet, and not again within a minute, whatever it said. It isn't told which version this is.
    pub fn installed(x: *Updates, r: R, owner: m.Id) E!Release {
        if (x.ours((try x.state(r)).latest)) |l| return l;
        x.asking.lockUncancelable(r.io);
        defer x.asking.unlock(r.io);
        const s = try x.state(r);
        if (x.ours(s.latest)) |l| return l;
        const now = r.now();
        if (isRelease(x.version) and (s.checked_at == null or now.us - s.checked_at.?.us > fresh)) {
            if (now.us - x.failed_at < fresh) return r.fail(424, "GitHub can’t be reached. Try again later.", .{});
            const latest = x.ask(r) catch |e| {
                x.failed_at = now.us;
                return e;
            };
            _ = try x.save(r, owner, .{ .checked = .{ .latest = latest, .at = r.now() } });
            if (x.ours(latest)) |l| return l;
        }
        return r.fail(404, "There are no notes for this version.", .{});
    }

    fn ours(x: *const Updates, latest: ?Release) ?Release {
        const l = latest orelse return null;
        return if (eql(u8, l.version, x.version) and l.notes.len > 0) l else null;
    }

    pub fn setDaily(x: *Updates, r: R, owner: m.Id, on: bool) E!View {
        const v = try x.save(r, owner, .{ .daily = on });
        if (on) x.wake.set(r.io);
        return v;
    }

    pub fn dismiss(x: *Updates, r: R, owner: m.Id, version: []const u8) E!void {
        _ = try x.save(r, owner, .{ .dismissed = version });
    }

    const Change = struct {
        daily: ?bool = null,
        checked: ?struct { latest: ?Release, at: m.Time } = null,
        dismissed: ?[]const u8 = null,
    };

    fn save(x: *Updates, r: R, owner: m.Id, to: Change) E!View {
        return x.b.change(r, .{ .owner = owner, .name = "Boardie" }, "", apply, .{ x, to });
    }

    /// Changes what is known, and tells open pages when their message comes or goes.
    fn apply(t: *Tx, x: *const Updates, to: Change) E!View {
        var s = try store.knownUpdates(t.c, t.r);
        const was = x.noticeOf(s);
        if (to.daily) |v| s.daily = v;
        if (to.checked) |v| {
            s.checked_at = v.at;
            s.latest = v.latest;
        }
        if (to.dismissed) |v| s.dismissed = v;
        try store.saveUpdates(t.c, t.r, s);
        const is = x.noticeOf(s);
        const same = if (was != null and is != null) eql(u8, was.?.version, is.?.version) and eql(u8, was.?.url, is.?.url) else was == null and is == null;
        if (!same) {
            var w = t.begin("update.changed");
            w.always = true;
            w.to = &.{t.actor.owner};
            if (is) |n| try w.set("update", t.actor.owner, n) else try w.gone("update", t.actor.owner);
            try w.save();
        }
        return x.view(s);
    }

    fn ask(x: *Updates, r: R) E!?Release {
        const answer = x.fetch.get(r.a, .{ .url = x.url, .accept = "application/vnd.github+json" }) catch |e| {
            std.log.info("looking for a new version failed: {t}", .{e});
            return r.fail(424, "GitHub can’t be reached. Check the server’s internet connection, or try again later.", .{});
        };
        if (answer.status == 404) return null; // nothing has been released
        return read(r, answer.status, answer.body) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            std.log.warn("looking for a new version failed: {t}, status {d}", .{ e, answer.status });
            return r.fail(424, "GitHub gave no useful answer. Try again later.", .{});
        };
    }

    fn read(r: R, status: u16, body: []const u8) !Release {
        if (status != 200) return error.WrongStatus;
        const Given = struct { tag_name: []const u8, html_url: []const u8, body: ?[]const u8 = null, published_at: []const u8 };
        const v = try std.json.parseFromSliceLeaky(Given, r.a, body, .{ .ignore_unknown_fields = true });
        const version = std.mem.cutPrefix(u8, v.tag_name, "v") orelse return error.NotARelease;
        _ = try std.SemanticVersion.parse(version);
        if (!std.mem.startsWith(u8, v.html_url, "https://")) return error.NotARelease;
        // Below this mark GitHub lists every pull request, which is only for its own page.
        const text = v.body orelse "";
        const notes = rules.trim(text[0 .. std.mem.find(u8, text, "<!-- Release notes generated") orelse text.len]);
        return .{ .version = version, .url = v.html_url, .notes = notes, .publishedAt = m.Time.parse(v.published_at) orelse return error.NotARelease };
    }

    /// Looks once a day while that is turned on. After a failure it tries again an hour later.
    pub fn run(x: *Updates, io: Io) void {
        while (true) {
            {
                var arena: std.heap.ArenaAllocator = .init(x.b.hub.gpa);
                defer arena.deinit();
                var r: rules.Request = .{ .io = io, .a = arena.allocator() };
                x.look(&r) catch {};
            }
            x.wake.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(3600), .clock = .awake } }) catch |e| if (e == error.Canceled) return;
            x.wake.reset();
        }
    }

    fn look(x: *Updates, r: R) E!void {
        const s = try x.state(r);
        if (!s.daily or (s.checked_at != null and r.now().us - s.checked_at.?.us < day)) return;
        const owner = owner: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :owner (try store.account(c, r) orelse return).owner;
        };
        _ = try x.check(r, owner, false);
    }
};

/// Whether this version was released, and isn't one that somebody built.
pub fn isRelease(version: []const u8) bool {
    const v = std.SemanticVersion.parse(version) catch return false;
    return v.build == null;
}

test isRelease {
    const t = std.testing;
    for ([_][]const u8{ "0.1.1", "0.2.0-beta.1" }) |v| try t.expect(isRelease(v));
    for ([_][]const u8{ "0.1.1+3", "dev", "" }) |v| try t.expect(!isRelease(v));
    const x: Updates = .{ .b = undefined, .fetch = undefined, .url = "", .version = "0.9.0+3" };
    const latest: Release = .{ .version = "0.10.0", .url = "", .notes = "", .publishedAt = .{ .us = 0 } };
    try t.expect(x.newer(latest));
    for ([_][]const u8{ "0.10.0", "0.11.0", "0.10.0+3", "" }) |v| try t.expect(!(Updates{ .b = undefined, .fetch = undefined, .url = "", .version = v }).newer(latest));
    try t.expect((Updates{ .b = undefined, .fetch = undefined, .url = "", .version = "0.10.0-beta.1" }).newer(latest));
}
