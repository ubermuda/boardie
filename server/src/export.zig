//! Everything that a person can see, in one zip for them to keep: see internal/export in the Go server. It is
//! written while it is read, one card at a time, because all of it together can be too much to hold in
//! memory. Each download has a thread, since it can take as long as somebody needs to save it.
const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const boards = @import("boards.zig");
const network = @import("address").network;
const zip = @import("zip.zig");
const App = main.App;
const Connection = @import("lobby.zig").Connection;
const Request = rules.Request;
const E = rules.Request.Error;

pub const path = "/api/v1/me/export";

/// Those who are downloading. Each has one at a time.
pub const Exports = struct {
    /// So that they can't take all threads and connections.
    const most = 64;

    all: [most]?[36]u8 = @splat(null),
    lock: Io.Mutex = .init,

    fn enter(x: *Exports, r: *Request, person: m.Id) E!usize {
        x.lock.lockUncancelable(r.io);
        defer x.lock.unlock(r.io);
        var free: ?usize = null;
        for (&x.all, 0..) |*p, i| if (p.*) |*id| {
            if (eql(u8, id, person)) return r.fail(429, "Your data is being downloaded already. Wait until that is done, then try again.", .{});
        } else {
            free = i;
        };
        const i = free orelse return r.fail(503, rules.too_busy, .{});
        x.all[i] = person[0..36].*;
        return i;
    }

    fn leave(x: *Exports, io: Io, i: usize) void {
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        x.all[i] = null;
    }
};

/// What Boardie knows about somebody, besides what is on boards.
const Account = struct {
    exportedAt: m.Time,
    from: []const u8,
    id: m.Id,
    name: []const u8,
    color: []const u8,
    email: ?[]const u8,
    password: bool,
    openIdConnect: ?[]const u8,
    owner: bool,
    createdAt: m.Time,
    lastActiveAt: ?m.Time,
    acceptedTerms: ?[]const store.Agreed,
    invited: []const struct { name: []const u8, invitedAt: m.Time },
    agentsAndScripts: []const m.Agent,

    fn of(app: *App, r: *Request, p: store.Person) E!Account {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const terms = try store.termsOf(c, r, p.ref.id);
        var invited: std.ArrayList(@typeInfo(@FieldType(Account, "invited")).pointer.child) = .empty;
        for (try store.people(c, r, p.owner)) |x| if (x.by(p.ref.id)) try invited.append(r.a, .{ .name = x.ref.name, .invitedAt = x.created_at });
        return .{
            .exportedAt = r.now(),
            .from = app.config.url,
            .id = p.ref.id,
            .name = p.ref.name,
            .color = p.ref.color,
            .email = some(p.email),
            .password = p.password_hash.len > 0,
            .openIdConnect = some(p.oidc_issuer),
            .owner = p.owns(),
            .createdAt = p.created_at,
            .lastActiveAt = p.last_active_at,
            .acceptedTerms = if (terms.len > 0) terms else null,
            .invited = invited.items,
            .agentsAndScripts = try store.agents(c, r, p.ref.id),
        };
    }
};

fn some(s: []const u8) ?[]const u8 {
    return if (s.len > 0) s else null;
}

/// One download, from the request until all of it was taken.
pub const Download = struct {
    /// How long somebody can have lost access before it stops, in ms.
    const often = 5000;
    /// How long somebody may take nothing.
    const patience = 60_000;

    app: *App,
    /// Holds all of it.
    keep: std.heap.ArenaAllocator.State,
    place: usize,
    headers: main.Headers,
    peer: network.Address,
    visitor: main.Visitor,
    actor: boards.Actor,
    at: m.Time,
    account: []const u8,
    picture: ?[]const u8,
    socket: Io.net.Stream = undefined,
    /// What the connection didn't take yet of the beginning.
    first: []const u8 = "",
    asked: i64,

    /// Makes one for whoever sent the request. It also works while their team is paused, because it only gets
    /// their data out.
    pub fn begin(app: *App, r: *Request, h: main.Headers, q: main.Query, peer: network.Address) E!*Download {
        const v = (try app.enter(r, "GET", q, h, "", peer)).v;
        if (v.failed) return App.stranger(r);
        const p = v.person orelse v.held orelse {
            if (v.actor == null) return App.stranger(r);
            return r.fail(403, "Only a person can do this.", .{});
        };
        const account: Account = try .of(app, r, p);
        const picture: ?[]const u8 = if (p.ref.picture == null) null else app.access.picture(r, p.owner, p.ref.id) catch |e| if (e == error.Known and r.status == 404) null else return e;

        var keep: std.heap.ArenaAllocator = .init(app.gpa);
        errdefer keep.deinit();
        const k = keep.allocator();
        const d = try k.create(Download);
        const kept: store.Person = .{ .ref = .{ .id = try k.dupe(u8, p.ref.id), .name = "", .color = "" }, .owner = try k.dupe(u8, p.owner), .created_at = p.created_at };
        d.* = .{
            .app = app,
            .keep = undefined,
            .place = undefined,
            .headers = try h.copy(k),
            .peer = peer,
            .visitor = if (v.held != null) .{ .held = kept } else .{ .how = v.how, .actor = .of(kept) },
            .actor = .of(kept),
            .at = account.exportedAt,
            .account = try pretty(k, account, ""),
            .picture = if (picture) |x| try k.dupe(u8, x) else null,
            .asked = now(app.io),
        };
        d.place = try app.exports.enter(r, d.actor.person);
        d.keep = keep.state;
        return d;
    }

    pub fn leave(d: *Download) void {
        const app = d.app;
        app.exports.leave(app.io, d.place);
        d.keep.promote(app.gpa).deinit();
    }

    /// The beginning of the answer, still by the thread of the connection.
    pub fn greet(d: *Download, r: *Request, http: *std.http.Server.Request, safe: []const std.http.Header, from: *Connection) !void {
        var b: [27]u8 = undefined;
        const headers = try std.mem.concat(r.a, std.http.Header, &.{ safe, r.headers.items, &.{
            .{ .name = "content-type", .value = "application/zip" },
            .{ .name = "content-disposition", .value = try r.print("attachment; filename=\"boardie-{s}.zip\"", .{d.at.text(&b)[0..10]}) },
        } });
        // From here on this file writes the pieces itself.
        _ = try http.respondStreaming(&.{}, .{ .respond_options = .{ .keep_alive = false, .extra_headers = headers } });
        try http.server.out.flush();
        var keep = d.keep.promote(d.app.gpa);
        defer d.keep = keep.state;
        d.first = try keep.allocator().dupe(u8, from.rest.items[from.sent..]);
        d.socket = from.stream;
    }

    /// Writes all of it. The connection ends afterwards.
    pub fn run(d: *Download) void {
        const app = d.app;
        const socket = d.socket;
        _ = app.busy.fetchAdd(1, .acq_rel);
        defer _ = app.busy.fetchSub(1, .acq_rel);
        const done = if (d.write()) true else |e| failed: {
            if (e != error.Left) std.log.warn("a download of somebody’s data ended early: {t}", .{e});
            break :failed false;
        };
        d.leave();
        if (done) if (Connection.new(app, socket)) |c| {
            c.last = true;
            return app.lobby.enter(c);
        } else |_| {};
        // So that the browser says that it failed, and doesn't keep half of it.
        const linger: std.posix.linger = .{ .onoff = 1, .linger = 0 };
        std.posix.setsockopt(socket.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&linger)) catch {};
        socket.close(app.io);
    }

    fn write(d: *Download) !void {
        try d.send(d.first);
        var room: [32 << 10]u8 = undefined;
        var out: Pieces = .{ .d = d, .writer = .{ .vtable = &.{ .drain = Pieces.drain }, .buffer = &room } };
        // What went wrong is with whoever sends it.
        d.fill(&out.writer) catch |e| return if (e == error.WriteFailed) out.wrong orelse e else e;
        try d.send("0\r\n\r\n");
    }

    fn fill(d: *Download, out: *Io.Writer) !void {
        const app = d.app;
        var z: zip.Writer = try .init(app.gpa, out);
        defer z.deinit();
        try z.add("account.json", .deflate, d.at, d.account);
        if (d.picture) |x| try z.add("picture.jpg", .store, d.at, x);
        // For what all boards need, for one of them, and for one card.
        var whole, var some_of, var one = .{ app.takeArena(), app.takeArena(), app.takeArena() };
        defer for ([_]*@TypeOf(whole){ &whole, &some_of, &one }) |x| app.giveArena(x.*);
        var w: Writer = .{ .d = d, .zip = &z, .one = &one, .missing = .empty, .a = whole.allocator() };
        var r: Request = .{ .io = app.io, .a = whole.allocator() };
        for (try app.boards.mine(&r, d.actor.person)) |id| {
            some_of.reset();
            w.board(some_of.allocator(), id) catch |e| if (e != error.Gone) return e;
        }
        if (w.missing.items.len > 0) try z.add("missing files.txt", .deflate, d.at, w.missing.items);
        try z.finish();
        try out.flush();
    }

    /// Whether it may go on. Nobody may have a connection to the database while it asks.
    fn check(d: *Download) error{ Ended, Stopping }!void {
        const app = d.app;
        if (app.stopping.load(.acquire)) return error.Stopping;
        const time = now(app.io);
        if (time - d.asked < often) return;
        var arena = app.takeArena();
        defer app.giveArena(arena);
        var r: Request = .{ .io = app.io, .a = arena.allocator() };
        const v = app.identify(&r, d.headers, d.headers.visit(d.peer)) catch return error.Ended;
        if (!d.visitor.holds(v)) return error.Ended;
        d.asked = time;
    }

    fn send(d: *Download, bytes: []const u8) error{ Ended, Stopping, Left }!void {
        const socket = d.socket.socket.handle;
        var sent: usize = 0;
        var since = now(d.app.io);
        while (sent < bytes.len) {
            try d.check();
            const n = linux.sendto(socket, bytes[sent..].ptr, bytes.len - sent, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL, null, 0);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    sent += n;
                    since = now(d.app.io);
                },
                .INTR => {},
                .AGAIN => {
                    if (now(d.app.io) - since > patience) return error.Left;
                    var polls = [_]std.posix.pollfd{.{ .fd = socket, .events = std.posix.POLL.OUT, .revents = 0 }};
                    _ = std.posix.poll(&polls, 1000) catch return error.Left;
                },
                else => return error.Left,
            }
        }
    }
};

fn now(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

/// Sends what is written in pieces, because nobody knows yet how long all of it is.
const Pieces = struct {
    d: *Download,
    wrong: ?error{ Ended, Stopping, Left } = null,
    writer: Io.Writer,

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const p: *Pieces = @alignCast(@fieldParentPtr("writer", w));
        try p.piece(w.buffered());
        w.end = 0;
        for (data[0 .. data.len - 1]) |x| try p.piece(x);
        for (0..splat) |_| try p.piece(data[data.len - 1]);
        return Io.Writer.countSplat(data, splat);
    }

    fn piece(p: *Pieces, bytes: []const u8) Io.Writer.Error!void {
        if (bytes.len == 0) return; // that would be the end
        var b: [20]u8 = undefined;
        for ([_][]const u8{ std.fmt.bufPrint(&b, "{x}\r\n", .{bytes.len}) catch unreachable, bytes, "\r\n" }) |x| p.d.send(x) catch |e| {
            p.wrong = e;
            return error.WriteFailed;
        };
    }
};

/// A file on a card, and where it is in the zip.
const Attached = struct { id: m.Id, name: []const u8, size: i64, type: []const u8, createdAt: m.Time, file: []const u8 };

const Writer = struct {
    d: *Download,
    zip: *zip.Writer,
    /// Emptied after each card.
    one: *@import("room.zig"),
    /// The files that aren't there any more, one on each line.
    missing: std.ArrayList(u8),
    /// For those.
    a: Allocator,

    /// Reads and writes one board. What was deleted since, or isn't theirs any more, is left out.
    fn board(w: *Writer, a: Allocator, id: m.Id) !void {
        const app = w.d.app;
        var r: Request = .{ .io = app.io, .a = a };
        const b = app.boards.whole(&r, w.d.actor, id) catch |e| return gone(&r, e);
        const folder = try r.print("{s}/", .{try clean(a, try r.print("{s} {s}", .{ b.board.code, b.board.name }))});
        var names: Names = .{ .a = a };
        // In the order of the cards. Those of cards that go in the meantime are left out.
        var files: std.ArrayList(struct { card: m.Id, on: []const Attached }) = .empty;

        try w.zip.begin(try r.print("{s}board.json", .{folder}), .deflate, r.now());
        try w.zip.put(try startJson(a, b));
        var first = true;
        for (b.lists) |l| for (l.cards) |id_of| {
            const c, const one = try w.card(id_of) orelse continue;
            const on = try a.alloc(Attached, c.attachments.len);
            for (c.attachments, on) |f, *o| o.* = .{
                .id = try a.dupe(u8, f.id),
                .name = try a.dupe(u8, f.name),
                .size = f.size,
                .type = try a.dupe(u8, f.type),
                .createdAt = f.createdAt,
                .file = try r.print("files/{s}", .{try names.next(try r.print("{s} {s}", .{ c.card.code, f.name }))}),
            };
            if (on.len > 0) try files.append(a, .{ .card = id_of, .on = on });
            if (!first) try w.zip.put(",");
            first = false;
            try w.zip.put(try pretty(one, Card{ .of = c, .files = on }, "    "));
        };
        try w.zip.put("  ]\n}\n");
        try w.zip.end();

        // A second time, because a zip has one file after the other.
        try w.zip.begin(try r.print("{s}board.md", .{folder}), .deflate, r.now());
        try w.zip.put(try startText(a, b));
        var left = files.items;
        for (b.lists) |l| {
            var begun = false;
            for (l.cards) |id_of| {
                const on: []const Attached = if (left.len > 0 and eql(u8, left[0].card, id_of)) on: {
                    defer left = left[1..];
                    break :on left[0].on;
                } else &.{};
                const c, const one = try w.card(id_of) orelse continue;
                if (!begun) try w.zip.put(try std.fmt.allocPrint(one, "\n## {s}\n\n{s}", .{ try rules.joined(one, l.list.name), try archived(one, l.list.archivedAt) }));
                begun = true;
                try w.zip.put(try cardText(one, c, on));
            }
        }
        try w.zip.end();

        for (files.items) |f| for (f.on) |x| try w.copy(try r.print("{s}{s}", .{ folder, x.file }), x);
    }

    /// Reads one card, unless it is gone, and gives the memory that holds it. Both last until the next one.
    fn card(w: *Writer, id: m.Id) !?struct { boards.WholeCard, Allocator } {
        try w.d.check();
        w.one.reset();
        var r: Request = .{ .io = w.d.app.io, .a = w.one.allocator() };
        return .{ w.d.app.boards.wholeCard(&r, w.d.actor, id) catch |e| return if (gone(&r, e) == error.Gone) null else e, r.a };
    }

    fn copy(w: *Writer, name: []const u8, f: Attached) !void {
        try w.d.check();
        w.one.reset();
        const app = w.d.app;
        var r: Request = .{ .io = app.io, .a = w.one.allocator() };
        const found = app.attachments.find(&r, w.d.actor, f.id) catch |e| if (gone(&r, e) == error.Gone) null else return e;
        const from = found orelse return w.missing.print(w.a, "{s}\n", .{name});
        defer from.close(app.io);
        // Most files are pictures and such, which don't get smaller.
        try w.zip.begin(name, .store, f.createdAt);
        var room: [64 << 10]u8 = undefined;
        var at: u64 = 0;
        while (true) {
            const n = from.readPositionalAll(app.io, &room, at) catch |e| {
                std.log.warn("reading {s}: {t}", .{ f.id, e });
                return error.Unreadable;
            };
            try w.zip.put(room[0..n]);
            at += n;
            if (n < room.len) break;
        }
        try w.zip.end();
    }

    fn gone(r: *const Request, e: E) (E || error{Gone}) {
        return if (e == error.Known and r.status == 404) error.Gone else e;
    }
};

// The JSON

/// JSON over several lines, which all but the first start with indent. It ends with a line break.
fn pretty(a: Allocator, v: anytype, comptime indent: []const u8) Allocator.Error![]const u8 {
    const text = std.json.Stringify.valueAlloc(a, v, .{ .whitespace = .indent_2, .emit_null_optional_fields = false }) catch return error.OutOfMemory;
    // Texts have none of their own.
    const moved = if (indent.len > 0) try std.mem.replaceOwned(u8, a, text, "\n", "\n" ++ indent) else text;
    return std.mem.concat(a, u8, &.{ moved, "\n" });
}

fn startJson(a: Allocator, b: boards.Whole) Allocator.Error![]const u8 {
    const lists = try a.alloc(m.List, b.lists.len);
    for (b.lists, lists) |l, *o| o.* = l.list;
    return std.mem.concat(a, u8, &.{ "{\n  \"board\": ", try pretty(a, b.board, "  "), ",\n  \"people\": ", try pretty(a, b.people, "  "), ",\n  \"lists\": ", try pretty(a, lists, "  "), ",\n  \"cards\": [" });
}

const Card = struct {
    of: boards.WholeCard,
    files: []const Attached,

    pub fn jsonStringify(x: Card, w: anytype) !void {
        const c = x.of;
        try w.beginObject();
        try fields(c.card, w, "comments"); // which is only how many
        try w.objectField("description");
        try w.write(c.description);
        try w.objectField("checklists");
        try w.beginArray();
        for (c.checklists) |k| {
            try w.beginObject();
            try w.objectField("name");
            try w.write(k.name);
            try w.objectField("items");
            try w.beginArray();
            for (c.items) |i| if (eql(u8, i.checklistId, k.id)) try w.write(.{ .text = i.text, .done = i.done });
            try w.endArray();
            try w.endObject();
        }
        try w.endArray();
        inline for (.{ "links", "comments" }) |name| {
            try w.objectField(name);
            try w.write(@field(c, name));
        }
        try w.objectField("files");
        try w.write(x.files);
        try w.objectField("history");
        try w.beginArray();
        for (c.history) |h| {
            try w.beginObject();
            try fields(h.entry, w, "");
            if (h.previous.len > 0) {
                try w.objectField("previousDescription");
                try w.write(h.previous);
            }
            try w.endObject();
        }
        try w.endArray();
        try w.endObject();
    }

    /// Writes what something has as a part of something else.
    fn fields(v: anytype, w: anytype, comptime but: []const u8) !void {
        inline for (comptime std.meta.fieldNames(@TypeOf(v))) |name| if (comptime !eql(u8, name, but)) {
            const x = @field(v, name);
            if (@typeInfo(@TypeOf(x)) != .optional or x != null) {
                try w.objectField(name);
                try w.write(x);
            }
        };
    }
};

// The text, for people

fn startText(a: Allocator, b: boards.Whole) Allocator.Error![]const u8 {
    var people: std.ArrayList(u8) = .empty;
    var saved: std.ArrayList(u8) = .empty;
    // board.json has what they filter by.
    for (std.json.parseFromSliceLeaky([]const m.View, a, b.board.views.text, .{}) catch &.{}, 0..) |v, i| try saved.print(a, "{s}{s}", .{ if (i > 0) ", " else "Views: ", v.name });
    if (saved.items.len > 0) try saved.append(a, '\n');
    for (b.people, 0..) |p, i| try people.print(a, "{s}{s}", .{ if (i > 0) ", " else "", p.name });
    return std.fmt.allocPrint(a, "# {s}\n\n{s}On this board: {s}\n{s}", .{ try rules.joined(a, b.board.name), try archived(a, b.board.archivedAt), try rules.joined(a, people.items), saved.items });
}

fn cardText(a: Allocator, c: boards.WholeCard, files: []const Attached) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "\n### {s} {s}\n\n{s}", .{ c.card.code, try rules.joined(a, c.card.title), try archived(a, c.card.archivedAt) });
    if (c.card.assignee) |x| try out.print(a, "Assigned to {s}.\n\n", .{try called(a, x)});
    if (c.card.due) |x| try out.print(a, "Due {s}.\n\n", .{x});
    if (c.card.labels) |x| {
        const all = std.json.parseFromSliceLeaky([]const []const u8, a, x.text, .{}) catch &.{};
        for (all, 0..) |l, i| try out.print(a, "{s}{s}", .{ if (i > 0) ", " else "Labels: ", l });
        try out.appendSlice(a, "\n\n");
    }
    if (c.description.len > 0) try out.print(a, "{s}\n\n", .{c.description});
    for (c.checklists) |k| {
        try out.print(a, "**{s}**\n\n", .{try rules.joined(a, k.name)});
        for (c.items) |i| if (eql(u8, i.checklistId, k.id)) try out.print(a, "- [{s}] {s}\n", .{ if (i.done) "x" else " ", try rules.joined(a, i.text) });
        try out.append(a, '\n');
    }
    for (c.links) |l| try out.print(a, "Link: [{s}](<{s}>)\n\n", .{ try rules.joined(a, l.name), l.url });
    for (c.comments) |x| {
        var b: [20]u8 = undefined;
        try out.print(a, "**{s}**, {s}:\n\n> {s}\n\n", .{ try called(a, x.author), when(&b, x.createdAt), try std.mem.replaceOwned(u8, a, x.text, "\n", "\n> ") });
    }
    for (files) |f| try out.print(a, "File: [{s}](<{s}>)\n\n", .{ try rules.joined(a, f.name), f.file });
    return out.items;
}

fn called(a: Allocator, x: m.ActorRef) Allocator.Error![]const u8 {
    const whose = x.@"for" orelse return rules.joined(a, x.name);
    return rules.joined(a, try std.mem.concat(a, u8, &.{ x.name, " for ", whose }));
}

/// Such as 2026-12-28 14:05 UTC.
fn when(b: *[20]u8, t: m.Time) []const u8 {
    var whole: [27]u8 = undefined;
    const text = t.text(&whole);
    return std.fmt.bufPrint(b, "{s} {s} UTC", .{ text[0..10], text[11..16] }) catch unreachable;
}

fn archived(a: Allocator, at: ?m.Time) Allocator.Error![]const u8 {
    var b: [20]u8 = undefined;
    return std.fmt.allocPrint(a, "{s}{s}{s}", if (at) |t| .{ "Archived on ", when(&b, t), ".\n\n" } else .{ "", "", "" });
}

// Names of files

/// Makes a name that can be used on any computer, and stays in its folder.
fn clean(a: Allocator, given: []const u8) Allocator.Error![]const u8 {
    var all: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < given.len) {
        const n = std.unicode.utf8ByteSequenceLength(given[i]) catch 1;
        const x = given[i..@min(i + n, given.len)];
        const c = std.unicode.utf8Decode(x) catch {
            i += 1;
            continue;
        };
        i += n;
        switch (c) {
            '<', '>', ':', '"', '/', '\\', '|', '?', '*' => try all.append(a, '-'),
            0...' ' - 1, 0x7f...0x9f => {},
            0x202a...0x202e, 0x2066...0x2069 => {}, // these turn text around
            else => try all.appendSlice(a, x),
        }
    }
    const name, var end = split(all.items);
    if ((std.unicode.utf8CountCodepoints(end) catch 0) > 20) end = "";
    const start = rules.atMost(if (end.len > 0) name else all.items, 80);
    const s = std.mem.trim(u8, try std.mem.concat(a, u8, &.{ start, end }), " .");
    const base = std.mem.trim(u8, s[0 .. std.mem.findScalar(u8, s, '.') orelse s.len], " ");
    // Windows keeps some names for itself.
    const reserved = [_][]const u8{ "CON", "PRN", "AUX", "NUL" };
    const taken = for (reserved) |x| {
        if (std.ascii.eqlIgnoreCase(base, x)) break true;
    } else base.len == 4 and base[3] >= '1' and base[3] <= '9' and (std.ascii.eqlIgnoreCase(base[0..3], "COM") or std.ascii.eqlIgnoreCase(base[0..3], "LPT"));
    return if (s.len == 0 or taken) std.mem.concat(a, u8, &.{ "_", s }) else s;
}

/// The part before the last dot, and the rest.
fn split(s: []const u8) [2][]const u8 {
    const dot = std.mem.findScalarLast(u8, s, '.') orelse s.len;
    return .{ s[0..dot], s[dot..] };
}

/// The names in a folder. Some computers can't tell capitals apart.
const Names = struct {
    a: Allocator,
    all: std.StringHashMapUnmanaged(void) = .empty,

    fn next(n: *Names, given: []const u8) Allocator.Error![]const u8 {
        var s = try clean(n.a, given);
        const base, const end = split(s);
        var i: usize = 2;
        while (true) : (i += 1) {
            if (!(try n.all.getOrPut(n.a, try rules.lower(n.a, s))).found_existing) return s;
            s = try std.fmt.allocPrint(n.a, "{s} ({d}){s}", .{ base, i, end });
        }
    }
};

fn many(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime var all: []const u8 = "";
    inline for (0..n) |_| all = all ++ s;
    return all;
}

test clean {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{
        .{ "a.txt", "a.txt" },      .{ "../../etc/passwd", "-..-etc-passwd" }, .{ "C:\\x", "C--x" },                .{ "con", "_con" },
        .{ "NUL.txt", "_NUL.txt" }, .{ "lpt9.a.b", "_lpt9.a.b" },              .{ "Console", "Console" },           .{ "", "_" },
        .{ "...", "_" },            .{ "end. ", "end" },                       .{ "a\u{202e}gnp.exe", "agnp.exe" }, .{ "a\x00\nb", "ab" },
        .{ many("é", 300) ++ ".pdf", many("é", 80) ++ ".pdf" },
        .{ "a\xffb\xc3", "ab" },
    }) |x| try t.expectEqualStrings(x[1], try clean(a, x[0]));
    var all: Names = .{ .a = a };
    for ([_][]const u8{ "A.txt", "A (2).txt", "A (3).txt" }) |want| try t.expectEqualStrings(want, try all.next("A.txt"));
    try t.expectEqualStrings("a (2) (2).TXT", try all.next("a (2).TXT"));
}

test pretty {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("{\n    \"a\": 1,\n    \"b\": [\n      \"x\\ny\"\n    ]\n  }\n", try pretty(arena.allocator(), .{ .a = @as(u8, 1), .b = [_][]const u8{"x\ny"}, .c = @as(?[]const u8, null) }, "  "));
}
