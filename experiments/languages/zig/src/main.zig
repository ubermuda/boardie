//! The core of Boardie's server in Zig: boards, cards, what is on them, and live updates, for the
//! same database, API, and web app as the Go server. An experiment, see ../../README.md.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const live = @import("live.zig");
const boards = @import("boards.zig");
const web = @import("web.zig");
const Request = rules.Request;
const E = Request.Error;
const Tx = boards.Tx;

/// Otherwise each thread, so each connection, holds 256 KB for showing where a crash was.
pub const std_options: std.Options = .{ .signal_stack_size = null };

const version = "dev";
const heartbeat: Io.Duration = .fromSeconds(15);
const max_body = 1 << 20;

extern "c" fn setlocale(category: c_int, name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn sigwait(set: *const std.posix.sigset_t, signal: *c_int) c_int;

pub fn main(init: std.process.Init) !void {
    const env = init.environ_map;
    const a = init.arena.allocator();
    const gpa = std.heap.smp_allocator;
    const url = env.get("BOARDIE_URL") orelse return error.UrlIsRequired;
    const database = env.get("BOARDIE_DATABASE_URL") orelse return error.DatabaseUrlIsRequired;
    const path = std.mem.cutPrefix(u8, database, "sqlite:") orelse return error.OnlySqlite;
    const listen = env.get("BOARDIE_LISTEN") orelse ":8080";
    const colon = std.mem.findScalarLast(u8, listen, ':') orelse return error.WrongListen;
    const address: Io.net.IpAddress = try .parse(if (colon == 0) "0.0.0.0" else listen[0..colon], try std.fmt.parseInt(u16, listen[colon + 1 ..], 10));
    // For capitals and small letters outside of ASCII.
    if (setlocale(0, "C.UTF-8") == null) return error.NoUtf8;

    // Only the main thread hears that it has to stop, so this comes before the others start.
    var signals = std.posix.sigemptyset();
    std.posix.sigaddset(&signals, .TERM);
    std.posix.sigaddset(&signals, .INT);
    std.posix.sigprocmask(std.posix.SIG.BLOCK, &signals, null);

    // Every connection has a thread.
    var threaded: Io.Threaded = .init(gpa, .{ .stack_size = 1 << 20 });
    const io = threaded.io();
    const app = try a.create(App);
    app.* = .{
        .io = io,
        .gpa = gpa,
        .boards = .{ .db = try .open(gpa, try a.dupeSentinel(u8, path, 0)), .hub = .{ .gpa = gpa } },
        .web = try .init(a, std.mem.trimEnd(u8, url, "/")),
    };
    var server = try address.listen(io, .{ .reuse_address = true });
    var all: Io.Group = .init;
    try all.concurrent(io, App.accept, .{ app, &server, &all });

    var signal: c_int = 0;
    _ = sigwait(&signals, &signal);
    // What is being saved is finished first.
    app.boards.db.writing.lockUncancelable(io);
    std.process.exit(0);
}

const Visitor = struct { actor: ?boards.Actor = null, signed_in: bool = false, failed: bool = false };

const Session = struct {
    state: []const u8,
    signedIn: bool,
    readOnly: ?bool = null,
    version: []const u8 = version,
    released: bool = false,
    canEmail: bool = false,
    maxUploadMb: u32 = 25,
    noPassword: ?bool = null,
};

/// What a request says, copied from the connection.
const Headers = struct {
    authorization: []const u8 = "",
    cookie: []const u8 = "",
    @"accept-encoding": []const u8 = "",
    @"last-event-id": []const u8 = "",
    @"sec-fetch-site": []const u8 = "",
    @"boardie-client": []const u8 = "",

    fn read(a: Allocator, request: *const std.http.Server.Request) Allocator.Error!Headers {
        var h: Headers = .{};
        var it = request.iterateHeaders();
        while (it.next()) |x| inline for (@typeInfo(Headers).@"struct".field_names) |name| {
            if (std.ascii.eqlIgnoreCase(name, x.name)) @field(h, name) = try a.dupe(u8, x.value);
        };
        return h;
    }
};

const Reply = struct { status: u16 = 200, kind: []const u8 = "", body: []const u8 = "", seq: i64 = 0 };

const Route = enum {
    @"GET /session",
    @"GET /boards",
    @"GET /boards/*",
    @"GET /boards/*/activity",
    @"GET /cards",
    @"GET /cards/*",
    @"GET /cards/*/history",
    @"PATCH /boards/*",
    @"POST /boards/*/activity/seen",
    @"POST /boards/*/lists",
    @"PATCH /lists/*",
    @"POST /lists/*/move",
    @"POST /lists/*/archive",
    @"POST /lists/*/restore",
    @"POST /lists/*/cards",
    @"PATCH /cards",
    @"PATCH /cards/*",
    @"POST /cards/*/move",
    @"POST /cards/*/archive",
    @"POST /cards/*/restore",
    @"POST /cards/*/checklists",
    @"PATCH /checklists/*",
    @"DELETE /checklists/*",
    @"POST /checklists/*/items",
    @"PATCH /items/*",
    @"DELETE /items/*",
    @"POST /cards/*/comments",
    @"PATCH /comments/*",
    @"DELETE /comments/*",

    /// The route and the ID in a path.
    fn find(method: []const u8, path: []const u8) struct { ?Route, []const u8 } {
        var b: [64]u8 = undefined;
        const from = 1 + (std.mem.findScalarPos(u8, path, 1, '/') orelse path.len);
        const to = if (from < path.len) std.mem.findScalarPos(u8, path, from, '/') orelse path.len else path.len;
        const name = if (from < path.len)
            std.fmt.bufPrint(&b, "{s} {s}*{s}", .{ method, path[0..from], path[to..] })
        else
            std.fmt.bufPrint(&b, "{s} {s}", .{ method, path });
        return .{ std.meta.stringToEnum(Route, name catch ""), if (from < path.len) path[from..to] else "" };
    }
};

const Query = struct {
    text: []const u8,

    fn next(q: *Query, a: Allocator) Allocator.Error!?[2][]const u8 {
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

    fn get(q: Query, a: Allocator, name: []const u8) Allocator.Error![]const u8 {
        var it = q;
        while (try it.next(a)) |p| if (eql(u8, p[0], name)) return p[1];
        return "";
    }

    fn number(q: Query, r: *Request, comptime name: []const u8) E!i64 {
        const s = try q.get(r.a, name);
        if (s.len == 0) return 0;
        return std.fmt.parseInt(i64, s, 10) catch r.unfit(422, "invalid " ++ name);
    }
};

const App = struct {
    io: Io,
    gpa: Allocator,
    boards: boards.Boards,
    web: web.Web,

    /// Memory of earlier requests, for the next ones.
    arenas: [4]std.heap.ArenaAllocator = undefined,
    arenas_len: usize = 0,
    arenas_lock: Io.Mutex = .init,

    fn takeArena(app: *App) std.heap.ArenaAllocator {
        app.arenas_lock.lockUncancelable(app.io);
        defer app.arenas_lock.unlock(app.io);
        if (app.arenas_len == 0) return .init(app.gpa);
        app.arenas_len -= 1;
        return app.arenas[app.arenas_len];
    }

    fn giveArena(app: *App, used: std.heap.ArenaAllocator) void {
        var arena = used;
        _ = arena.reset(.{ .retain_with_limit = 1 << 20 });
        app.arenas_lock.lockUncancelable(app.io);
        defer app.arenas_lock.unlock(app.io);
        if (app.arenas_len == app.arenas.len) return arena.deinit();
        app.arenas[app.arenas_len] = arena;
        app.arenas_len += 1;
    }

    fn accept(app: *App, server: *Io.net.Server, all: *Io.Group) void {
        while (true) {
            const stream = server.accept(app.io) catch |e| {
                std.log.err("accepting a connection: {t}", .{e});
                app.io.sleep(.fromMilliseconds(100), .awake) catch return;
                continue;
            };
            std.posix.setsockopt(stream.socket.handle, std.posix.IPPROTO.TCP, std.posix.TCP.NODELAY, std.mem.asBytes(&@as(c_int, 1))) catch {};
            all.concurrent(app.io, connection, .{ app, stream }) catch stream.close(app.io);
        }
    }

    fn connection(app: *App, stream: Io.net.Stream) void {
        defer stream.close(app.io);
        var in: [16 << 10]u8 = undefined;
        var out: [16 << 10]u8 = undefined;
        var reader = stream.reader(app.io, &in);
        var writer = stream.writer(app.io, &out);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        while (http.reader.state == .ready) {
            var request = http.receiveHead() catch return;
            app.handle(&request) catch return;
        }
    }

    const safe_headers = [_]std.http.Header{
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "referrer-policy", .value = "same-origin" },
        .{ .name = "x-frame-options", .value = "DENY" },
        .{ .name = "cross-origin-opener-policy", .value = "same-origin" },
    };

    fn respond(request: *std.http.Server.Request, status: u16, body: []const u8, headers: []const std.http.Header) !void {
        var all: [12]std.http.Header = undefined;
        @memcpy(all[0..4], &safe_headers);
        @memcpy(all[4..][0..headers.len], headers);
        try request.respond(body, .{ .status = @fromBackingInt(@intCast(status)), .extra_headers = all[0 .. 4 + headers.len] });
    }

    fn handle(app: *App, request: *std.http.Server.Request) !void {
        var arena = app.takeArena();
        var given = false;
        defer if (!given) app.giveArena(arena);
        const a = arena.allocator();
        const target = try a.dupe(u8, request.head.target);
        const mark = std.mem.findScalar(u8, target, '?') orelse target.len;
        const path = target[0..mark];
        const query: Query = .{ .text = target[@min(mark + 1, target.len)..] };
        const h: Headers = try .read(a, request);
        const method = request.head.method;

        if (eql(u8, path, "/healthz")) return respond(request, 200, "ok", &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }});
        if (!std.mem.startsWith(u8, path, "/api/") and !isPage(path)) return app.file(a, request, path, h);
        var r: Request = .{ .io = app.io, .a = a };
        if (method == .GET and eql(u8, path, "/api/v1/events")) {
            var s = app.follow(&r, h, query) catch |e| return failure(&r, request, e);
            // What came with the request isn't needed any more.
            given = true;
            app.giveArena(arena);
            defer s.leave();
            return s.run(request);
        }
        const reader = try request.readerExpectContinue(&.{});
        const body = reader.allocRemaining(a, .limited(max_body + 1)) catch |e| switch (e) {
            error.StreamTooLong => return failure(&r, request, r.fail(413, "The request is too large.", .{})),
            else => return e,
        };
        const reply = app.answer(&r, @tagName(method), path, query, h, body) catch |e| return failure(&r, request, e);

        var headers: std.ArrayList(std.http.Header) = try .initCapacity(a, 8);
        headers.appendAssumeCapacity(.{ .name = "vary", .value = "Accept-Encoding" });
        if (reply.kind.len > 0) headers.appendAssumeCapacity(.{ .name = "content-type", .value = reply.kind });
        if (reply.seq > 0) headers.appendAssumeCapacity(.{ .name = "boardie-seq", .value = try r.print("{d}", .{reply.seq}) });
        if (std.mem.startsWith(u8, reply.kind, "text/html")) {
            headers.appendAssumeCapacity(.{ .name = "cache-control", .value = "no-store" });
            headers.appendAssumeCapacity(.{ .name = "content-security-policy", .value = app.web.policy });
        }
        var content = reply.body;
        if (content.len >= 1024 and std.mem.find(u8, h.@"accept-encoding", "gzip") != null) {
            content = try gzip(a, content);
            headers.appendAssumeCapacity(.{ .name = "content-encoding", .value = "gzip" });
        }
        try respond(request, reply.status, content, headers.items);
    }

    /// Not inlined, because starting takes 224 KB of stack, which would stay with every connection.
    noinline fn gzip(a: Allocator, body: []const u8) ![]const u8 {
        const flate = std.compress.flate;
        var out: Io.Writer.Allocating = try .initCapacity(a, body.len / 6 + 64);
        // Too large for the stack.
        const z = try a.create(flate.Compress);
        z.* = try .init(&out.writer, try a.alloc(u8, flate.max_window_len), .gzip, .level_4);
        try z.writer.writeAll(body);
        try z.finish();
        return out.written();
    }

    fn failure(r: *Request, request: *std.http.Server.Request, e: E) !void {
        if (e == error.OutOfMemory) return e;
        const Problem = struct { title: []const u8, status: u16, detail: []const u8, errors: ?[]const struct { message: []const u8 } };
        const status: std.http.Status = @fromBackingInt(@intCast(r.status));
        const body = try rules.json(r.a, Problem{
            .title = status.phrase() orelse "",
            .status = r.status,
            .detail = r.message,
            .errors = if (r.wrong) |w| &.{.{ .message = w }} else null,
        });
        const headers = [_]std.http.Header{ .{ .name = "content-type", .value = "application/problem+json" }, .{ .name = "www-authenticate", .value = "Bearer" } };
        try respond(request, r.status, body, headers[0..if (r.status == 401) 2 else 1]);
    }

    fn file(app: *App, a: Allocator, request: *std.http.Server.Request, path: []const u8, h: Headers) !void {
        const asset = std.mem.startsWith(u8, path, "/assets/");
        const f = try app.web.file(a, path[1..], if (asset) h.@"accept-encoding" else "") orelse
            return respond(request, 404, if (asset) "404 page not found\n" else "There is nothing at this address.\n", &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }});
        var headers: std.ArrayList(std.http.Header) = try .initCapacity(a, 4);
        headers.appendAssumeCapacity(.{ .name = "content-type", .value = f.kind });
        if (asset) {
            headers.appendAssumeCapacity(.{ .name = "cache-control", .value = "public, max-age=31536000, immutable" });
            headers.appendAssumeCapacity(.{ .name = "vary", .value = "Accept-Encoding" });
        }
        if (f.encoding) |e| headers.appendAssumeCapacity(.{ .name = "content-encoding", .value = e });
        try respond(request, 200, f.bytes, headers.items);
    }

    // Who a request comes from

    /// A key that is refused leaves the reason in the request.
    fn identify(app: *App, r: *Request, h: Headers) E!Visitor {
        if (h.authorization.len > 0) {
            const at = std.mem.findScalar(u8, h.authorization, ' ') orelse 0;
            const key = if (std.ascii.eqlIgnoreCase(h.authorization[0..at], "bearer")) rules.trim(h.authorization[at..]) else "";
            const actor = app.checkKey(r, key) catch |e| {
                return if (e == error.Known and r.status != 500) .{ .failed = true } else e;
            };
            return .{ .actor = actor };
        }
        var it = std.mem.splitScalar(u8, h.cookie, ';');
        const cookie = while (it.next()) |c| {
            if (std.mem.cutPrefix(u8, std.mem.trim(u8, c, " "), "boardie=")) |t| break t;
        } else return .{};
        var hash: [32]u8 = undefined;
        Sha256.hash(cookie, &hash, .{});
        var b: [43]u8 = undefined;
        const token = std.base64.url_safe_no_pad.Encoder.encode(&b, &hash);
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        if (!try store.hasSession(c, r, token)) return .{};
        const account = try store.account(c, r) orelse return .{};
        return .{ .actor = .{ .owner = account.owner }, .signed_in = true };
    }

    fn checkKey(app: *App, r: *Request, key: []const u8) E!boards.Actor {
        if (!std.mem.startsWith(u8, key, "kb_")) return r.fail(401, "This access has ended. Connect again.", .{});
        var hash: [32]u8 = undefined;
        Sha256.hash(key, &hash, .{});
        const found = found: {
            const c = try app.boards.db.read(r);
            defer app.boards.db.done(r, c);
            break :found try store.agentByKey(c, r, &hash);
        };
        const g = found orelse return r.fail(401, "This key doesn’t work. It may have been disconnected.", .{});
        if (g.paused) return r.fail(403, "The owner has paused your access. Only they can resume it, in Settings, under “Agents and scripts”.", .{});
        const now = r.now();
        if (g.last_active == null or now.us - g.last_active.?.us > 60_000_000) {
            app.boards.db.writing.lockUncancelable(r.io);
            defer app.boards.db.writing.unlock(r.io);
            try store.touchAgent(&app.boards.db.writer, r, g.id, now);
        }
        return .{ .owner = g.owner, .agent = g.id, .name = g.name, .color = g.color, .icon = g.icon, .read_only = g.read_only };
    }

    // Answers

    fn answer(app: *App, r: *Request, method: []const u8, path: []const u8, query: Query, h: Headers, body: []const u8) E!Reply {
        if (std.mem.cutPrefix(u8, path, "/api/v1")) |rest| return app.api(r, method, rest, query, h, body);
        if (isPage(path)) return app.page(r, path, h);
        return nothing(r);
    }

    fn nothing(r: *Request) E {
        return r.fail(404, "There is nothing at this address.", .{});
    }

    fn json(r: *Request, v: anytype) E!Reply {
        return .{ .kind = "application/json", .body = try rules.json(r.a, v) };
    }

    fn take(comptime T: type, r: *Request, body: []const u8) E!T {
        if (body.len == 0) return r.fail(400, "request body is required", .{});
        return std.json.parseFromSliceLeaky(T, r.a, body, .{}) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.SyntaxError, error.UnexpectedEndOfInput => r.unfit(400, @errorName(e)),
            else => r.unfit(422, @errorName(e)),
        };
    }

    fn api(app: *App, r: *Request, method: []const u8, path: []const u8, q: Query, h: Headers, body: []const u8) E!Reply {
        const v = try app.identify(r, h);
        const found, const id = Route.find(method, path);
        if (found == .@"GET /session") return json(r, try app.session(r, v));
        if (v.failed) return error.Known;
        const actor = v.actor orelse return r.fail(401, "Sign in, or use a valid key.", .{});
        const b = &app.boards;
        if (!eql(u8, method, "GET")) {
            const site = h.@"sec-fetch-site";
            if (v.signed_in and site.len > 0 and !eql(u8, site, "same-origin") and !eql(u8, site, "none")) return r.fail(403, "This request came from another website.", .{});
            if (actor.read_only) return r.fail(403, "You have read-only access, so you can’t change anything. The owner can change that in Settings, under “Agents and scripts”.", .{});
        }
        const change: Change = .{ .app = app, .r = r, .actor = actor, .client = if (h.@"boardie-client".len <= 64) h.@"boardie-client" else "" };
        switch (found orelse return nothing(r)) {
            .@"GET /session" => unreachable,
            .@"GET /boards" => return json(r, try b.boards(r, actor)),
            .@"GET /boards/*" => {
                var lists: std.ArrayList([]const u8) = .empty;
                var it = q;
                while (try it.next(r.a)) |p| if (eql(u8, p[0], "list")) try lists.append(r.a, p[1]);
                var part: boards.Part = .{ .lists = lists.items };
                var include = std.mem.splitScalar(u8, try q.get(r.a, "include"), ',');
                while (include.next()) |x| {
                    if (eql(u8, x, "descriptions")) part.descriptions = true;
                    if (eql(u8, x, "comments")) part.comments = true;
                }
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
            .@"GET /cards/*" => return json(r, try b.card(r, actor, id)),
            .@"GET /cards/*/history" => {
                const before = try q.get(r.a, "before");
                return json(r, try b.history(r, actor, id, if (before.len > 0) before else null));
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
            .@"POST /lists/*/cards" => return change.save(Tx.createCard, .{ id, try take(m.NewCard, r, body) }),
            .@"PATCH /cards" => {
                const all = (try take(m.CardChanges, r, body)).cards;
                if (all.len == 0 or all.len > 100) return r.unfit(422, "expected between 1 and 100 cards");
                return change.save(Tx.updateCards, .{all});
            },
            .@"PATCH /cards/*" => return change.save(Tx.updateCard, .{ id, try take(m.CardPatch, r, body) }),
            .@"POST /cards/*/move" => {
                const to = try take(m.MoveCard, r, body);
                return change.save(Tx.moveCard, .{ id, to.listId, m.Placement{ .after = to.after, .first = to.first } });
            },
            .@"POST /cards/*/archive" => return change.save(Tx.archiveCard, .{id}),
            .@"POST /cards/*/restore" => return change.save(Tx.restoreCard, .{id}),
            .@"POST /cards/*/checklists" => return change.save(Tx.createChecklist, .{ id, try take(m.NewChecklist, r, body) }),
            .@"PATCH /checklists/*" => return change.save(Tx.renameChecklist, .{ id, try take(m.Name, r, body) }),
            .@"DELETE /checklists/*" => return change.save(Tx.deleteChecklist, .{id}),
            .@"POST /checklists/*/items" => return change.save(Tx.createItem, .{ id, try take(m.NewText, r, body) }),
            .@"PATCH /items/*" => return change.save(Tx.updateItem, .{ id, try take(m.ItemPatch, r, body) }),
            .@"DELETE /items/*" => return change.save(Tx.deleteItem, .{id}),
            .@"POST /cards/*/comments" => return change.save(Tx.createComment, .{ id, try take(m.NewText, r, body) }),
            .@"PATCH /comments/*" => return change.save(Tx.updateComment, .{ id, try take(m.Text, r, body) }),
            .@"DELETE /comments/*" => return change.save(Tx.deleteComment, .{id}),
        }
    }

    const Change = struct {
        app: *App,
        r: *Request,
        actor: boards.Actor,
        client: []const u8,

        fn save(c: Change, comptime f: anytype, args: anytype) E!Reply {
            const d = try c.app.boards.change(c.r, c.actor, c.client, f, args);
            if (@TypeOf(d.value) == void) return .{ .status = 204, .seq = d.seq };
            var reply = try json(c.r, d.value);
            reply.seq = d.seq;
            return reply;
        }
    };

    // Pages

    fn session(app: *App, r: *Request, v: Visitor) E!Session {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const account = try store.account(c, r);
        return .{
            .state = if (account == null) "setup" else if (v.actor == null) "signed-out" else "open",
            .signedIn = v.signed_in,
            .readOnly = if (v.actor != null and v.actor.?.read_only) true else null,
            .noPassword = if (account != null and !account.?.has_password) true else null,
        };
    }

    fn page(app: *App, r: *Request, path: []const u8, h: Headers) E!Reply {
        const Boot = struct { session: Session, seq: i64 = 0, boards: ?[]const m.BoardSummary = null, board: ?m.BoardView = null, card: ?m.CardView = null };
        const v = try app.identify(r, h);
        var boot: Boot = .{ .session = try app.session(r, v) };
        const open = eql(u8, boot.session.state, "open");
        var status: u16 = 200;
        var name: []const u8 = "";
        var scripts: []const []const u8 = &.{};
        if (!open or eql(u8, path, "/reset") or eql(u8, path, "/approve")) {
            scripts = &.{ "gate.js", "settings.js" };
        } else if (eql(u8, path, "/archive")) {
            scripts = &.{"rest.js"};
        } else if (std.mem.startsWith(u8, path, "/settings")) {
            scripts = &.{"settings.js"};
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
        return .{ .status = status, .kind = "text/html; charset=utf-8", .body = try app.web.page(r.a, name, scripts, try rules.json(r.a, boot)) };
    }

    // The live stream

    fn follow(app: *App, r: *Request, h: Headers, q: Query) E!Stream {
        // Listening starts first, so nothing falls between that and what is read.
        var news = app.boards.hub.follow(app.io);
        errdefer news.leave(app.io);
        const v = try app.identify(r, h);
        if (v.failed) return error.Known;
        const actor = v.actor orelse return r.fail(401, "Sign in, or use a valid key.", .{});
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        const board = try q.get(r.a, "board");
        const on = if (board.len > 0) try boards.boardId(c, r, actor.owner, board) else "";
        const after = try q.get(r.a, "after");
        const from = std.fmt.parseInt(i64, h.@"last-event-id", 10) catch
            if (after.len == 0 or eql(u8, after, "-1")) try store.lastSeq(c, r, actor.owner) else try q.number(r, "after");
        // These stay as long as the stream does.
        var keep: std.heap.ArenaAllocator = .init(app.gpa);
        errdefer keep.deinit();
        const k = keep.allocator();
        const headers: Headers = .{ .authorization = try k.dupe(u8, h.authorization), .cookie = try k.dupe(u8, h.cookie) };
        const owner, const kept_board = .{ try k.dupe(u8, actor.owner), try k.dupe(u8, on) };
        return .{ .app = app, .keep = keep, .headers = headers, .owner = owner, .automated = actor.automated(), .board = kept_board, .after = from, .news = news };
    }
};

fn isPage(p: []const u8) bool {
    const names: std.StaticStringMap(void) = comptime .initComptime(.{ .{"/"}, .{"/archive"}, .{"/settings"}, .{"/setup"}, .{"/sign-in"}, .{"/reset"}, .{"/approve"} });
    return names.has(p) or std.mem.startsWith(u8, p, "/b/") or std.mem.startsWith(u8, p, "/settings/");
}

const Stream = struct {
    app: *App,
    keep: std.heap.ArenaAllocator,
    headers: Headers,
    owner: m.Id,
    automated: bool,
    board: m.Id,
    after: i64,
    news: live.Follower,

    fn leave(s: *Stream) void {
        s.news.leave(s.app.io);
        s.keep.deinit();
    }

    fn wants(s: *const Stream, hidden: bool, board: []const u8) bool {
        return !(s.automated and hidden) and (s.board.len == 0 or eql(u8, s.board, board));
    }

    fn run(s: *Stream, request: *std.http.Server.Request) !void {
        const io = s.app.io;
        var body = try request.respondStreaming(&.{}, .{ .respond_options = .{ .extra_headers = &(App.safe_headers ++ [_]std.http.Header{
            .{ .name = "content-type", .value = "text/event-stream" },
            .{ .name = "cache-control", .value = "no-store" },
            .{ .name = "x-accel-buffering", .value = "no" },
        }) } });
        const w = &body.writer;
        try s.greet(w);
        try body.flush();
        var checked: Io.Clock.Timestamp = .now(io, .awake);
        var said = checked;
        var behind = true;
        while (true) {
            if (checked.untilNow(io).raw.nanoseconds >= heartbeat.nanoseconds) {
                if (!try s.welcome()) return body.end();
                checked = .now(io, .awake);
            }
            if (behind) {
                behind = try s.catchUp(w);
            } else switch (s.news.hear(io, said.addDuration(.{ .raw = heartbeat, .clock = .awake }))) {
                .nothing => try w.writeAll("event: ping\ndata: {}\n\n"),
                .behind => {
                    behind = true;
                    continue;
                },
                .said => |e| {
                    defer e.drop(s.app.gpa);
                    if (e.seq <= s.after) continue;
                    if (e.seq != s.after + 1) {
                        behind = true;
                        continue;
                    }
                    s.after = e.seq;
                    if (!s.wants(e.hidden, e.board)) continue;
                    try w.print("event: change\nid: {d}\ndata: {s}\n\n", .{ e.seq, e.payload });
                },
            }
            try body.flush();
            said = .now(io, .awake);
        }
    }

    fn greet(s: *Stream, w: *Io.Writer) !void {
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        const c = try s.app.boards.db.read(&r);
        defer s.app.boards.db.done(&r, c);
        try w.print("event: ping\ndata: {{\"seq\":{d},\"version\":\"" ++ version ++ "\"}}\n\n", .{try store.lastSeq(c, &r, s.owner)});
    }

    /// Whether whoever follows still may.
    fn welcome(s: *Stream) !bool {
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        return (try s.app.identify(&r, s.headers)).actor != null;
    }

    /// Sends events from the database, and says whether there may be more.
    fn catchUp(s: *Stream, w: *Io.Writer) !bool {
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        const rows, const last = read: {
            const c = try s.app.boards.db.read(&r);
            defer s.app.boards.db.done(&r, c);
            break :read .{ try store.eventsSince(c, &r, s.owner, s.after, 50), try store.lastSeq(c, &r, s.owner) };
        };
        if (if (rows.len > 0) rows[0].seq != s.after + 1 else last != s.after) {
            s.after = last;
            try w.print("event: reset\ndata: {{\"seq\":{d}}}\n\n", .{last});
            return true;
        }
        for (rows) |row| {
            s.after = row.seq;
            const Head = struct { type: []const u8 = "", boardId: []const u8 = "", seen: ?m.Seen = null };
            const e = std.json.parseFromSliceLeaky(Head, r.a, row.payload, .{ .ignore_unknown_fields = true }) catch Head{};
            if (s.wants(e.seen != null or std.mem.startsWith(u8, e.type, "agent."), e.boardId)) {
                try w.print("event: change\nid: {d}\ndata: {s}\n\n", .{ row.seq, row.payload });
            }
        }
        return rows.len == 50;
    }
};

test {
    _ = rules;
}
