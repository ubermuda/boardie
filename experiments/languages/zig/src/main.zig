//! The core of Boardie's server in Zig: boards, cards, what is on them, and live updates, for the
//! same database, API, and web app as the Go server. An experiment, see ../../README.md.
const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const Room = @import("room.zig");
const lanes = @import("lanes.zig");
const live = @import("live.zig");
const following = @import("stream.zig");
const Stream = following.Stream;
const boards = @import("boards.zig");
const web = @import("web.zig");
const cdn = @import("cdn.zig");
const network = @import("network.zig");
const postgres = @import("postgres.zig");
const sqlite = @import("sqlite.zig");
const migrate = @import("migrate.zig");
const access = @import("access.zig");
const browsers = @import("browsers.zig");
const signs = @import("signs.zig");
const signin = @import("signin.zig");
const people = @import("people.zig");
const exporting = @import("export.zig");
const oidc = @import("oidc.zig");
const oauth = @import("oauth.zig");
const mcp = @import("mcp.zig");
const upload = @import("upload.zig");
const Body = @import("body.zig").Body;
const image = @import("image.zig");
const Patient = @import("patient.zig").Patient;
const lobby = @import("lobby.zig");
const Connection = lobby.Connection;
const Spares = @import("spares.zig");
const updates = @import("updates.zig");
const beta = @import("beta.zig");
const storage = @import("storage.zig");
const reference = @import("reference.zig");
const Mailer = @import("mail.zig").Mailer;
const Files = @import("files.zig").Files;
const Attachments = @import("attachments.zig").Attachments;
const disposition = @import("attachments.zig").disposition;
const Fetch = @import("fetch.zig").Fetch;
const build = @import("build_options");
const Config = @import("config.zig").Config;
const Limit = @import("limits.zig").Limit;
const Request = rules.Request;
const E = Request.Error;
const Tx = boards.Tx;

pub const version = build.version;
const max_body = 1 << 20;
/// Nobody needs more than this to sign in, and it is all that somebody unknown may send.
const max_unknown_body = lobby.max_small;
/// A file that agents send as text has to fit too, and what is around it.
const max_message = mcp.max_file * 4 / 3 + (256 << 10);
/// What large requests may take together while they come in. There is more for what is made of them.
const max_held = 96 << 20;
/// The most of that for one person with their agents, and how many large requests they may send at once.
const max_held_each = max_held / 4;
const max_large_each = 32;
/// Large requests of everybody. The other threads are for the rest, which never keeps one waiting.
const max_large = max_threads * 3 / 4;
/// How long a large request waits for others, in ms.
pub const patience = 15_000;
/// What all requests that are being answered may take in memory.
const max_made = 192 << 20;
/// Requests that are being answered at a time. Connections that wait have no thread, see lobby.zig.
pub const max_threads = 256;
/// Up to here, a thread waits a little for the next request itself, which is faster.
const relaxed = 64;
const max_waiting = 10_000;
const max_streams = 10_000;

/// Who a request comes from.
pub const Visitor = struct {
    actor: ?boards.Actor = null,
    /// Who is at the browser. Agents and scripts don't have it.
    person: ?store.Person = null,
    /// Who the browser remembers where everybody has to sign in, when they have no way to yet. All
    /// they can do is add one.
    known: ?store.Person = null,
    /// Whether it came without a key. Only then the next one says something.
    browser: bool = false,
    /// Why the visit doesn't count as local.
    not_local: ?network.Reason = null,
    /// A key was refused, for the reason that is in the request.
    failed: bool = false,
    how: enum { nobody, key, session } = .nobody,
    /// Set for somebody whose team is paused. Then there is no actor and no person, so that nothing works for
    /// them but what works for everybody.
    paused: ?store.Pause = null,

    /// That person. They can still get their data.
    held: ?store.Person = null,

    /// Whether the same access still holds.
    pub fn holds(v: Visitor, now: Visitor) bool {
        if (v.held) |p| {
            const same = if (now.person) |x| x else if (now.held) |x| x else return false;
            return eql(u8, p.ref.id, same.ref.id);
        }
        return now.actor != null and v.how == now.how and eql(u8, v.actor.?.person, now.actor.?.person);
    }
};

const Session = struct {
    /// Several teams use this server, and nobody sees anything of another one.
    teams: ?bool = null,
    /// How many people everybody on a team can invite, and how many can be on a board, if there is a limit.
    invitesEach: ?u32 = null,
    boardPeople: ?u32 = null,
    state: enum { setup, @"signed-out", who, paused, open } = .@"signed-out",
    paused: ?store.Pause = null,
    person: ?Me = null,
    people: ?[]const Who = null,
    picks: ?bool = null,
    readOnly: ?bool = null,
    version: []const u8 = version,
    released: bool,
    commit: ?[]const u8 = null,
    oidcName: ?[]const u8 = null,
    oidcLinked: ?bool = null,
    canEmail: bool,
    maxUploadMb: u32,
    askLocal: ?bool = null,
    /// Tells an install from before there were people from one that was just set up.
    hadBoards: ?bool = null,
    canSkip: ?bool = null,
    notLocal: ?network.Reason = null,
    noPassword: ?bool = null,
    /// Who this browser remembers, when they have to add an email and password to get in.
    known: ?Me = null,
    /// Names of those who ask the owner to be trusted.
    asks: ?[]const []const u8 = null,
    /// What people agree to before they come in, and whether they haven't agreed to this version yet.
    terms: ?struct { version: []const u8, url: []const u8, privacy: []const u8, changed: ?bool = null } = null,
    update: ?updates.Notice = null,

    /// What somebody knows about themselves.
    const Me = struct { id: m.Id, name: []const u8, color: []const u8, picture: ?[]const u8, owner: bool, named: bool, hasPassword: bool, trusted: bool, asked: ?store.Browser.State, recap: bool };
    /// Somebody to pick on the local network.
    const Who = struct { id: m.Id, name: []const u8, color: []const u8, picture: ?[]const u8, named: bool, locked: bool, oidc: ?bool };
};

/// What a request says, copied from the connection.
pub const Headers = struct {
    authorization: []const u8 = "",
    cookie: []const u8 = "",
    @"accept-encoding": []const u8 = "",
    @"last-event-id": []const u8 = "",
    @"sec-fetch-site": []const u8 = "",
    origin: []const u8 = "",
    host: []const u8 = "",
    @"content-type": []const u8 = "",
    accept: []const u8 = "",
    @"x-forwarded-for": []const u8 = "",
    @"x-real-ip": []const u8 = "",
    forwarded: []const u8 = "",
    @"x-forwarded-host": []const u8 = "",
    @"x-forwarded-proto": []const u8 = "",
    @"cf-connecting-ip": []const u8 = "",
    via: []const u8 = "",
    @"boardie-client": []const u8 = "",
    @"user-agent": []const u8 = "",
    range: []const u8 = "",
    @"if-none-match": []const u8 = "",
    @"if-range": []const u8 = "",
    @"mcp-protocol-version": []const u8 = "",
    @"mcp-method": []const u8 = "",
    @"mcp-name": []const u8 = "",

    fn read(a: Allocator, request: *const std.http.Server.Request) Allocator.Error!Headers {
        const names = @typeInfo(Headers).@"struct".field_names;
        // They are counted first, so that many small ones don't take much more than they are long.
        var sizes: [names.len]usize = @splat(0);
        var lines = std.mem.splitSequence(u8, request.head_buffer, "\r\n");
        _ = lines.first();
        const all = lines;
        while (lines.next()) |line| inline for (names, &sizes) |name, *size| {
            if (of(line, name)) |x| size.* += x.len + 2;
        };
        var lists: [names.len]std.ArrayList(u8) = undefined;
        for (&lists, sizes) |*list, size| list.* = try .initCapacity(a, size);
        lines = all;
        while (lines.next()) |line| inline for (names, &lists) |name, *list| {
            if (of(line, name)) |x| {
                // A header that comes twice is one list.
                if (list.items.len > 0) list.appendSliceAssumeCapacity(if (comptime eql(u8, name, "cookie")) "; " else ",");
                list.appendSliceAssumeCapacity(x);
            }
        };
        var h: Headers = undefined;
        inline for (names, lists) |name, list| @field(h, name) = list.items;
        return h;
    }

    /// What a line says, if it is the header with that name.
    pub fn of(line: []const u8, name: []const u8) ?[]const u8 {
        if (line.len <= name.len or line[name.len] != ':' or !std.ascii.eqlIgnoreCase(line[0..name.len], name)) return null;
        return std.mem.trim(u8, line[name.len + 1 ..], " \t");
    }

    pub fn copy(h: Headers, a: Allocator) Allocator.Error!Headers {
        var out: Headers = undefined;
        inline for (@typeInfo(Headers).@"struct".field_names) |name| @field(out, name) = try a.dupe(u8, @field(h, name));
        return out;
    }

    fn cookieNamed(h: Headers, name: []const u8) []const u8 {
        var it = std.mem.splitScalar(u8, h.cookie, ';');
        while (it.next()) |c| {
            const x = std.mem.trim(u8, c, " ");
            if (x.len > name.len and x[name.len] == '=' and std.mem.startsWith(u8, x, name)) return x[name.len + 1 ..];
        }
        return "";
    }

    /// The key or token that came with it.
    pub fn bearer(h: Headers) []const u8 {
        const at = std.mem.findScalar(u8, h.authorization, ' ') orelse return "";
        return if (std.ascii.eqlIgnoreCase(h.authorization[0..at], "bearer")) rules.trim(h.authorization[at..]) else "";
    }

    pub fn visit(h: Headers, peer: network.Address) network.Visit {
        const forwarded = h.@"x-forwarded-for".len + h.@"x-real-ip".len + h.forwarded.len + h.@"x-forwarded-host".len +
            h.@"x-forwarded-proto".len + h.@"cf-connecting-ip".len + h.via.len > 0;
        return .{ .peer = peer, .host = h.host, .forwarded_for = h.@"x-forwarded-for", .forwarded = forwarded };
    }

    /// Whether another website made a browser send this. Those can't use its session or its place
    /// on the network.
    fn foreign(h: Headers, method: []const u8) bool {
        if (eql(u8, method, "GET") or eql(u8, method, "HEAD") or eql(u8, method, "OPTIONS")) return false;
        const site = h.@"sec-fetch-site";
        if (site.len > 0) return !eql(u8, site, "same-origin") and !eql(u8, site, "none");
        if (h.origin.len == 0) return false;
        const at = std.mem.find(u8, h.origin, "://") orelse return true;
        return !eql(u8, h.origin[at + 3 ..], h.host);
    }
};

/// Memory that has a limit for everybody together. A few very large boards at once could otherwise take
/// all there is, and the system would end the server.
const Counted = struct {
    gpa: Allocator,
    io: Io,
    size: std.atomic.Value(usize) = .init(0),
    /// Pieces that were given back, by size, for whoever needs one next. Giving them back to the system
    /// each time makes every processor forget where memory is, which took a third of the speed. These are
    /// not in the size.
    kept: [shelves]?*Piece = @splat(null),
    kept_size: usize = 0,
    lock: Io.Mutex = .init,

    const Piece = struct { next: ?*Piece };
    const smallest = 64 << 10;
    const shelves = 5;
    const largest = smallest << (shelves - 1);
    const most_kept = 4 << 20;
    const page: std.mem.Alignment = .fromByteUnits(4096);

    pub fn allocator(x: *Counted) Allocator {
        return .{ .ptr = x, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// The shelf for pieces of this size, if it has one.
    fn shelf(len: usize, alignment: std.mem.Alignment) ?usize {
        if (len <= smallest / 2 or len > largest or alignment.compare(.gt, page)) return null;
        return std.math.log2_int_ceil(usize, @max(len, smallest)) - std.math.log2_int(usize, smallest);
    }

    /// What a piece takes: all of it when it comes from a shelf.
    fn whole(len: usize, alignment: std.mem.Alignment) usize {
        return if (shelf(len, alignment)) |n| @as(usize, smallest) << @intCast(n) else len;
    }

    fn grow(x: *Counted, by: usize) bool {
        if (x.size.fetchAdd(by, .monotonic) + by <= max_made) return true;
        _ = x.size.fetchSub(by, .monotonic);
        return false;
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, at: usize) ?[*]u8 {
        const x: *Counted = @ptrCast(@alignCast(ptr));
        const size = whole(len, alignment);
        if (!x.grow(size)) return null;
        const n = shelf(len, alignment);
        if (n) |i| {
            x.lock.lockUncancelable(x.io);
            defer x.lock.unlock(x.io);
            if (x.kept[i]) |k| {
                x.kept[i] = k.next;
                x.kept_size -= size;
                return @ptrCast(k);
            }
        }
        return x.gpa.rawAlloc(size, if (n != null) page else alignment, at) orelse {
            _ = x.size.fetchSub(size, .monotonic);
            return null;
        };
    }

    fn resize(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) bool {
        const x: *Counted = @ptrCast(@alignCast(ptr));
        const n = shelf(memory.len, alignment);
        if (n != null or shelf(len, alignment) != null) return n == shelf(len, alignment);
        if (len > memory.len and !x.grow(len - memory.len)) return false;
        const done = x.gpa.rawResize(memory, alignment, len, at);
        if (done == (len < memory.len)) _ = x.size.fetchSub(if (done) memory.len - len else len -| memory.len, .monotonic);
        return done;
    }

    fn remap(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) ?[*]u8 {
        const x: *Counted = @ptrCast(@alignCast(ptr));
        const n = shelf(memory.len, alignment);
        if (n != null or shelf(len, alignment) != null) return if (n == shelf(len, alignment)) memory.ptr else null;
        if (len > memory.len and !x.grow(len - memory.len)) return null;
        const done = x.gpa.rawRemap(memory, alignment, len, at);
        if ((done != null) == (len < memory.len)) _ = x.size.fetchSub(if (done != null) memory.len - len else len -| memory.len, .monotonic);
        return done;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, at: usize) void {
        const x: *Counted = @ptrCast(@alignCast(ptr));
        const size = whole(memory.len, alignment);
        defer _ = x.size.fetchSub(size, .monotonic);
        const i = shelf(memory.len, alignment) orelse return x.gpa.rawFree(memory, alignment, at);
        {
            x.lock.lockUncancelable(x.io);
            defer x.lock.unlock(x.io);
            if (x.kept_size + size <= most_kept) {
                const k: *Piece = @ptrCast(@alignCast(memory.ptr));
                k.next = x.kept[i];
                x.kept[i] = k;
                x.kept_size += size;
                return;
            }
        }
        x.gpa.rawFree(memory.ptr[0..size], page, at);
    }

    fn deinit(x: *Counted) void {
        for (&x.kept, 0..) |*first, i| while (first.*) |k| {
            first.* = k.next;
            const all: [*]u8 = @ptrCast(k);
            x.gpa.rawFree(all[0 .. @as(usize, smallest) << @intCast(i)], page, @returnAddress());
        };
    }

    test Counted {
        const t = std.testing;
        var x: Counted = .{ .gpa = t.allocator, .io = t.io };
        defer x.deinit();
        const a = x.allocator();
        for ([_]usize{ 5000, 40_000, 300_000, 3_000_000 }) |n| {
            var list: std.ArrayList(u8) = .empty;
            for (0..n) |i| try list.append(a, @truncate(i));
            for (list.items, 0..) |b, i| try t.expectEqual(@as(u8, @truncate(i)), b);
            try t.expectEqual(whole(list.capacity, .@"1"), x.size.load(.monotonic));
            list.shrinkAndFree(a, 10);
            try t.expectEqual(list.capacity, x.size.load(.monotonic));
            try t.expectError(error.OutOfMemory, a.alloc(u8, max_made));
            list.deinit(a);
            try t.expectEqual(0, x.size.load(.monotonic));
        }
        // The same piece again, also for something smaller, and never more than the limit.
        const one = try a.alloc(u8, 100_000);
        const first = one.ptr;
        a.free(one);
        const again = try a.alloc(u8, 70_000);
        try t.expectEqual(first, again.ptr);
        a.free(again);
        var many: [40][]u8 = undefined;
        for (&many) |*p| p.* = try a.alloc(u8, 1 << 20);
        for (many) |p| a.free(p);
        try t.expect(x.kept_size <= most_kept);
        try t.expectEqual(0, x.size.load(.monotonic));
    }
};

pub const Reply = struct {
    status: u16 = 200,
    kind: []const u8 = "",
    body: []const u8 = "",
    seq: i64 = 0,
    file: ?File = null,
    /// The body, when it is always the same.
    kept: ?*const Kept = null,
};

/// An answer that stays where it is as long as the server runs. So nobody has to copy or compress it,
/// and a crowd that asks for it can't keep the server busy.
const Kept = struct { plain: []const u8 = "", compressed: []const u8 = "" };

/// What compressing needs: too much to get and give back for every answer when many come at once.
const Zip = struct {
    const flate = std.compress.flate;
    state: flate.Compress,
    window: [flate.max_window_len]u8,

    /// Not inlined, because starting takes 224 KB of stack, which would stay with every connection.
    noinline fn run(z: *Zip, out: *Io.Writer, body: []const u8) !void {
        z.state = try .init(out, &z.window, .gzip, .level_4);
        try z.state.writer.writeAll(body);
        try z.state.finish();
    }
};

/// A file to send, which is closed after that.
const File = struct { from: Io.File, about: m.Attachment, small: bool };

pub const Route = enum {
    @"GET /session",
    @"POST /session",
    @"DELETE /session",
    @"POST /setup",
    @"POST /setup/skip",
    @"PUT /password",
    @"POST /password",
    @"POST /password/forgot",
    @"POST /password/reset",
    @"GET /people",
    @"POST /people",
    @"POST /people/*/pick",
    @"POST /people/*/invite",
    @"GET /people/*/picture/*",
    @"DELETE /people/*",
    @"PATCH /me",
    @"POST /me/picture/gravatar",
    @"DELETE /me/picture",
    @"POST /me/ask",
    @"GET /people/asks",
    @"POST /people/asks/*",
    @"POST /invites",
    @"GET /invites/*",
    @"POST /invites/*/join",
    @"PUT /boards/*/people/*",
    @"DELETE /boards/*/people/*",
    @"POST /oidc/start",
    @"DELETE /oidc",
    @"GET /approvals/*",
    @"POST /approvals/*",
    @"GET /settings/sign-in",
    @"PATCH /settings/sign-in",
    @"GET /agents",
    @"POST /agents",
    @"PATCH /agents/*",
    @"DELETE /agents/*",
    @"POST /boards",
    @"POST /boards/*/archive",
    @"POST /boards/*/restore",
    @"DELETE /boards/*",
    @"GET /boards",
    @"GET /boards/*",
    @"GET /boards/*/activity",
    @"GET /cards",
    @"GET /cards/assigned",
    @"GET /cards/*",
    @"GET /cards/*/history",
    @"PATCH /boards/*",
    @"POST /boards/*/activity/seen",
    @"POST /boards/*/lists",
    @"PATCH /lists/*",
    @"POST /lists/*/move",
    @"POST /lists/*/archive",
    @"POST /lists/*/restore",
    @"GET /lists/*/cards",
    @"POST /lists/*/cards",
    @"PATCH /cards",
    @"PATCH /cards/*",
    @"POST /cards/*/move",
    @"POST /cards/*/working",
    @"DELETE /cards/*/working",
    @"POST /cards/*/archive",
    @"POST /cards/*/restore",
    @"DELETE /cards/*",
    @"DELETE /lists/*",
    @"GET /history/*/description",
    @"POST /history/*/restore",
    @"GET /archive",
    @"POST /cards/*/checklists",
    @"PATCH /checklists/*",
    @"DELETE /checklists/*",
    @"POST /checklists/*/items",
    @"PATCH /items/*",
    @"DELETE /items/*",
    @"POST /cards/*/links",
    @"POST /cards/*/links/title",
    @"DELETE /links/*",
    @"POST /cards/*/comments",
    @"GET /seats",
    @"POST /waiting",
    @"POST /waiting/confirm",
    @"POST /waiting/leave",
    @"DELETE /invites/*",
    @"POST /me/terms",
    @"GET /me/export",
    @"GET /me/leaving",
    @"POST /me/delete",
    @"GET /updates",
    @"PATCH /updates",
    @"POST /updates/check",
    @"POST /updates/dismiss",
    @"GET /attachments/*/file",
    @"GET /attachments/*/preview",
    @"DELETE /attachments/*",
    @"PATCH /comments/*",
    @"DELETE /comments/*",

    /// Works without signing in.
    fn public(route: Route) bool {
        return switch (route) {
            .@"GET /session",
            .@"POST /session",
            .@"DELETE /session",
            .@"POST /setup",
            .@"POST /setup/skip",
            .@"POST /people",
            .@"POST /people/*/pick",
            .@"GET /people/*/picture/*",
            .@"GET /invites/*",
            .@"GET /seats",
            .@"POST /waiting",
            .@"POST /waiting/confirm",
            .@"POST /waiting/leave",
            .@"DELETE /invites/*",
            .@"POST /invites/*/join",
            .@"POST /oidc/start",
            .@"POST /password/forgot",
            .@"POST /password/reset",
            => true,
            else => false,
        };
    }

    /// Is about the install itself: setting it up, the local network, and new versions. With several teams it
    /// is nobody's who signs in, so none of these are there then.
    pub fn ofInstall(route: Route) bool {
        return switch (route) {
            .@"POST /setup",
            .@"POST /setup/skip",
            .@"POST /people",
            .@"POST /people/*/pick",
            .@"POST /me/ask",
            .@"GET /people/asks",
            .@"POST /people/asks/*",
            .@"PATCH /settings/sign-in",
            .@"GET /updates",
            .@"PATCH /updates",
            .@"POST /updates/check",
            .@"POST /updates/dismiss",
            => true,
            else => false,
        };
    }

    /// Also works for somebody the browser remembers, who has no way to sign in.
    fn forKnown(route: Route) bool {
        return route == .@"PUT /password" or route == .@"POST /me/ask";
    }

    /// Whether the first thing in a path, or the second, has to be an ID. Boards and cards can also be
    /// named by their code.
    fn needsId(route: Route) [2]bool {
        const name = @tagName(route);
        const from = std.mem.findScalar(u8, name, '/').?;
        const first = std.mem.findScalar(u8, name, '*') != null and for ([_][]const u8{ "/boards/", "/cards/", "/approvals/", "/invites/" }) |x| {
            if (std.mem.startsWith(u8, name[from..], x)) break false;
        } else true;
        return .{ first, std.mem.endsWith(u8, name, "/people/*") and std.mem.count(u8, name, "*") == 2 };
    }

    /// The route of a call in the description of the API, such as get and /api/v1/boards/{id}.
    pub fn described(a: Allocator, method: []const u8, path: []const u8) Allocator.Error!?Route {
        var name: std.ArrayList(u8) = .empty;
        try name.print(a, "{s} ", .{try std.ascii.allocUpperString(a, method)});
        var in = false;
        for (std.mem.cutPrefix(u8, path, "/api/v1") orelse path) |c| {
            if (c == '{') try name.append(a, '*');
            if (c == '{' or c == '}') in = c == '{' else if (!in) try name.append(a, c);
        }
        return std.meta.stringToEnum(Route, name.items);
    }

    const Found = struct { route: ?Route = null, id: []const u8 = "", second: []const u8 = "" };

    /// The route of a path, and what is in it in the places of the stars.
    fn find(method: []const u8, path: []const u8) Found {
        if (path.len < 2 or path[0] != '/') return .{};
        var parts: [5][]const u8 = undefined;
        var n: usize = 0;
        var it = std.mem.splitScalar(u8, path[1..], '/');
        while (it.next()) |x| : (n += 1) {
            if (n == parts.len) return .{};
            parts[n] = x;
        }
        // What has a name of its own comes before what has an ID there.
        for ([_][5]bool{ @splat(false), .{ false, false, true, false, false }, .{ false, true, false, false, false }, .{ false, true, false, true, false } }) |stars| {
            var b: [64]u8 = undefined;
            var w: Io.Writer = .fixed(&b);
            w.writeAll(method) catch return .{};
            w.writeByte(' ') catch return .{};
            for (parts[0..n], stars[0..n]) |x, star| w.print("/{s}", .{if (star) "*" else x}) catch break;
            if (std.meta.stringToEnum(Route, w.buffered())) |route| return .{ .route = route, .id = if (stars[1] and n > 1) parts[1] else if (stars[2] and n > 2) parts[2] else "", .second = if (stars[3] and n > 3) parts[3] else "" };
        }
        return .{};
    }
};

pub const Query = struct {
    text: []const u8,

    pub fn next(q: *Query, a: Allocator) Allocator.Error!?[2][]const u8 {
        while (q.text.len > 0) {
            const end = std.mem.findScalar(u8, q.text, '&') orelse q.text.len;
            const pair = q.text[0..end];
            q.text = q.text[@min(end + 1, q.text.len)..];
            if (pair.len == 0) continue;
            const eq = std.mem.findScalar(u8, pair, '=') orelse pair.len;
            return .{ try decode(a, pair[0..eq]), try decode(a, pair[@min(eq + 1, pair.len)..]) };
        }
        return null;
    }

    fn decode(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
        const out = try a.dupe(u8, s);
        std.mem.replaceScalar(u8, out, '+', ' ');
        return std.Uri.percentDecodeInPlace(out);
    }

    pub fn get(q: Query, a: Allocator, name: []const u8) Allocator.Error![]const u8 {
        var it = q;
        while (try it.next(a)) |p| if (eql(u8, p[0], name)) return p[1];
        return "";
    }

    fn truth(q: Query, r: *Request, comptime name: []const u8) E!bool {
        const s = try q.get(r.a, name);
        const yes: std.StaticStringMap(bool) = .initComptime(.{ .{ "", false }, .{ "1", true }, .{ "t", true }, .{ "T", true }, .{ "true", true }, .{ "TRUE", true }, .{ "True", true }, .{ "0", false }, .{ "f", false }, .{ "F", false }, .{ "false", false }, .{ "FALSE", false }, .{ "False", false } });
        return yes.get(s) orelse r.unfit(422, "invalid " ++ name);
    }

    fn number(q: Query, r: *Request, comptime name: []const u8) E!i64 {
        const s = try q.get(r.a, name);
        if (s.len == 0) return 0;
        const n = std.fmt.parseInt(i64, s, 10) catch return r.unfit(422, "invalid " ++ name);
        return if (n < 0) r.unfit(422, "expected number >= 0") else n;
    }
};

/// One call of the API, and who makes it.
pub const Call = struct {
    app: *App,
    r: *Request,
    h: Headers,
    visit: network.Visit,
    v: Visitor,
    q: Query,
    body: []const u8,

    pub fn take(c: *const Call, comptime T: type) E!T {
        return App.take(T, c.r, c.body);
    }

    pub fn session(c: *const Call) []const u8 {
        return c.h.cookieNamed(c.app.cookie);
    }

    pub fn keep(c: *const Call, name: []const u8, value: []const u8, seconds: u32) E!void {
        return c.app.giveCookie(c.r, name, value, seconds);
    }

    /// What attempts are counted by, such as guesses of a password: the person who signed in, or else the
    /// address.
    pub fn attempts(c: *const Call) E![]const u8 {
        if (c.v.person) |p| if (p.canSignIn()) {
            c.r.familiar = p.ref.id;
            return c.r.print("person {s}", .{p.ref.id});
        };
        return c.app.attemptsOf(c.r, c.h, c.visit);
    }

    /// What events that come of this are marked with.
    fn client(c: *const Call) []const u8 {
        return if (c.h.@"boardie-client".len <= 64) c.h.@"boardie-client" else "";
    }

    pub fn save(c: *const Call, comptime f: anytype, args: anytype) E!Reply {
        const v = try c.app.boards.change(c.r, c.v.actor.?, c.client(), f, args);
        return if (@TypeOf(v) == void) .{ .status = 204 } else json(c.r, v);
    }
};

pub fn json(r: *Request, v: anytype) E!Reply {
    return .{ .kind = "application/json", .body = try rules.json(r.a, v) };
}

pub const App = struct {
    io: Io,
    gpa: Allocator,
    config: Config,
    cookie: []const u8,
    known_cookie: []const u8,
    network: network.Network,
    boards: boards.Boards,
    access: access.Access,
    beta: beta.Beta,
    requests: Limit,
    guesses: Limit,
    arrivals: Limit,
    trips: Limit,
    /// Everything of one person, with their browsers and agents.
    persons: Limit,
    /// Agents that ask to connect. Anyone can, and only so many of those are kept until a person answers.
    askers: Limit,
    /// For the waiting list.
    sign_ups: Limit,
    /// Those who delete their account.
    leavers: Limit,
    exports: exporting.Exports = .{},
    /// What the Go server signed the tokens of approved agents with.
    oauth_secret: [32]u8 = undefined,
    attachments: Attachments,
    fetch: Fetch,
    updates: updates.Updates,
    mailer: ?Mailer,
    /// When each person was last sent an email for a new password.
    mailed: std.StringHashMapUnmanaged(i64) = .empty,
    mailing: Io.Mutex = .init,
    /// Work that nobody waits for.
    behind: Io.Group = .init,
    web: web.Web,
    /// The API reference, for people and for programs, made when somebody first asks for it.
    reference_page: Kept = .{},
    reference_file: Kept = .{},
    reference_lock: Io.Mutex = .init,
    /// As many answers are compressed at once. Those that aren't in use are the first of these.
    zips: [4]?*Zip = @splat(null),
    zips_len: usize = 4,
    zips_lock: Io.Mutex = .init,
    zips_free: Io.Semaphore = .{ .permits = 4 },
    streams: *following.Streams = undefined,
    lobby: *lobby.Lobby = undefined,
    /// How long a stream says nothing at most. Access is checked again then too.
    heartbeat: Io.Duration = .fromSeconds(15),
    /// Requests that are being answered, not counting streams.
    busy: std.atomic.Value(u32) = .init(0),
    stopping: std.atomic.Value(bool) = .init(false),
    /// Threads that answer requests.
    open: std.atomic.Value(u32) = .init(0),
    spares: Spares = .{},
    /// Bytes of large requests and answers that are on their way.
    held: std.atomic.Value(usize) = .init(0),
    /// Who sends large requests, by the ID of the person.
    large: std.AutoHashMapUnmanaged([36]u8, Large) = .empty,
    large_lock: Io.Mutex = .init,
    larges: u32 = 0,
    lanes: lanes.Lanes,
    /// Whether a request that takes very much memory is being answered. Only one may at a time.
    big: std.atomic.Value(bool) = .init(false),
    /// Where requests get their memory.
    made: Counted,
    streams_most: usize = max_streams,

    /// Memory of earlier requests, for the next ones.
    arenas: [4]Room = undefined,
    arenas_len: usize = 0,
    arenas_lock: Io.Mutex = .init,

    /// Opens the database, brings it up to date, and gets everything ready.
    pub fn init(a: Allocator, gpa: Allocator, io: Io, config: Config, env: *const std.process.Environ.Map) !*App {
        const app = try a.create(App);
        const started = Io.Clock.real.now(io).toSeconds();
        app.* = .{
            .io = io,
            .gpa = gpa,
            .made = .{ .gpa = gpa, .io = io },
            .config = config,
            .cookie = if (config.https) "__Host-boardie" else "boardie",
            .known_cookie = if (config.https) "__Host-boardie-known" else "boardie-known",
            .network = .{
                .https = config.https,
                .host = config.host,
                .hostname = config.hostname,
                .proxies = config.proxies,
                .gateways = if (config.only_local) &.{} else try network.gateways(a, io),
            },
            .boards = .{ .db = undefined, .hub = try .init(gpa), .most_people = config.board_people },
            .access = undefined,
            .beta = .{ .b = &app.boards, .teams = config.teams, .each = config.beta_invites_each },
            .attachments = undefined,
            .updates = undefined,
            .mailer = if (config.smtp) |smtp| .{ .smtp = smtp, .home = config.url, .host = config.hostname } else null,
            .requests = .{ .start = started, .gpa = gpa, .most = config.requests },
            .guesses = .{ .start = started, .gpa = gpa, .most = 10 },
            .arrivals = .{ .start = started, .gpa = gpa, .most = 10 },
            .trips = .{ .start = started, .gpa = gpa, .most = 30 },
            .persons = .{ .start = started, .gpa = gpa, .most = 4 *| config.requests },
            .askers = .{ .start = started, .gpa = gpa, .most = 30 },
            .leavers = .{ .start = started, .gpa = gpa, .most = 10 },
            .sign_ups = .{ .start = started, .gpa = gpa, .most = 10, .every = 60 * 60 },
            .lanes = .{ .gpa = gpa, .io = io },
            .fetch = .init(gpa, io),
            .web = try .init(a, config.url, config.assets),
        };
        var r: Request = .{ .io = io, .a = a };
        app.boards.db = try openDatabase(&r, gpa, config.database);
        app.boards.text = .init(gpa, config.team_text_mb, try r.print("There is no room for this. All boards together can have {s} of text. Archive and delete some cards first.", .{try storage.size(a, config.team_text_mb)}));
        app.boards.events = .init(gpa, config.team_text_mb);
        app.boards.titles = .init(gpa, io, config.link_titles, config.hostname);
        app.boards.signs = .{ .gpa = gpa, .hub = &app.boards.hub };
        app.oauth_secret = try access.Access.secret(&app.boards, &r, "oauth");
        app.access = .{ .b = &app.boards, .cookies = try access.Access.secret(&app.boards, &r, "browsers"), .issuer = if (config.oidc) |o| o.issuer else "", .teams = config.teams, .door = app.beta.door(), .terms = config.terms };
        if (app.mailer) |*x| app.access.mailer, app.beta.mailer = .{ x, x };
        if (config.teams) {
            app.access.codes = try access.Access.secret(&app.boards, &r, "email-codes");
            app.beta.list = try access.Access.secret(&app.boards, &r, "waiting-list");
        }
        if (try app.access.misfit(&r)) |why| {
            std.log.err("{s}", .{why});
            return error.WrongSetting;
        }
        app.updates = .{ .b = &app.boards, .fetch = &app.fetch, .url = config.releases, .version = version };
        const files: Files = try .init(a, gpa, io, config.files, env);
        app.attachments = try .init(a, gpa, &r, &app.boards, files, config.max_upload_mb, config.team_files_mb);
        return app;
    }

    pub fn openDatabase(r: *Request, gpa: Allocator, address: []const u8) !store.Db {
        var at = try r.a.dupeSentinel(u8, address, 0);
        if (std.mem.cutPrefix(u8, address, "sqlite:")) |path| {
            at = try r.a.dupeSentinel(u8, try r.print("sqlite:{s}", .{try sqlite.prepare(r.io, r.a, path)}), 0);
        } else {
            try postgres.load();
            try postgres.wait(r.io, at);
        }
        var d: store.Db = try .open(gpa, at);
        try migrate.run(&d.writer, r);
        return d;
    }

    /// Answers until the program is asked to stop.
    pub fn serve(app: *App, all: *Io.Group) !void {
        const listen = app.config.listen;
        const colon = std.mem.findScalarLast(u8, listen, ':') orelse return error.WrongListen;
        const port = try std.fmt.parseInt(u16, listen[colon + 1 ..], 10);
        const server = try app.gpa.create(Io.net.Server);
        server.* = if (colon > 0)
            try (try Io.net.IpAddress.parse(std.mem.trim(u8, listen[0..colon], "[]"), port)).listen(app.io, .{ .reuse_address = true, .kernel_backlog = 1024 })
        else both: {
            // Every address of this machine, of both kinds where it has them.
            const six: Io.net.IpAddress = try .parse("::", port);
            break :both six.listen(app.io, .{ .reuse_address = true, .kernel_backlog = 1024 }) catch
                try (try Io.net.IpAddress.parse("0.0.0.0", port)).listen(app.io, .{ .reuse_address = true, .kernel_backlog = 1024 });
        };
        app.streams = try .start(app, all);
        // Each connection is an open file. Some have to be left for everything else.
        const files = openFiles() -| 200;
        app.streams_most = @min(max_streams, files / 2);
        if (app.config.teams) {
            const some = @min(beta.Watch.crowd, app.streams_most / 4);
            app.streams_most -= some;
            try app.beta.start(app, all, some);
        }
        app.lobby = try .start(app, all, @min(max_waiting, files / 2));
        try all.concurrent(app.io, accept, .{ app, server });
        try all.concurrent(app.io, tidy, .{app});
        try all.concurrent(app.io, updates.Updates.run, .{ &app.updates, app.io });
        if (app.config.assets.len > 0) {
            const watch: cdn.Watch = .{ .web = &app.web, .fetch = &app.fetch, .gpa = app.gpa, .at = app.config.assets, .url = app.config.url };
            try all.concurrent(app.io, cdn.Watch.run, .{ watch, app.io });
        }
        if (app.boards.db.writer == .postgres) try all.concurrent(app.io, listenToOthers, .{app});
    }

    /// Ends the live streams, and gives what is being answered some time to finish.
    pub fn stop(app: *App) void {
        app.stopping.store(true, .release);
        app.boards.hub.recheck(app.io);
        for (0..100) |_| {
            if (app.busy.load(.acquire) == 0 and app.lobby.sending.load(.acquire) == 0) break;
            app.io.sleep(.fromMilliseconds(100), .awake) catch break;
        }
        app.boards.db.close(app.io);
    }

    fn tidy(app: *App) void {
        while (true) {
            var arena: std.heap.ArenaAllocator = .init(app.gpa);
            defer arena.deinit();
            var r: Request = .{ .io = app.io, .a = arena.allocator() };
            app.boards.write(&r, prune, .{}) catch std.log.warn("removing what is old failed", .{});
            app.attachments.sweep(&r) catch std.log.warn("cleaning up attachments failed", .{});
            app.io.sleep(.fromSeconds(6 * 3600), .awake) catch return;
        }
    }

    fn prune(t: *Tx) E!void {
        try store.prune(t.c, t.r, t.r.now());
        try access.Access.tidy(t);
        try beta.Beta.tidy(t);
    }

    /// Deletes the files of a team that is gone, which nobody waits for because there can be thousands. What is
    /// left after an error belongs to nobody, so it goes in the trash later, and is deleted from there.
    pub fn deleteFiles(app: *App, owner: m.Id) void {
        app.behind.concurrent(app.io, deleteFilesOf, .{ app, owner[0..36].* }) catch std.log.err("the files of a deleted team go in the trash first", .{});
    }

    fn deleteFilesOf(app: *App, owner: [36]u8) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        var r: Request = .{ .io = app.io, .a = arena.allocator() };
        app.attachments.deleteTeam(&r, &owner) catch std.log.err("deleting the files of team {s} failed, so they go in the trash first", .{owner});
    }

    /// Other servers can use the same PostgreSQL database.
    fn listenToOthers(app: *App) void {
        while (true) {
            var arena: std.heap.ArenaAllocator = .init(app.gpa);
            defer arena.deinit();
            var r: Request = .{ .io = app.io, .a = arena.allocator() };
            if (postgres.Connection.open(app.gpa, app.boards.db.address)) |c| {
                var on = c;
                defer on.close();
                on.listen(&r, &app.boards.db.writer.postgres, &app.boards.hub) catch {};
            } else |_| {}
            app.io.sleep(.fromSeconds(1), .awake) catch return;
        }
    }

    pub fn takeArena(app: *App) Room {
        app.arenas_lock.lockUncancelable(app.io);
        defer app.arenas_lock.unlock(app.io);
        if (app.arenas_len == 0) return .init(app.made.allocator());
        app.arenas_len -= 1;
        return app.arenas[app.arenas_len];
    }

    pub fn giveArena(app: *App, used: Room) void {
        var arena = used;
        arena.reset();
        arena.arena.child_allocator = app.made.allocator();
        app.arenas_lock.lockUncancelable(app.io);
        defer app.arenas_lock.unlock(app.io);
        if (app.arenas_len == app.arenas.len) return arena.deinit();
        app.arenas[app.arenas_len] = arena;
        app.arenas_len += 1;
    }

    /// How many files and connections this program can have open. It asks for as many as it may.
    fn openFiles() usize {
        var limit = std.posix.getrlimit(.NOFILE) catch return 1024;
        if (limit.cur < limit.max) {
            const now = limit.cur;
            limit.cur = @min(limit.max, 1 << 20);
            std.posix.setrlimit(.NOFILE, limit) catch return @intCast(now);
        }
        return @intCast(@min(limit.cur, 1 << 20));
    }

    fn accept(app: *App, server: *Io.net.Server) void {
        while (true) {
            const stream = server.accept(app.io) catch |e| {
                std.log.err("accepting a connection: {t}", .{e});
                app.io.sleep(.fromMilliseconds(100), .awake) catch return;
                continue;
            };
            std.posix.setsockopt(stream.socket.handle, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&@as(c_int, 1))) catch {};
            app.lobby.enter(Connection.new(app, stream) catch {
                stream.close(app.io);
                continue;
            });
        }
    }

    pub fn left(app: *App) void {
        _ = app.open.fetchSub(1, .acq_rel);
        app.lobby.next();
    }

    /// What a thread does: one connection after another, as long as they keep coming.
    pub fn connections(app: *App, first: *Connection) void {
        var c = first;
        while (true) {
            app.connection(c);
            app.left();
            c = app.spares.next(app.io) orelse break;
        }
        Spares.shed();
    }

    /// Answers a request that is complete, and those that follow soon.
    noinline fn connection(app: *App, c: *Connection) void {
        while (true) {
            const said = app.talk(c);
            if (!c.answering()) app.sent(c);
            switch (said) {
                .later => break,
                .taken => return c.free(app),
                .gone => return c.close(app),
                .last => c.last = true,
                .next => {},
            }
            // Whoever sends many requests at once has to wait for others between them.
            if (c.last or c.answering() or app.lobby.waiting.load(.monotonic)) break;
            var found = c.look();
            if (found == .more and app.open.load(.monotonic) <= relaxed) {
                if (!soon(c, app.gpa)) return c.close(app);
                found = c.look();
            }
            if (found != .ready) break;
        }
        app.lobby.enter(c);
    }

    /// Waits a little for more. False when the other side left.
    noinline fn soon(c: *Connection, gpa: Allocator) bool {
        var polls = [_]std.posix.pollfd{.{ .fd = c.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&polls, 1000) catch return false) == 0) return true;
        var room: [16 << 10]u8 = undefined;
        return c.fill(gpa, &room);
    }

    noinline fn talk(app: *App, c: *Connection) enum { next, last, gone, taken, later } {
        const now = Io.Clock.awake.now(app.io).toMilliseconds();
        const again = c.asked != null;
        if (c.asked == null) c.asked = now;
        c.part.waits = null;
        if (c.needs_much and !c.big) {
            c.big = app.takeBig(c);
            if (!c.big and now - c.asked.? < patience) {
                c.later = true;
                return .later;
            }
        }
        // Others can have their turn as soon as the answer is there. Whoever asked can't, until they took it.
        defer if (c.big) app.big.store(false, .release);
        // The rest of a large request is still to come.
        c.got.ensureTotalCapacity(app.gpa, lobby.max_head) catch return .gone;
        var reader: Patient = undefined;
        reader.init(c.stream, app.io, c.got.allocatedSlice());
        const in = reader.reader();
        in.end = c.got.items.len;
        var room: [16 << 10]u8 = undefined;
        var out: lobby.Outgoing = .init(c, app.gpa, &room);
        out.from = &reader;
        out.again = again;
        out.last_try = now - c.asked.? >= patience;
        var http: std.http.Server = .init(in, &out.writer);
        // All of it is there already, or it is too large to be. Then it has to be counted before a thread
        // waits for the rest: see hold.
        reader.allow(0);
        var request = http.receiveHead() catch return .gone;
        if (app.stopping.load(.acquire)) return .gone;
        _ = app.busy.fetchAdd(1, .acq_rel);
        defer _ = app.busy.fetchSub(1, .acq_rel);
        app.handle(&request, &reader, &out) catch |e| {
            // All requests together take too much memory. This one can be sent again.
            if (e == error.Later or (e == error.OutOfMemory and mayRepeat(&request) and !out.saved and !out.began() and !reader.used and !out.last_try and c.tries < 10)) {
                if (e == error.OutOfMemory) {
                    c.needs_much = true;
                    if (c.part.share) |s| c.part.whose = s.key;
                }
                if (c.big) c.tries += 1;
                c.later = true;
                return .later;
            }
            if (e == error.OutOfMemory and !out.began()) {
                request.head.keep_alive = false;
                request.head.expect = null;
                request.respond("{\"title\":\"Service Unavailable\",\"status\":503,\"detail\":\"" ++ rules.too_busy ++ "\"}", .{ .status = .service_unavailable, .extra_headers = &.{ .{ .name = "content-type", .value = "application/problem+json" }, .{ .name = "retry-after", .value = "5" } } }) catch return .gone;
                return .last;
            }
            // Not in one step: Zig 0.17.1 gets that wrong in a debug build, because of the counting above.
            if (e == error.Taken) return .taken;
            return .gone;
        };
        if (http.reader.state != .ready or !request.head.keep_alive) return .last;
        const left_over = in.buffered();
        std.mem.copyForwards(u8, c.got.allocatedSlice(), left_over);
        c.got.items.len = left_over.len;
        c.scan = .{};
        c.asked = null;
        c.needs_much = false;
        c.part.whose = null;
        c.tries = 0;
        return .next;
    }

    /// Lets one request at a time take very much memory, and only one of each person until they took the answer.
    fn takeBig(app: *App, c: *Connection) bool {
        if (c.part.whose) |key| {
            c.part.begin(key) catch return false;
            if (!c.part.take(.large, 1)) return false;
        }
        if (!app.big.swap(true, .acq_rel)) return true;
        c.part.give(.large);
        return false;
    }

    /// What can start again after running out of memory halfway. What is saved for it is known.
    fn mayRepeat(request: *const std.http.Server.Request) bool {
        const target = request.head.target;
        return eql(u8, target, "/mcp") or (request.head.method == .GET and std.mem.startsWith(u8, target, "/api/v1/"));
    }

    /// What every answer says to browsers.
    fn safeHeaders(app: *const App, a: Allocator, path: []const u8, host: []const u8) Allocator.Error![]const std.http.Header {
        var all: std.ArrayList(std.http.Header) = try .initCapacity(a, 5);
        all.appendSliceAssumeCapacity(&.{
            .{ .name = "x-content-type-options", .value = "nosniff" },
            .{ .name = "referrer-policy", .value = "same-origin" },
            .{ .name = "x-frame-options", .value = "DENY" },
        });
        // Agents on the web may ask for approval in a popup, and must still see it close.
        if (!eql(u8, path, "/approve") and !eql(u8, path, "/oauth/authorize")) all.appendAssumeCapacity(.{ .name = "cross-origin-opener-policy", .value = "same-origin" });
        // A browser remembers this for the host name on every port. With a port in the address, something
        // else on that name may well use plain http.
        if (app.config.https and eql(u8, app.config.host, app.config.hostname) and std.ascii.eqlIgnoreCase(host, app.config.host))
            all.appendAssumeCapacity(.{ .name = "strict-transport-security", .value = "max-age=2592000" }); // 30 days from the last visit
        return all.items;
    }

    /// A request that came in, and how to answer it.
    const Incoming = struct {
        http: *std.http.Server.Request,
        safe: []const std.http.Header,
        from: *Patient,
        out: *lobby.Outgoing,

        /// Reads what nobody read, so that another request can follow. The library would do that too, but
        /// crashes when the sender stops halfway. When it is a lot, the connection ends after the answer.
        fn leaveUnread(x: *const Incoming) void {
            const head = &x.http.head;
            switch (x.http.server.reader.state) {
                .ready => return,
                .received_head => {},
                else => { // read halfway
                    head.keep_alive = false;
                    return;
                },
            }
            const small = head.transfer_encoding == .none and (head.content_length orelse 0) <= max_unknown_body and head.expect == null;
            var room: [4096]u8 = undefined;
            if (small) if (Body.init(x.http, &room, max_unknown_body)) |made| {
                var body = made;
                if (body.reader.discardRemaining()) |_| return else |_| {}
            } else |_| {};
            head.keep_alive = false;
        }

        fn respond(x: *const Incoming, status: u16, body: []const u8, headers: []const std.http.Header) !void {
            var all: [32]std.http.Header = undefined;
            if (x.safe.len + headers.len > all.len) return error.TooManyHeaders;
            @memcpy(all[0..x.safe.len], x.safe);
            @memcpy(all[x.safe.len..][0..headers.len], headers);
            for (headers) |h| if (std.mem.findAny(u8, h.value, "\r\n") != null) return error.NotAHeader;
            x.leaveUnread();
            try x.http.respond(body, .{ .status = @fromBackingInt(@intCast(status)), .extra_headers = all[0 .. x.safe.len + headers.len] });
        }
    };

    fn handle(app: *App, http: *std.http.Server.Request, from: *Patient, out: *lobby.Outgoing) !void {
        const peer: network.Address = .from(out.c.stream.socket.address);
        const part = &out.c.part;
        defer part.done();
        var arena = app.takeArena();
        defer app.giveArena(arena);
        // From here on its memory counts for whoever sent the request, once that is known.
        arena.arena.child_allocator = part.allocator();
        const a = arena.allocator();
        const target = try a.dupe(u8, http.head.target);
        const mark = std.mem.findScalar(u8, target, '?') orelse target.len;
        const path = target[0..mark];
        if (!std.mem.startsWith(u8, path, "/") or !clear(http.head_buffer)) {
            http.head.keep_alive = false;
            return http.respond("Bad Request\n", .{ .status = .bad_request, .extra_headers = &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }} });
        }
        const query: Query = .{ .text = target[@min(mark + 1, target.len)..] };
        var h: Headers = try .read(a, http);
        const method = http.head.method;
        var request: Incoming = .{ .http = http, .safe = try app.safeHeaders(a, path, h.host), .from = from, .out = out };

        if (eql(u8, path, "/healthz")) {
            var r: Request = .{ .io = app.io, .a = a, .again = out.again };
            const plain: std.http.Header = .{ .name = "content-type", .value = "text/plain; charset=utf-8" };
            app.boards.db.ping(&r) catch return request.respond(503, "The database doesn’t answer.\n", &.{plain});
            return request.respond(200, "ok", &.{plain});
        }
        if (!std.mem.startsWith(u8, path, "/api/") and !isPage(path) and !eql(u8, path, "/api") and !eql(u8, path, "/agents.md") and !eql(u8, path, oidc.callback) and !forAgents(path) and !eql(u8, path, "/mcp") and !(build.testing and eql(u8, path, "/testing"))) return app.file(a, &request, path, h);
        var r: Request = .{ .io = app.io, .a = a, .again = out.again, .part = part };
        defer out.saved = r.saved;
        if (build.testing and eql(u8, path, "/testing")) {
            try app.testing(&r, query);
            return request.respond(204, "", &.{});
        }
        // A page on another site, such as the one people sign up on, can read the seats, and send the address of
        // somebody who wants one. They say nothing about anybody.
        const signs_up = eql(u8, path, beta.waiting_list);
        if (beta.tells(path) or signs_up) try r.header("access-control-allow-origin", "*");
        if (signs_up) {
            try r.header("access-control-allow-headers", "Content-Type");
            if (method == .OPTIONS) {
                try r.header("access-control-max-age", "86400");
                try r.header("cache-control", "no-store");
                return app.send(&r, &request, .{ .status = 204 }, h);
            }
            // It counts as a visit from nobody, whatever the browser sent.
            h.cookie, h.origin, h.@"sec-fetch-site" = .{ "", "", "" };
        }
        if (method == .GET and beta.follows(path)) {
            var c = app.enter(&r, "GET", query, h, "", peer) catch |e| return failure(&r, &request, e);
            const f = app.beta.watch.follow(&c) catch |e| return failure(&r, &request, e);
            request.leaveUnread();
            try app.beta.watch.greet(f, &r, http, request.safe, out.c);
            return error.Taken;
        }
        if (method == .GET and eql(u8, path, exporting.path)) {
            const d = exporting.Download.begin(app, &r, h, query, peer) catch |e| return failure(&r, &request, e);
            {
                errdefer d.leave();
                request.leaveUnread();
                try d.greet(&r, http, request.safe, out.c);
                try app.behind.concurrent(app.io, exporting.Download.run, .{d});
            }
            return error.Taken;
        }
        if (method == .GET and eql(u8, path, "/api/v1/events")) {
            const s = app.follow(&r, h, query, peer) catch |e| return failure(&r, &request, e);
            request.leaveUnread();
            s.greet(http, request.safe, out.c) catch |e| {
                s.leave();
                return e;
            };
            s.socket = from.inner.stream;
            app.streams.adopt(s);
            return error.Taken;
        }
        if (method == .POST) if (uploadTo(path)) |card| {
            const reply = app.receive(&r, &request, card, query, h, peer) catch |e| {
                if (e == error.Gone) return error.ReadFailed;
                // What is still on its way isn't waited for.
                request.http.head.keep_alive = false;
                return failure(&r, &request, if (e == error.OutOfMemory) error.OutOfMemory else error.Known);
            };
            return app.send(&r, &request, reply, h);
        };
        if (method == .PUT and eql(u8, path, "/api/v1/me/picture")) {
            const reply = app.receiveFace(&r, &request, query, h, peer) catch |e| {
                if (e == error.Gone) return error.ReadFailed;
                request.http.head.keep_alive = false;
                return failure(&r, &request, if (e == error.OutOfMemory) error.OutOfMemory else error.Known);
            };
            return app.send(&r, &request, reply, h);
        }
        // Agents say who they are before anything they send is read, because it can be large: a file
        // is sent as text.
        const agent: ?boards.Actor = if (eql(u8, path, "/mcp")) mcp.who(app, &r, h, peer) catch |e| return failure(&r, &request, e) else null;
        var held: Held = .{ .out = request.out };
        defer app.letGo(&held);
        if (agent != null and (http.head.transfer_encoding != .none or (http.head.content_length orelse 0) <= max_unknown_body)) r.enter(.sending, too_much) catch |e| return failure(&r, &request, e);
        const body = app.read(&r, &request, h, peer, agent, &held) catch |e| {
            if (e == error.Gone) return e;
            request.http.head.keep_alive = false;
            return failure(&r, &request, if (e == error.OutOfMemory) error.OutOfMemory else error.Known);
        };
        const reply = (if (agent) |x| mcp.answer(app, &r, x, @tagName(method), h, body, &held) else app.answer(&r, @tagName(method), path, query, h, body, peer)) catch |e| return failure(&r, &request, e);

        if (reply.file) |f| return sendFile(&r, &request, f, h);
        return app.send(&r, &request, reply, h);
    }

    /// Whether a request says only once, and clearly, how long it is and which server it is for. Something
    /// in front of this server could otherwise see another request in it. Go refuses the same.
    fn clear(head: []const u8) bool {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        const newer = std.mem.endsWith(u8, lines.first(), " HTTP/1.1");
        var sized: usize = 0;
        var hosts: usize = 0;
        while (lines.next()) |line| {
            if (line.len == 0) break;
            const colon = std.mem.findScalar(u8, line, ':') orelse return false;
            if (colon == 0) return false;
            for (line[0..colon]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "!#$%&'*+-.^_`|~", c) == null) return false;
            for (line[colon..]) |c| if ((c < ' ' and c != '\t') or c == 0x7f) return false;
            if (Headers.of(line, "content-length")) |n| {
                sized += 1;
                if (n.len == 0) return false;
                for (n) |c| if (!std.ascii.isDigit(c)) return false;
            } else if (Headers.of(line, "transfer-encoding")) |x| {
                sized += 1;
                if (!std.ascii.eqlIgnoreCase(x, "chunked")) return false;
            } else if (Headers.of(line, "host")) |x| {
                hosts += 1;
                for (x) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "!$%&()*+,-.:;=[]'_~", c) == null) return false;
            }
        }
        return sized <= 1 and (hosts == 1 or (hosts == 0 and !newer));
    }

    /// Reads what comes with a request. Large ones are only for those who are known, and all of them
    /// together have a limit too, because somebody can start many and never finish them.
    fn read(app: *App, r: *Request, request: *const Incoming, h: Headers, peer: network.Address, agent: ?boards.Actor, held: *Held) (E || error{Gone})![]const u8 {
        const head = &request.http.head;
        const pieces = head.transfer_encoding != .none;
        const length = if (pieces) null else head.content_length orelse 0;
        var most: usize = if (agent != null) max_message else max_unknown_body;
        var who: ?boards.Actor = agent;
        if (agent == null and (pieces or length.? > most)) {
            var asked: Request = .{ .io = r.io, .a = r.a };
            if (app.identify(&asked, h, h.visit(peer))) |v| {
                if (!v.failed) who = v.actor;
            } else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
            if (who != null) most = max_body else if (h.authorization.len > 0 or h.cookieNamed(app.cookie).len > 0) return stranger(r);
        }
        const too_large = if (agent != null) "This message is too large. " ++ mcp.too_much else "The request is too large.";
        if ((length orelse 0) > most) return r.fail(413, "{s}", .{too_large});
        if (most > max_unknown_body and (length orelse most) > max_unknown_body) {
            try app.hold(r, who.?.person, @intCast(length orelse most), held);
            request.from.allow(if (agent != null) 120 else 30);
        }
        var body = Body.init(request.http, &.{}, most) catch return error.Gone;
        if (length) |n| {
            const all = try r.a.alloc(u8, @intCast(n));
            body.reader.readSliceAll(all) catch return error.Gone;
            // This also notes that it is complete.
            return all;
        }
        return body.reader.allocRemaining(r.a, .unlimited) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return if (body.too_large) r.fail(413, "{s}", .{too_large}) else r.fail(400, "The request isn’t complete.", .{});
        };
    }

    /// What one person sends that is large.
    const Large = struct { requests: u32 = 0, size: usize = 0 };
    /// What a request has to give back.
    pub const Held = struct {
        out: *lobby.Outgoing,
        person: [36]u8 = undefined,
        requests: u32 = 0,
        size: usize = 0,
    };

    /// Counts what a large request takes. Nobody gets all of it, because whoever sends one can stop
    /// halfway. When there is too much already, the request starts again a little later.
    fn hold(app: *App, r: *Request, person: []const u8, size: usize, held: *Held) E!void {
        app.large_lock.lockUncancelable(app.io);
        defer app.large_lock.unlock(app.io);
        const all = app.held.load(.monotonic);
        const its = app.large.get(person[0..36].*) orelse Large{};
        if (its.requests == max_large_each or app.larges == max_large or its.size + size > max_held_each or all + size > max_held) {
            return r.busy();
        }
        try app.large.put(app.gpa, person[0..36].*, .{ .requests = its.requests + 1, .size = its.size + size });
        app.larges += 1;
        app.held.store(all + size, .monotonic);
        held.* = .{ .out = held.out, .person = person[0..36].*, .requests = 1, .size = size };
    }

    fn letGo(app: *App, held: *Held) void {
        if (held.requests == 0) return;
        app.large_lock.lockUncancelable(app.io);
        defer app.large_lock.unlock(app.io);
        const its = app.large.getPtr(held.person).?;
        its.requests -= 1;
        its.size -= held.size;
        app.larges -= 1;
        app.held.store(app.held.load(.monotonic) - held.size, .monotonic);
        if (its.requests == 0) _ = app.large.remove(held.person);
        held.requests = 0;
    }

    /// Takes room for a file that an agent reads, until the answer was sent. It is in memory as a whole, a
    /// few times over.
    pub fn holdFile(app: *App, r: *Request, size: usize, held: *Held) E!void {
        _ = app;
        if (held.out.c.part.take(.files, size)) return;
        r.later = true;
        return r.fail(503, "The server is busy with other large answers. Wait a moment and try again.", .{});
    }

    /// Gives back what is kept until an answer was sent.
    pub fn sent(app: *App, c: *Connection) void {
        _ = app;
        c.big = false;
        c.part.end();
    }

    /// What Go's tests do inside its app. This isn't in a normal build.
    fn testing(app: *App, r: *Request, asked: Query) !void {
        var q = asked;
        while (try q.next(r.a)) |p| {
            if (eql(u8, p[0], "heartbeat")) app.heartbeat = .fromMilliseconds(try std.fmt.parseInt(i64, p[1], 10));
            if (eql(u8, p[0], "issuer")) app.access.issuer = try app.gpa.dupe(u8, p[1]);
            if (eql(u8, p[0], "sweep")) try app.attachments.sweep(r);
            if (eql(u8, p[0], "terms")) {
                if (app.access.terms == null) app.access.terms = .{ .version = "", .url = "", .privacy = "" };
                app.access.terms.?.version = try app.gpa.dupe(u8, p[1]);
            }
            if (eql(u8, p[0], "gateways")) {
                var all: std.ArrayList(network.Address) = .empty;
                var it = std.mem.tokenizeScalar(u8, try app.gpa.dupe(u8, p[1]), ',');
                while (it.next()) |x| try all.append(app.gpa, network.Address.parse(x) orelse return error.WrongAddress);
                app.network.gateways = all.items;
            }
        }
    }

    /// The card in the address that files are sent to.
    fn uploadTo(path: []const u8) ?[]const u8 {
        const rest = std.mem.cutPrefix(u8, path, "/api/v1/cards/") orelse return null;
        const card = std.mem.cutSuffix(u8, rest, "/attachments") orelse return null;
        return if (std.mem.findScalar(u8, card, '/') == null) card else null;
    }

    /// Takes a file. Who sends it is known before anything of it is read.
    fn receive(app: *App, r: *Request, request: *const Incoming, card: []const u8, q: Query, h: Headers, peer: network.Address) upload.Problem!Reply {
        const c = try app.enter(r, "POST", q, h, "", peer);
        if (c.v.failed) return stranger(r);
        const actor = c.v.actor orelse return stranger(r);
        try actor.mayChange(r);
        const x = &app.attachments;
        var held: Held = .{ .out = request.out };
        defer app.letGo(&held);
        // A form is a little longer than the file in it.
        if (request.http.head.content_length) |n| if (n > x.most() + (1 << 20)) return x.tooLarge(r);
        // Before anything is read, so that only those who may add a file can take up room.
        _ = try app.boards.checkCard(r, actor, card);
        try r.enter(.uploads, "You’re sending 8 files already. Try again when one of them is done.");
        try app.hold(r, actor.person, 0, &held);
        request.from.allowFile();
        const room = try r.a.alloc(u8, 32 << 10);
        var body = Body.init(request.http, room, x.most() + (1 << 20)) catch return error.Gone;
        var form = upload.read(r, &body.reader, h.@"content-type", &x.files, x.most()) catch |e| return if (e == error.TooLarge or body.too_large) x.tooLarge(r) else if (request.from.late) stopped(r) else e;
        defer form.file.drop(r.io);
        const a = try x.add(r, actor, c.client(), card, if (form.id.len > 0) form.id else null, form.name, &form.file);
        var reply = try json(r, a);
        reply.seq = r.seq;
        return reply;
    }

    fn stopped(r: *Request) E {
        return r.fail(422, "The file stopped arriving, or came too slowly, so it wasn’t saved. Try again.", .{});
    }

    /// Takes a picture of whoever sends it.
    fn receiveFace(app: *App, r: *Request, request: *const Incoming, q: Query, h: Headers, peer: network.Address) upload.Problem!Reply {
        var c = try app.enter(r, "PUT", q, h, "", peer);
        if (c.v.failed) return stranger(r);
        const actor = c.v.actor orelse return stranger(r);
        try actor.mayChange(r);
        try signin.person(&c);
        const most = 20 << 20;
        if (request.http.head.content_length) |n| if (n > most) return r.fail(413, "The request is too large.", .{});
        var held: Held = .{ .out = request.out };
        defer app.letGo(&held);
        try app.hold(r, actor.person, 0, &held);
        request.from.allowFile();
        const room = try r.a.alloc(u8, 32 << 10);
        var body = Body.init(request.http, room, most + (1 << 20)) catch return error.Gone;
        var form = upload.read(r, &body.reader, h.@"content-type", &app.attachments.files, most) catch |e| return if (e == error.TooLarge or body.too_large) r.fail(413, "The request is too large.", .{}) else if (request.from.late) stopped(r) else e;
        defer form.file.drop(r.io);
        var reply = try c.save(access.Access.setPicture, .{@as(?[]const u8, try app.attachments.square(r, c.v.actor.?, &form.file))});
        reply.seq = r.seq;
        return reply;
    }

    /// Sends a file that anyone may have made. Browsers show pictures and save everything else, and never
    /// run what is in it.
    fn sendFile(r: *Request, request: *const Incoming, f: File, h: Headers) !void {
        const io = r.io;
        var given = false;
        defer if (!given) f.from.close(io);
        const size = try f.from.length(io);
        const picture = image.Kind.of(f.about.type) != null;
        const tag = try r.print("\"{s}\"", .{f.about.id});
        try r.header("content-disposition", try disposition(r.a, if (picture) "inline" else "attachment", f.about.name));
        try r.header("content-security-policy", "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; sandbox");
        try r.header("cross-origin-resource-policy", "same-origin");

        var from: u64, var to: u64 = .{ 0, size };
        var status: std.http.Status = .ok;
        const known = std.mem.find(u8, h.@"if-none-match", tag) != null or eql(u8, h.@"if-none-match", "*");
        if (!known and h.range.len > 0 and (h.@"if-range".len == 0 or eql(u8, h.@"if-range", tag))) switch (range(h.range, size)) {
            .all => {},
            .none => {
                try r.header("content-range", try r.print("bytes */{d}", .{size}));
                try r.header("content-type", "text/plain; charset=utf-8");
                return request.respond(416, "invalid range: failed to overlap\n", r.headers.items);
            },
            .part => |p| {
                from, to = p;
                status = .partial_content;
                try r.header("content-range", try r.print("bytes {d}-{d}/{d}", .{ from, to - 1, size }));
            },
        };
        try r.header("cache-control", "private, max-age=31536000, immutable"); // a file never changes
        try r.header("etag", tag);
        if (known) return request.respond(304, "", r.headers.items);
        try r.header("content-type", if (f.small) "image/jpeg" else if (picture) f.about.type else "application/octet-stream");
        try r.header("accept-ranges", "bytes");
        var all: std.ArrayList(std.http.Header) = .empty;
        try all.appendSlice(r.a, request.safe);
        try all.appendSlice(r.a, r.headers.items);
        request.leaveUnread();
        // The connection sends the file itself, for as long as that takes.
        var body = try request.http.respondStreaming(&.{}, .{ .content_length = to - from, .respond_options = .{ .status = status, .extra_headers = all.items } });
        try body.http_protocol_output.flush();
        if (request.http.head.method == .HEAD or from == to) return;
        const c = request.out.c;
        c.file = .{ .from = f.from, .at = @intCast(from), .end = to };
        given = true;
    }

    /// The part of a file that is asked for. More than one part at a time gets all of it.
    fn range(asked: []const u8, size: u64) union(enum) { all, none, part: [2]u64 } {
        const s = std.mem.cutPrefix(u8, asked, "bytes=") orelse return .none;
        if (std.mem.findScalar(u8, s, ',') != null) return .all;
        const dash = std.mem.findScalar(u8, s, '-') orelse return .none;
        const first, const last = .{ std.mem.trim(u8, s[0..dash], " "), std.mem.trim(u8, s[dash + 1 ..], " ") };
        if (first.len == 0) {
            const n = std.fmt.parseInt(u64, last, 10) catch return .none;
            return if (n == 0 or size == 0) .none else .{ .part = .{ size -| n, size } };
        }
        const from = std.fmt.parseInt(u64, first, 10) catch return .none;
        const to = if (last.len == 0) size else 1 +| (std.fmt.parseInt(u64, last, 10) catch return .none);
        return if (from >= size or to <= from) .none else .{ .part = .{ from, @min(to, size) } };
    }

    fn send(app: *App, r: *Request, request: *const Incoming, reply: Reply, h: Headers) !void {
        const a = r.a;
        var headers: std.ArrayList(std.http.Header) = try .initCapacity(a, 8 + r.headers.items.len);
        headers.appendSliceAssumeCapacity(r.headers.items);
        if (reply.kind.len > 0) headers.appendAssumeCapacity(.{ .name = "content-type", .value = reply.kind });
        if (reply.seq > 0) headers.appendAssumeCapacity(.{ .name = "boardie-seq", .value = try r.print("{d}", .{reply.seq}) });
        const zipped = std.mem.find(u8, h.@"accept-encoding", "gzip") != null;
        var content = reply.body;
        if (reply.kept) |k| {
            content = if (zipped) k.compressed else k.plain;
            request.out.still = content;
        }
        if (zipped and (reply.kept != null or content.len >= 1024 and !std.mem.startsWith(u8, reply.kind, "image/"))) {
            if (reply.kept == null) content = try app.gzip(a, content);
            headers.appendAssumeCapacity(.{ .name = "content-encoding", .value = "gzip" });
        }
        try request.respond(reply.status, content, headers.items);
    }

    fn gzip(app: *App, a: Allocator, body: []const u8) ![]const u8 {
        var out: Io.Writer.Allocating = try .initCapacity(a, body.len / 6 + 64);
        app.zips_free.waitUncancelable(app.io);
        defer app.zips_free.post(app.io);
        const z = z: {
            app.zips_lock.lockUncancelable(app.io);
            defer app.zips_lock.unlock(app.io);
            app.zips_len -= 1;
            break :z app.zips[app.zips_len] orelse app.gpa.create(Zip) catch |e| {
                app.zips_len += 1;
                return e;
            };
        };
        defer {
            app.zips_lock.lockUncancelable(app.io);
            defer app.zips_lock.unlock(app.io);
            app.zips[app.zips_len] = z;
            app.zips_len += 1;
        }
        try z.run(&out.writer, body);
        return out.written();
    }

    fn failure(r: *Request, request: *const Incoming, e: E) !void {
        if (e == error.OutOfMemory) return e;
        if (r.later and request.out.canWait(r)) return error.Later;
        const Problem = struct { title: []const u8, status: u16, detail: []const u8, errors: ?[]const struct { message: []const u8 } };
        const status: std.http.Status = @fromBackingInt(@intCast(r.status));
        const body = try rules.json(r.a, Problem{
            .title = status.phrase() orelse "",
            .status = r.status,
            .detail = r.message,
            .errors = if (r.wrong) |w| &.{.{ .message = w }} else null,
        });
        try r.headers.append(r.a, .{ .name = "content-type", .value = "application/problem+json" });
        try request.respond(r.status, body, r.headers.items);
    }

    fn prepared(app: *App, r: *Request, k: *Kept, make: *const fn (Allocator, bool) anyerror![]const u8) E!*const Kept {
        app.reference_lock.lockUncancelable(app.io);
        defer app.reference_lock.unlock(app.io);
        if (k.plain.len == 0) {
            const made = make(r.a, app.config.teams) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else r.internal("the API reference: {t}", .{e});
            const compressed = try app.gpa.dupe(u8, app.gzip(r.a, made) catch return error.OutOfMemory);
            errdefer app.gpa.free(compressed);
            k.* = .{ .plain = try app.gpa.dupe(u8, made), .compressed = compressed };
        }
        return k;
    }

    fn file(app: *App, a: Allocator, request: *const Incoming, path: []const u8, h: Headers) !void {
        const asset = std.mem.startsWith(u8, path, "/assets/");
        const f = try app.web.file(a, path[1..], if (asset) h.@"accept-encoding" else "") orelse
            return request.respond(404, if (asset) "404 page not found\n" else "There is nothing at this address.\n", &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }});
        var headers: std.ArrayList(std.http.Header) = try .initCapacity(a, 4);
        headers.appendAssumeCapacity(.{ .name = "content-type", .value = f.kind });
        if (asset) {
            headers.appendAssumeCapacity(.{ .name = "cache-control", .value = "public, max-age=31536000, immutable" });
            headers.appendAssumeCapacity(.{ .name = "vary", .value = "Accept-Encoding" });
        } else if (std.mem.endsWith(u8, path, ".svg") or std.mem.endsWith(u8, path, ".png")) {
            // The browser asks for an icon with every page. A new one may come a day later.
            headers.appendAssumeCapacity(.{ .name = "cache-control", .value = "public, max-age=86400" });
        }
        request.out.still = f.bytes;
        if (f.encoding) |e| headers.appendAssumeCapacity(.{ .name = "content-encoding", .value = e });
        try request.respond(200, f.bytes, headers.items);
    }

    // Email

    /// Emails a link for a new password to whoever has the address, unless they were sent one in the
    /// last five minutes. It never tells whether it did.
    pub fn sendReset(app: *App, r: *Request, email: []const u8) E!void {
        if (app.mailer == null) return r.fail(422, "This install can’t send email. Run “boardie reset-password” on the server instead.", .{});
        const p = found: {
            const c = try app.boards.db.read(r);
            defer app.boards.db.done(r, c);
            break :found try store.personByEmail(c, r, rules.trim(email)) orelse return;
        };
        const before = try app.mayMail(p.ref.id) orelse return;
        errdefer app.mailedAt(p.ref.id, before);
        const link = try app.gpa.dupe(u8, try app.access.resetLink(r, app.config.url, p));
        errdefer app.gpa.free(link);
        const to = try app.gpa.dupe(u8, p.email);
        errdefer app.gpa.free(to);
        const id = try app.gpa.dupe(u8, p.ref.id);
        errdefer app.gpa.free(id);
        // Waiting would show that the address matched.
        app.behind.concurrent(app.io, mailReset, .{ app, id, to, link, before }) catch return error.OutOfMemory;
    }

    /// Notes that somebody is sent an email now, and returns when they last were.
    fn mayMail(app: *App, id: m.Id) E!?i64 {
        app.mailing.lockUncancelable(app.io);
        defer app.mailing.unlock(app.io);
        const now = Io.Clock.awake.now(app.io).toSeconds();
        const slot = try app.mailed.getOrPutValue(app.gpa, id, std.math.minInt(i64) / 2);
        if (slot.key_ptr.ptr == id.ptr) slot.key_ptr.* = app.gpa.dupe(u8, id) catch {
            _ = app.mailed.remove(id);
            return error.OutOfMemory;
        };
        const last = slot.value_ptr.*;
        if (now - last < 5 * 60) return null;
        slot.value_ptr.* = now;
        return last;
    }

    fn mailedAt(app: *App, id: m.Id, at: i64) void {
        app.mailing.lockUncancelable(app.io);
        defer app.mailing.unlock(app.io);
        if (app.mailed.getPtr(id)) |x| x.* = at;
    }

    fn mailReset(app: *App, id: m.Id, to: []const u8, link: []const u8, before: i64) void {
        defer for ([_][]const u8{ id, to, link }) |x| app.gpa.free(x);
        app.mailer.?.send(app.gpa, app.io, to, .{
            .subject = "Choose a new password",
            .text = "Somebody asked for a new password for your account.",
            .button = "Choose a password",
            .link = link,
            .note = "The link works once, for one hour. If you didn’t ask for it, you can ignore this email.",
        }, 60) catch |e| {
            // They can try again.
            app.mailedAt(id, before);
            std.log.err("sending the password reset email failed: {t}", .{e});
        };
    }

    // Who a request comes from

    /// A key is judged on its own: one that doesn't work never falls back to a session. When it is refused, the reason is in the request.
    pub fn identify(app: *App, r: *Request, h: Headers, visit: network.Visit) E!Visitor {
        if (h.authorization.len > 0) {
            const actor = app.checkKey(r, h.bearer(), true) catch |e| {
                return if (e == error.Known and r.status != 500) .{ .failed = true } else e;
            };
            return .{ .actor = actor, .how = .key };
        }
        var v: Visitor = .{ .browser = true, .not_local = app.network.notLocal(visit) };
        const token = h.cookieNamed(app.cookie);
        r.browser = .{ .agent = h.@"user-agent" };
        const p = (if (token.len > 0) try app.access.whoseSession(r, token) else null) orelse {
            if (r.browser.key.len > 0 and !try app.trusts(r, v)) v.known = try app.access.remembered(r);
            if (v.known) |k| r.browser.person, r.browser.round = .{ k.ref.id, k.round };
            return v;
        };
        r.browser.person, r.browser.round = .{ p.ref.id, p.round };
        // Whoever only picked a name is that person where people can pick.
        if (!p.canSignIn() and !try app.trusts(r, v)) {
            v.known = p;
            return v;
        }
        v.paused = try app.access.paused(r, p.owner);
        if (v.paused != null) {
            v.held = p;
            // This is the reason wherever somebody has to be known.
            r.fail(403, "Your team is paused. Open Boardie again to see why.", .{}) catch {};
            return v;
        }
        v.person, v.actor, v.how = .{ p, .of(p), .session };
        return v;
    }

    /// Whether people can pick who they are where a visit comes from.
    pub fn trusts(app: *App, r: *Request, v: Visitor) E!bool {
        if (!v.browser or (v.not_local != null and v.not_local != .hidden)) return false;
        const a = try app.access.account(r) orelse return false;
        return a.skips() and (v.not_local == null or a.hidden_is_local);
    }

    /// Some tokens are for MCP only, and don't work for the whole app.
    pub fn checkKey(app: *App, r: *Request, key: []const u8, whole_app: bool) E!boards.Actor {
        // Agents that were approved in the browser have a token instead.
        return if (access.isKey(key)) app.access.checkKey(r, key) else oauth.check(app, r, key, whole_app);
    }

    pub fn giveCookie(app: *App, r: *Request, name: []const u8, value: []const u8, seconds: u32) E!void {
        const secure = if (app.config.https) "; Secure" else "";
        try r.headers.append(r.a, .{ .name = "set-cookie", .value = try r.print("{s}={s}; Path=/; Max-Age={d}; HttpOnly; SameSite=Lax{s}", .{ name, value, seconds, secure }) });
    }

    /// Tells visitors apart: by browser when it signed in before, and by address otherwise.
    pub fn counted(app: *App, r: *Request, h: Headers, visit: network.Visit) E![]const u8 {
        if (app.access.knownBrowser(h.cookieNamed(app.known_cookie))) |id| return r.print("browser {s}", .{id});
        return app.addressOf(r, visit);
    }

    /// What attempts of somebody who isn't signed in are counted by.
    fn attemptsOf(app: *App, r: *Request, h: Headers, visit: network.Visit) E![]const u8 {
        if (app.access.knownBrowser(h.cookieNamed(app.known_cookie))) |id| {
            if (try access.Access.signedInBefore(r, id)) |person| {
                r.familiar = person;
                return r.print("person {s}", .{person});
            }
        }
        return app.addressOf(r, visit);
    }

    /// Counts a request for the person it is from. One person can have any number of browsers and agents.
    pub fn came(app: *App, r: *Request, a: boards.Actor) E!void {
        try app.persons.allow(r, a.person, "Too many requests. Wait a moment and try again.");
        if (r.part) |p| try p.begin(lanes.keyOf(a.person, a.automated()));
    }

    fn addressOf(app: *App, r: *Request, visit: network.Visit) E![]const u8 {
        return app.network.client(visit)[0].counted(try r.a.create([32]u8));
    }

    /// Gives a browser that is signed in its cookie, once for each person.
    fn remember(app: *App, r: *Request, h: Headers, p: store.Person) E!void {
        if (app.access.knownBrowser(h.cookieNamed(app.known_cookie))) |id| {
            if (!p.canSignIn() or eql(u8, try access.Access.signedInBefore(r, id) orelse "", p.ref.id)) return;
        }
        try app.giveCookie(r, app.known_cookie, try app.access.newBrowser(r, p), access.known_time);
    }

    /// Whether somebody is linked to the provider that is set up now.
    pub fn linked(app: *const App, x: store.Person) bool {
        const p = app.config.oidc orelse return false;
        return x.oidc_subject.len > 0 and eql(u8, x.oidc_issuer, p.issuer);
    }

    /// Everything that comes before the answer to a request: who it is, and whether they may.
    pub fn enter(app: *App, r: *Request, method: []const u8, q: Query, h: Headers, body: []const u8, peer: network.Address) E!Call {
        const visit = h.visit(peer);
        const v = try app.identify(r, h, visit);
        if (h.authorization.len == 0) {
            if (h.foreign(method)) return r.fail(403, "This request came from another website.", .{});
            if (app.network.unknownProxy(visit)) app.warnOfProxy(visit.peer);
            if (v.how == .session) try app.remember(r, h, v.person.?);
            if (v.person) |p| try app.access.here(r, p);
        }
        const who = if (v.actor != null and v.actor.?.automated()) v.actor.?.agent.? else try app.counted(r, h, visit);
        // The reason a key was refused stays in the request.
        try app.requests.check(r, who, "Too many requests. Wait a moment and try again.");
        try r.header("cache-control", "no-store");
        if (v.actor) |a| try app.came(r, a);
        try r.header("vary", if (h.authorization.len > 0) "Accept-Encoding" else "Cookie, Accept-Encoding");
        return .{ .app = app, .r = r, .h = h, .visit = visit, .v = v, .q = q, .body = body };
    }

    /// Unknown proxies that were logged. Anyone can seem to be one, so it stops after a few.
    var warned: [10]network.Address = undefined;
    var warned_len: usize = 0;
    var warning: Io.Mutex = .init;

    fn warnOfProxy(app: *App, a: network.Address) void {
        warning.lockUncancelable(app.io);
        defer warning.unlock(app.io);
        for (warned[0..warned_len]) |x| if (x.eql(a)) return;
        if (warned_len == warned.len) return;
        warned[warned_len] = a;
        warned_len += 1;
        std.log.warn("a visit came through a reverse proxy that Boardie doesn’t know, so everyone behind it counts as one visitor. If the proxy is yours, list its address in BOARDIE_TRUSTED_PROXIES, and let it add the visitor’s address to X-Forwarded-For. Its address is {f}", .{a});
    }

    // Answers

    const too_much = "You’re asking for too much at the same time. Wait a moment and try again.";

    fn answer(app: *App, r: *Request, method: []const u8, path: []const u8, query: Query, h: Headers, body: []const u8, peer: network.Address) E!Reply {
        const rest = std.mem.cutPrefix(u8, path, "/api/v1");
        if (eql(u8, method, "GET")) {
            // Open to everyone, because an agent reads the guide before it has access.
            if (eql(u8, path, "/agents.md")) {
                try r.header("cache-control", "no-cache");
                return .{ .kind = "text/markdown; charset=utf-8", .body = try reference.guide(r.a, app.config.url, version, build.commit, app.config.teams) };
            }
            if (eql(u8, path, "/api") or eql(u8, path, "/api/")) {
                try r.header("content-security-policy", "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'");
                return .{ .kind = "text/html; charset=utf-8", .kept = try app.prepared(r, &app.reference_page, reference.html) };
            }
            if (eql(u8, path, "/api/openapi.json")) {
                _ = try app.enter(r, method, query, h, body, peer);
                return .{ .kind = "application/openapi+json", .kept = try app.prepared(r, &app.reference_file, reference.openapi) };
            }
        }
        if (forAgents(path)) {
            try app.requests.check(r, try app.counted(r, h, h.visit(peer)), "Too many requests. Wait a moment and try again.");
            if (eql(u8, path, "/oauth/authorize") or eql(u8, path, "/oauth/register")) try app.askers.check(r, try app.attemptsOf(r, h, h.visit(peer)), "Too many requests. Wait a moment and try again.");
            return try oauth.answer(app, r, method, path, query, body) orelse nothing(r);
        }
        const back = eql(u8, path, oidc.callback) and eql(u8, method, "GET");
        if (rest == null and !isPage(path) and !back) return nothing(r);
        if (rest) |x| {
            const route = Route.find(method, x).route orelse return nothing(r);
            if (app.config.teams and route.ofInstall()) return nothing(r);
        }
        var c = try app.enter(r, method, query, h, body, peer);
        // Files take as long as they need, and what is large was counted before it was read.
        if (!std.mem.startsWith(u8, path, "/api/v1/attachments/") and body.len <= max_unknown_body) try r.enter(if (body.len > 0) .sending else .reading, too_much);
        if (rest) |x| {
            var reply = try api(&c, method, x);
            reply.seq = r.seq;
            return reply;
        }
        if (back) return oidc.finish(&c);
        if (isPage(path)) return page(&c, path);
        return nothing(r);
    }

    /// Refuses whoever isn't known, or whose key was refused, for the reason that is in the request.
    pub fn stranger(r: *Request) E {
        if (r.message.len == 0) r.fail(401, "Sign in, or use a valid key.", .{}) catch {};
        if (r.status == 401) try r.header("www-authenticate", "Bearer");
        return error.Known;
    }

    fn nothing(r: *Request) E {
        return r.fail(404, "There is nothing at this address.", .{});
    }

    fn take(comptime T: type, r: *Request, given: []const u8) E!T {
        const body = try rules.mended(r.a, given);
        if (body.len == 0) return r.fail(400, "request body is required", .{});
        if (try rules.tangled(r.a, body)) return r.fail(413, "The request is too large.", .{});
        if (!try rules.fitting(T, r.a, body)) return r.unfit(422, "unexpected kind of value");
        const x = parsed(T, r.a, body) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.SyntaxError, error.UnexpectedEndOfInput => r.unfit(400, @errorName(e)),
            else => r.unfit(422, @errorName(e)),
        };
        try limited(r, x);
        return x;
    }

    /// Like Go, takes null for something that isn't there.
    fn parsed(comptime T: type, a: std.mem.Allocator, body: []const u8) !T {
        return std.json.parseFromSliceLeaky(T, a, body, .{}) catch |e| {
            if (e != error.UnexpectedToken) return e;
            var all = try std.json.parseFromSliceLeaky(std.json.Value, a, body, .{});
            withoutNulls(&all);
            return std.json.parseFromValueLeaky(T, a, all, .{});
        };
    }

    fn withoutNulls(v: *std.json.Value) void {
        switch (v.*) {
            .object => |*o| {
                var i: usize = 0;
                while (i < o.count()) if (o.values()[i] == .null) o.orderedRemoveAt(i) else {
                    withoutNulls(&o.values()[i]);
                    i += 1;
                };
            },
            .array => |l| for (l.items) |*x| withoutNulls(x),
            else => {},
        }
    }

    /// The limits in the description of the API that hold wherever something is.
    fn limited(r: *Request, x: anytype) E!void {
        switch (@typeInfo(@TypeOf(x))) {
            .int => if (x < 0) return r.unfit(422, "expected number >= 0"),
            .optional => if (x) |y| try limited(r, y),
            .pointer => |p| if (p.child != u8) {
                if (p.child == m.Replacement and x.len > 50) return r.unfit(422, "expected array length <= 50");
                for (x) |y| try limited(r, y);
            },
            .@"struct" => inline for (comptime std.meta.fieldNames(@TypeOf(x))) |name| {
                const y = @field(x, name);
                if (comptime eql(u8, name, "id")) if (@as(?[]const u8, y)) |id| if (try rules.parseId(r.a, id) == null) return r.unfit(422, "expected string to be RFC 4122 uuid");
                if (comptime eql(u8, name, "lists") or eql(u8, name, "listIds")) if (@as(?[]const []const u8, y)) |all| if (all.len > 50) return r.unfit(422, "expected array length <= 50");
                try limited(r, y);
            },
            else => {},
        }
    }

    fn api(c: *Call, method: []const u8, path: []const u8) E!Reply {
        const r, const q, const body = .{ c.r, c.q, c.body };
        const at = Route.find(method, path);
        const found = at.route;
        var ids = [_][]const u8{ std.Uri.percentDecodeInPlace(try r.a.dupe(u8, at.id)), std.Uri.percentDecodeInPlace(try r.a.dupe(u8, at.second)) };
        if (c.v.failed) return stranger(r);
        if (found == .@"GET /session") return json(r, try session(c));
        const public = found != null and found.?.public();
        if (c.v.actor == null and !public and !(found != null and found.?.forKnown() and c.v.known != null)) return stranger(r);
        const actor = c.v.actor orelse boards.Actor{ .owner = "" };
        if (!eql(u8, method, "GET")) {
            try actor.mayChange(r);
            // What works without signing in is for browsers. A request with a key has no session.
            if (public and actor.automated()) return r.fail(403, "Only a person can do this.", .{});
        }
        if (found) |f| for (f.needsId(), &ids) |needs, *x| if (needs) {
            x.* = try rules.parseId(r.a, x.*) orelse return r.unfit(422, "expected string to be RFC 4122 uuid");
        };
        const id, const second = ids;
        const b = &c.app.boards;
        const change = c;
        switch (found orelse return nothing(r)) {
            .@"GET /session" => unreachable,
            .@"POST /session" => return signin.signIn(c),
            .@"DELETE /session" => return signin.signOut(c),
            .@"POST /setup" => return signin.setup(c),
            .@"POST /setup/skip" => return signin.skip(c),
            .@"PUT /password" => return signin.addPassword(c),
            .@"POST /password" => return signin.changePassword(c),
            .@"POST /password/forgot" => return signin.forgot(c),
            .@"POST /password/reset" => return signin.reset(c),
            .@"GET /people" => return people.all(c),
            .@"POST /people" => return people.addMyself(c),
            .@"POST /people/*/pick" => return people.pick(c, id),
            .@"POST /people/*/invite" => return people.inviteAgain(c, id),
            .@"GET /people/*/picture/*" => return people.picture(c, id),
            .@"DELETE /people/*" => return people.remove(c, id),
            .@"PATCH /me" => return signin.changeMe(c),
            .@"POST /me/ask" => return signin.ask(c),
            .@"GET /people/asks" => return people.asks(c),
            .@"POST /people/asks/*" => return people.answer(c, id),
            .@"POST /me/picture/gravatar" => return people.useGravatar(c),
            .@"DELETE /me/picture" => return change.save(access.Access.setPicture, .{@as(?[]const u8, null)}),
            .@"POST /invites" => return people.invite(c),
            .@"GET /invites/*" => return people.whoseInvite(c, id),
            .@"POST /invites/*/join" => return people.join(c, id),
            .@"DELETE /invites/*" => return people.decline(c, id),
            .@"POST /me/terms" => return people.agree(c),
            // It is answered before it gets here.
            .@"GET /me/export" => return nothing(r),
            .@"GET /me/leaving" => return people.leaving(c),
            .@"POST /me/delete" => return people.deleteMe(c),
            .@"PUT /boards/*/people/*" => return change.save(Tx.share, .{ id, second, (try c.take(struct { role: m.Role })).role }),
            .@"DELETE /boards/*/people/*" => return change.save(Tx.unshare, .{ id, at.second }),
            .@"POST /oidc/start" => return oidc.start(c),
            .@"DELETE /oidc" => return oidc.unlink(c),
            .@"GET /approvals/*" => return oauth.asking(c, id),
            .@"POST /approvals/*" => return oauth.decide(c, id),
            .@"GET /settings/sign-in" => return signin.settings(c),
            .@"PATCH /settings/sign-in" => return signin.changeSettings(c),
            .@"GET /agents" => return signin.agents(c),
            .@"POST /agents" => return signin.addAgent(c),
            .@"PATCH /agents/*" => return signin.changeAgent(c, id),
            .@"DELETE /agents/*" => return signin.disconnect(c, id),
            .@"POST /boards" => return change.save(Tx.createBoard, .{try take(m.NewBoard, r, body)}),
            .@"POST /boards/*/archive" => return change.save(Tx.archiveBoard, .{id}),
            .@"POST /boards/*/restore" => return change.save(Tx.restoreBoard, .{id}),
            .@"DELETE /boards/*" => return change.save(Tx.deleteBoard, .{id}),
            .@"GET /boards" => return json(r, try b.boards(r, actor)),
            .@"GET /boards/*" => {
                var lists: std.ArrayList([]const u8) = .empty;
                var it = q;
                while (try it.next(r.a)) |p| if (eql(u8, p[0], "list") and p[1].len > 0) try lists.append(r.a, p[1]);
                var part: boards.Part = .{ .lists = lists.items, .recent = try q.truth(r, "recent") };
                const all = try q.get(r.a, "include");
                var include = std.mem.splitScalar(u8, all, ',');
                if (all.len > 0) while (include.next()) |x| {
                    if (eql(u8, x, "descriptions")) part.descriptions = true else if (eql(u8, x, "comments")) part.comments = true else return r.unfit(422, "expected value to be one of \"descriptions, comments\"");
                };
                return json(r, try b.board(r, actor, id, part));
            },
            .@"GET /boards/*/activity" => {
                const unseen = eql(u8, try q.get(r.a, "unseen"), "true");
                const after, const before = .{ try q.number(r, "after"), try q.number(r, "before") };
                if (unseen and (after > 0 or before > 0)) return r.fail(422, "Use unseen without after or before.", .{});
                return json(r, try b.activity(r, actor, id, unseen, after, before));
            },
            .@"GET /cards" => {
                const text = try q.get(r.a, "text");
                if (text.len == 0) return r.unfit(422, "required query parameter is missing");
                return json(r, try b.findCards(r, actor, try q.get(r.a, "board"), text));
            },
            .@"GET /cards/assigned" => {
                const person = try q.truth(r, "person");
                const list = try q.get(r.a, "list");
                if (list.len > 0) _ = try r.orNew(list);
                return json(r, try b.assigned(r, actor, person, list));
            },
            .@"GET /cards/*" => return json(r, try b.card(r, actor, id)),
            .@"GET /cards/*/history" => {
                const before = try q.get(r.a, "before");
                if (before.len > 0 and try rules.parseId(r.a, before) == null) return r.unfit(422, "expected string to be RFC 4122 uuid");
                return json(r, try b.history(r, actor, id, if (before.len > 0) try rules.clean(r.a, before) else null));
            },
            .@"PATCH /boards/*" => return change.save(Tx.updateBoard, .{ id, try take(m.BoardPatch, r, body) }),
            .@"POST /boards/*/activity/seen" => {
                const seen = try take(m.Seen, r, body);
                if (actor.automated()) return r.fail(403, "Only a person can do this.", .{});
                return change.save(Tx.see, .{ id, seen });
            },
            .@"POST /boards/*/lists" => return change.save(Tx.createList, .{ id, try take(m.NewList, r, body) }),
            .@"PATCH /lists/*" => return change.save(Tx.updateList, .{ id, try take(m.ListPatch, r, body) }),
            .@"POST /lists/*/move" => return change.save(Tx.moveList, .{ id, try take(m.Placement, r, body) }),
            .@"POST /lists/*/archive" => return change.save(Tx.archiveList, .{id}),
            .@"POST /lists/*/restore" => return change.save(Tx.restoreList, .{id}),
            .@"GET /lists/*/cards" => return json(r, try b.latestCards(r, actor, id, try q.get(r.a, "from"))),
            .@"POST /lists/*/cards" => return change.save(Tx.createCard, .{ id, try take(m.NewCard, r, body) }),
            .@"PATCH /cards" => {
                const all = (try take(m.CardChanges, r, body)).cards;
                if (all.len == 0 or all.len > 100) return r.unfit(422, "expected between 1 and 100 cards");
                return change.save(Tx.updateCards, .{all});
            },
            .@"PATCH /cards/*" => {
                const p = try take(m.CardPatch, r, body);
                return if (p.assignee != null) change.save(Tx.changeCard, .{ id, p }) else change.save(Tx.updateCard, .{ id, p });
            },
            .@"POST /cards/*/move" => {
                const to = try take(m.MoveCard, r, body);
                if (to.listId.len == 0) return r.unfit(422, "expected length >= 1");
                return change.save(Tx.moveCard, .{ id, to.listId, m.Placement{ .after = to.after, .first = to.first } });
            },
            .@"POST /cards/*/working" => {
                const in = try take(struct { on: signs.On = .thinking, seconds: ?i64 = null }, r, body);
                if (in.seconds) |n| if (n < 1 or n > signs.most) return r.unfit(422, "expected number between 1 and 1800");
                try b.working(r, actor, id, in.on, in.seconds orelse 0);
                return .{ .status = 204 };
            },
            .@"DELETE /cards/*/working" => {
                try b.doneWorking(r, actor, id);
                return .{ .status = 204 };
            },
            .@"POST /cards/*/archive" => return change.save(Tx.archiveCard, .{id}),
            .@"POST /cards/*/restore" => return change.save(Tx.restoreCard, .{id}),
            .@"DELETE /cards/*" => return change.save(Tx.deleteCard, .{id}),
            .@"DELETE /lists/*" => return change.save(Tx.deleteList, .{id}),
            .@"GET /history/*/description" => return json(r, try b.previousDescription(r, actor, id)),
            .@"POST /history/*/restore" => return change.save(Tx.restoreDescription, .{id}),
            .@"GET /archive" => {
                const before = try q.get(r.a, "before");
                const time = if (before.len > 0) m.Time.parse(before) orelse return r.unfit(422, "invalid date/time for format 2006-01-02T15:04:05.999999999Z07:00") else null;
                return json(r, try b.archived(r, actor, try q.get(r.a, "type"), time));
            },
            .@"POST /cards/*/checklists" => return change.save(Tx.createChecklist, .{ id, try take(m.NewChecklist, r, body) }),
            .@"PATCH /checklists/*" => return change.save(Tx.renameChecklist, .{ id, try take(m.Name, r, body) }),
            .@"DELETE /checklists/*" => return change.save(Tx.deleteChecklist, .{id}),
            .@"POST /checklists/*/items" => return change.save(Tx.createItem, .{ id, try take(m.NewText, r, body) }),
            .@"PATCH /items/*" => return change.save(Tx.updateItem, .{ id, try take(m.ItemPatch, r, body) }),
            .@"DELETE /items/*" => return change.save(Tx.deleteItem, .{id}),
            .@"GET /updates", .@"PATCH /updates", .@"POST /updates/check", .@"POST /updates/dismiss" => {
                try signin.owner(c);
                const u = &c.app.updates;
                return switch (found.?) {
                    .@"GET /updates" => json(r, try u.get(r)),
                    .@"PATCH /updates" => json(r, try u.setDaily(r, actor.owner, (try c.take(struct { daily: bool })).daily)),
                    .@"POST /updates/check" => json(r, try u.check(r, actor.owner, true)),
                    else => {
                        const seen = (try c.take(struct { version: []const u8 })).version;
                        if ((std.unicode.utf8CountCodepoints(seen) catch 101) > 100) return r.unfit(422, "expected length <= 100");
                        try u.dismiss(r, actor.owner, seen);
                        return .{ .status = 204 };
                    },
                };
            },
            .@"GET /attachments/*/file", .@"GET /attachments/*/preview" => {
                const small = found.? == .@"GET /attachments/*/preview";
                const a, const f = try c.app.attachments.open(r, actor, id, small);
                return .{ .file = .{ .from = f, .about = a, .small = small } };
            },
            .@"DELETE /attachments/*" => {
                try c.app.attachments.delete(r, actor, c.client(), id);
                return .{ .status = 204 };
            },
            .@"GET /seats" => return beta.get(c),
            .@"POST /waiting" => return beta.askForSeat(c),
            .@"POST /waiting/confirm" => return beta.joinList(c),
            .@"POST /waiting/leave" => return beta.leaveList(c),
            .@"POST /cards/*/links" => return json(r, try b.createLink(r, actor, c.client(), id, try take(m.NewLink, r, body))),
            .@"POST /cards/*/links/title" => return json(r, .{ .title = try b.linkTitle(r, actor, id, (try take(m.Address, r, body)).url) }),
            .@"DELETE /links/*" => return change.save(Tx.deleteLink, .{id}),
            .@"POST /cards/*/comments" => return change.save(Tx.createComment, .{ id, try take(m.NewText, r, body) }),
            .@"PATCH /comments/*" => return change.save(Tx.updateComment, .{ id, try take(m.Text, r, body) }),
            .@"DELETE /comments/*" => return change.save(Tx.deleteComment, .{id}),
        }
    }

    // Pages

    fn session(c: *Call) E!Session {
        const app, const v, const r = .{ c.app, c.v, c.r };
        const teams = app.config.teams;
        var s: Session = .{
            .teams = truth(teams),
            .invitesEach = unless0(app.config.beta_invites_each),
            .boardPeople = unless0(app.config.board_people),
            .released = updates.isRelease(version),
            .oidcName = if (app.config.oidc) |p| p.name else null,
            .canEmail = app.mailer != null,
            .maxUploadMb = app.config.max_upload_mb,
            .terms = if (app.access.terms) |x| .{ .version = x.version, .url = x.url, .privacy = x.privacy } else null,
        };
        const account = try app.access.account(r) orelse {
            s.state = .setup;
            s.canSkip = truth(v.browser and v.not_local == null);
            s.notLocal = v.not_local;
            return s;
        };
        s.picks = truth(try app.trusts(r, v));
        if (v.actor) |a| {
            const p = v.person orelse try app.access.person(r, a.person);
            s.state = .open;
            s.person = try me(app, r, p);
            if (s.terms) |*x| x.changed = truth(try app.access.mustAgree(r, p.ref.id));
            s.readOnly = truth(a.read_only);
            s.commit = if (build.commit.len > 0) build.commit else null;
            s.oidcLinked = truth(app.linked(p));
            if (!p.named) s.hadBoards = truth(try app.boards.any(r, p.ref.id));
            if (v.person != null and p.owns()) {
                s.askLocal = truth(eql(u8, account.local_sign_in, "unset"));
                if (s.person.?.trusted) s.asks = try asking(app, r, p);
                if (!teams) s.update = try app.updates.notice(r);
            }
            return s;
        }
        if (v.paused) |p| {
            s.state, s.paused = .{ .paused, p };
            return s;
        }
        if (teams) {
            // It says nothing about who is here.
            s.oidcLinked = truth(s.oidcName != null);
            return s;
        }
        if (s.picks != null) s.state = .who;
        if (v.known) |p| s.known = try me(app, r, p);
        s.noPassword = true;
        var who: std.ArrayList(Session.Who) = .empty;
        for (try app.access.people(r, account.owner)) |p| {
            if (app.linked(p)) s.oidcLinked = true;
            if (p.password_hash.len > 0) s.noPassword = null;
            if (s.picks == null or p.invited()) continue;
            if (!p.named) s.hadBoards = truth(try app.boards.any(r, p.ref.id));
            try who.append(r.a, .{ .id = p.ref.id, .name = p.ref.name, .color = p.ref.color, .picture = p.ref.picture, .named = p.named, .locked = p.canSignIn(), .oidc = truth(p.canSignIn() and p.password_hash.len == 0) });
        }
        if (who.items.len > 0) s.people = who.items;
        return s;
    }

    fn me(app: *App, r: *Request, p: store.Person) E!Session.Me {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const is = try browsers.standing(c, r, p);
        return .{ .id = p.ref.id, .name = p.ref.name, .color = p.ref.color, .picture = p.ref.picture, .owner = p.owns(), .named = p.named, .hasPassword = p.password_hash.len > 0, .trusted = is == .trusted, .asked = if (is == .trusted) null else is, .recap = !p.quiet };
    }

    /// The names of those who ask the owner to be trusted, if there are any.
    fn asking(app: *App, r: *Request, owner: store.Person) E!?[]const []const u8 {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const all = try browsers.asks(c, r, owner.ref.id);
        if (all.len == 0) return null;
        const names = try r.a.alloc([]const u8, all.len);
        for (all, names) |b, *n| n.* = (try store.thePerson(c, r, b.person)).ref.name;
        return names;
    }

    /// True, or left out.
    fn truth(v: bool) ?bool {
        return if (v) true else null;
    }

    fn unless0(n: u32) ?u32 {
        return if (n > 0) n else null;
    }

    fn page(call: *Call, path: []const u8) E!Reply {
        const app, const r, const v = .{ call.app, call.r, call.v };
        const Boot = struct { session: Session, seq: i64 = 0, boards: ?[]const m.BoardSummary = null, board: ?m.BoardView = null, card: ?m.CardView = null };
        var boot: Boot = .{ .session = try session(call) };
        const open = boot.session.state == .open;
        var status: u16 = 200;
        var name: []const u8 = "";
        var scripts: []const []const u8 = &.{};
        if (!open or boot.session.askLocal != null or !boot.session.person.?.named or eql(u8, path, "/reset") or eql(u8, path, "/approve") or std.mem.startsWith(u8, path, "/join/") or std.mem.startsWith(u8, path, "/waiting")) {
            scripts = &.{"pages.js"};
        } else if (eql(u8, path, "/archive") or eql(u8, path, "/for-you")) {
            scripts = &.{"rest.js"};
        } else if (std.mem.startsWith(u8, path, "/settings")) {
            scripts = &.{"pages.js"};
        }
        if (open) if (app.boards.start(r, v.actor.?, path)) |s| {
            boot = .{ .session = boot.session, .seq = s.seq, .boards = s.boards, .board = s.board, .card = s.card };
            if (s.board) |b| name = b.board.name;
            if (s.card) |x| {
                name = x.card.title;
                scripts = &.{"rest.js"};
            }
        } else |e| {
            if (e != error.Known or (r.status != 404 and r.status != 422)) return e;
            status = 404;
            const c = try app.boards.db.read(r);
            defer app.boards.db.done(r, c);
            boot.seq = try store.lastSeq(c, r, v.actor.?.owner);
        };
        const other = app.web.elsewhere.load(.acquire) and std.mem.find(u8, call.q.text, "files=own") == null;
        try r.header("cache-control", "no-store");
        try r.header("content-security-policy", app.web.policy(other));
        return .{ .status = status, .kind = "text/html; charset=utf-8", .body = try app.web.page(r.a, other, name, scripts, try rules.json(r.a, boot)) };
    }

    // The live stream

    fn follow(app: *App, r: *Request, h: Headers, q: Query, peer: network.Address) E!*Stream {
        // Listening starts first, so nothing falls between that and what is read.
        const checks = app.boards.hub.join(app.io, app.streams_most) orelse return r.fail(503, rules.too_busy, .{});
        errdefer app.boards.hub.leave(app.io);
        const v = (try app.enter(r, "GET", q, h, "", peer)).v;
        if (v.failed) return stranger(r);
        const actor = v.actor orelse return stranger(r);
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const board = try q.get(r.a, "board");
        const on = if (board.len > 0) try boards.boardSeen(c, r, actor, board) else "";
        const after = try q.get(r.a, "after");
        const from = std.fmt.parseInt(i64, h.@"last-event-id", 10) catch
            if (after.len == 0 or eql(u8, after, "-1")) try store.lastSeq(c, r, actor.owner) else try q.number(r, "after");
        // These stay as long as the stream does.
        var keep: std.heap.ArenaAllocator = .init(app.gpa);
        errdefer keep.deinit();
        const k = keep.allocator();
        const headers = try h.copy(k);
        const share = try app.lanes.enter(lanes.keyOf(actor.person, actor.automated()));
        errdefer share.leave();
        if (!share.take(.streams, 1)) return r.fail(429, "You’re following the changes in too many places already. Close some of them.", .{});
        errdefer share.give(.streams, 1);
        const owner, const person, const who, const kept_board = .{ try k.dupe(u8, actor.owner), try k.dupe(u8, actor.person), try k.dupe(u8, actor.agent orelse actor.person), try k.dupe(u8, on) };
        const s = try k.create(Stream);
        const team = try app.streams.join(owner);
        s.* = .{
            .app = app,
            .keep = undefined,
            .headers = headers,
            .peer = peer,
            .visitor = .{ .how = v.how, .actor = .{ .owner = owner, .person = person } },
            .team = team,
            .share = share,
            .person = person,
            .who = who,
            .automated = actor.automated(),
            .board = kept_board,
            .after = from,
            .checks = checks,
        };
        s.keep = keep.state;
        return s;
    }
};

fn forAgents(p: []const u8) bool {
    return std.mem.startsWith(u8, p, "/oauth/") or std.mem.startsWith(u8, p, "/.well-known/oauth-");
}

fn isPage(p: []const u8) bool {
    const names: std.StaticStringMap(void) = comptime .initComptime(.{ .{"/"}, .{"/for-you"}, .{"/archive"}, .{"/settings"}, .{"/setup"}, .{"/sign-in"}, .{"/reset"}, .{"/approve"}, .{"/waiting"}, .{"/waiting/leave"} });
    return names.has(p) or std.mem.startsWith(u8, p, "/b/") or std.mem.startsWith(u8, p, "/settings/") or std.mem.startsWith(u8, p, "/join/");
}

test {
    _ = rules;
    _ = network;
    _ = access;
    _ = @import("limits.zig");
    _ = oidc;
    _ = oauth;
    _ = mcp;
    _ = browsers;
    _ = signs;
    _ = @import("copy.zig");
    _ = @import("sqlite.zig");
    _ = @import("patient.zig");
    _ = following;
    _ = image;
    _ = @import("files.zig");
    _ = upload;
    _ = Body;
    _ = @import("old.zig");
    _ = cdn;
    _ = lobby;
    _ = Spares;
    _ = Counted;
    _ = Room;
    _ = lanes;
    _ = Config;
    _ = @import("attachments.zig");
    _ = @import("mail.zig");
    _ = @import("gravatar.zig");
    _ = @import("description.zig");
    _ = @import("fetch.zig");
    _ = @import("url.zig");
    _ = @import("page.zig");
    _ = @import("titles.zig");
    _ = updates;
    _ = beta;
    _ = beta.Change;
    _ = storage;
    _ = reference;
}
