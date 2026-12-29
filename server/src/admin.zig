//! The separate, private page for whoever runs the hosted beta. See ADR-026.
const std = @import("std");
const Io = std.Io;
const rules = @import("rules.zig");
const access = @import("access.zig");
const beta = @import("beta.zig");
const boards = @import("boards.zig");
const Config = @import("config.zig").Config;
const Mailer = @import("mail.zig").Mailer;
const build = @import("build_options");
const apart = @import("outside").apart;
const gpa = std.heap.smp_allocator;
const R = *rules.Request;
const S = []const u8;

pub const Admin = struct {
    io: Io,
    config: Config,
    hosts: S,
    boards: boards.Boards,
    beta: beta.Beta,
    access: access.Access,
    mailer: Mailer,
    open: std.atomic.Value(u32) = .init(0),
    stopping: std.atomic.Value(bool) = .init(false),
    requests: Io.Group = .init,
    health: @import("admin_health.zig").Cache = .{},
    sending: @import("admin_invites.zig").Sending = .{},
    fetch: @import("outside").fetch.Fetch,

    pub fn init(r: R, config: Config, hosts: S) !*Admin {
        if (!config.teams) return error.RequiresBoardieTeams;
        const a = try r.a.create(Admin);
        a.* = .{
            .io = r.io,
            .config = config,
            .hosts = hosts,
            .boards = .{ .db = try @import("main.zig").App.openDatabase(r, gpa, config.database), .hub = .{ .gpa = gpa, .bell = -1 }, .most_people = config.board_people },
            .beta = .{ .b = &a.boards, .teams = true, .each = config.beta_invites_each },
            .access = undefined,
            .mailer = .{ .smtp = config.smtp.?, .home = config.url, .host = config.hostname },
            .fetch = .init(gpa, r.io),
        };
        a.boards.signs = .{ .gpa = gpa, .hub = &a.boards.hub };
        a.boards.text = .init(gpa, config.team_text_mb, "This team is full.");
        a.boards.events = .init(gpa, config.team_text_mb);
        a.access = .{ .b = &a.boards, .teams = true, .issuer = if (config.oidc) |o| o.issuer else "", .cookies = try access.Access.secret(&a.boards, r, "browsers"), .door = a.beta.door(), .terms = config.terms, .mailer = &a.mailer };
        if (try a.access.misfit(r)) |why| {
            std.log.err("{s}", .{why});
            return error.WrongSetting;
        }
        return a;
    }

    /// Call after the listener has stopped. A timed-out database probe can
    /// outlive the page that asked for it. Leave its connection to the OS.
    pub fn close(a: *Admin) void {
        if (a.open.load(.acquire) != 0) return;
        a.health.lock.lockUncancelable(a.io);
        defer a.health.lock.unlock(a.io);
        if (a.health.checking != null) return;
        a.boards.db.close(a.io);
    }
};

extern fn admin_start() c_int;
extern fn admin_wait() void;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    var threaded: Io.Threaded = .init(gpa, .{ .stack_size = 1 << 20 });
    // A completed group can still have a worker freeing its task. Keep the IO
    // allocator alive until those workers have stopped too.
    defer threaded.deinit();
    var calls: Io.VTable = undefined;
    const io = if (@import("builtin").os.tag == .linux) @import("old.zig").fit(threaded.io(), &calls) else threaded.io();
    const args = try init.minimal.args.toSlice(a);
    if (args.len == 2 and std.mem.eql(u8, args[1], apart.command)) return apart.answerOne(gpa, io, a, false);
    if (admin_start() != 0) return error.Starting;
    if (build.testing and args.len == 2 and eq(args[1], "--cases")) return @import("admin_tests.zig").list(io);
    const env = init.environ_map;
    var r: rules.Request = .{ .io = io, .a = a };
    const listen = env.get("BOARDIE_ADMIN_LISTEN") orelse "";
    const addr = private(if (listen.len == 0) "127.0.0.1:8099" else listen) orelse {
        std.log.err("BOARDIE_ADMIN_LISTEN can’t be {s}: this page has no sign-in, so it only listens on this computer, or on an IP address in a private network", .{listen});
        return error.WrongSetting;
    };
    const config = try Config.load(a, env);
    if (build.testing and args.len == 3 and eq(args[1], "--test")) return @import("admin_tests.zig").run(&r, config, args[2]);
    if (!config.teams) std.log.err("this page is for a server with several teams, with BOARDIE_TEAMS=true", .{});
    const admin = try Admin.init(&r, config, env.get("BOARDIE_ADMIN_HOSTS") orelse "");
    var listener = try addr.listen(io, .{ .reuse_address = true });
    var tasks: Io.Group = .init;
    try tasks.concurrent(io, accept, .{ admin, &listener });
    std.log.info("ready, listening on {f}, version {s}", .{ addr, build.version });
    admin_wait();
    admin.stopping.store(true, .release);
    tasks.cancel(io);
    for (0..50) |_| {
        if (admin.open.load(.acquire) == 0) break;
        io.sleep(.fromMilliseconds(100), .awake) catch break;
    }
    // As in the server, the process ends here even if one request is stuck.
    admin.close();
    std.process.exit(0);
}

const network = @import("address").network;
const request = @import("request");
const Query = request.Query;
const pages = @import("admin_pages.zig");
const invites = @import("admin_invites.zig");
const E = rules.Request.Error;
fn eq(x: S, y: S) bool {
    return std.mem.eql(u8, x, y);
}

pub fn private(listen: S) ?Io.net.IpAddress {
    const colon = std.mem.findScalarLast(u8, listen, ':') orelse return null;
    const host = listen[0..colon];
    if (host.len == 0 or listen.len == colon + 1) return null;
    const addr = if (eq(host, "localhost"))
        Io.net.IpAddress.parse("127.0.0.1", std.fmt.parseInt(u16, listen[colon + 1 ..], 10) catch return null) catch return null
    else
        Io.net.IpAddress.parseLiteral(listen) catch return null;
    const ip = network.Address.from(addr);
    if (ip.loopback()) return addr;
    for ([_]S{ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7" }) |s| {
        if (network.Range.parse(s).?.has(ip)) return addr;
    }
    return null;
}

fn accept(a: *Admin, listener: *Io.net.Server) void {
    while (!a.stopping.load(.acquire)) {
        const stream = listener.accept(a.io) catch {
            a.io.sleep(.fromMilliseconds(100), .awake) catch return;
            continue;
        };
        if (a.open.fetchAdd(1, .acq_rel) >= 64) {
            _ = a.open.fetchSub(1, .acq_rel);
            stream.close(a.io);
            continue;
        }
        a.requests.concurrent(a.io, connection, .{ a, stream }) catch {
            _ = a.open.fetchSub(1, .acq_rel);
            stream.close(a.io);
        };
    }
}

fn connection(a: *Admin, stream: Io.net.Stream) void {
    defer _ = a.open.fetchSub(1, .acq_rel);
    defer stream.close(a.io);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var r: rules.Request = .{ .io = a.io, .a = arena.allocator() };
    serve(a, &r, stream) catch |err| switch (err) {
        error.HttpConnectionClosing, error.ReadFailed, error.WriteFailed => {},
        else => std.log.warn("admin connection: {t}", .{err}),
    };
}

fn serve(a: *Admin, r: R, stream: Io.net.Stream) !void {
    var incoming: [64 << 10]u8 = undefined;
    var outgoing: [8192]u8 = undefined;
    var in: request.Patient = undefined;
    in.init(stream, a.io, &incoming);
    in.allow(10);
    var out = stream.writer(a.io, &outgoing);
    var server = std.http.Server.init(in.reader(), &out.interface);
    var req = try server.receiveHead();
    if (!request.clear(req.head_buffer)) return req.respond("Bad request", .{ .status = .bad_request, .keep_alive = false });
    const method = req.head.method;
    const target = try r.a.dupe(u8, req.head.target);
    const h = try request.Headers.read(r.a, req.head_buffer);
    var mode: S = "";
    var headers = req.iterateHeaders();
    while (headers.next()) |item| {
        if (std.ascii.eqlIgnoreCase(item.name, "sec-fetch-mode")) mode = try r.a.dupe(u8, item.value);
    }
    var body: S = "";
    if (method == .POST) {
        in.until += 10000;
        var room: [4096]u8 = undefined;
        const reader = try req.readerExpectContinue(&room);
        const bytes = reader.allocRemaining(r.a, .limited(64 << 10)) catch return req.respond("Bad form", .{ .status = .payload_too_large, .keep_alive = false });
        if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(h.@"content-type", ';'), "application/x-www-form-urlencoded")) body = bytes;
    }
    const response = try answer(a, r, method, target, h, mode, body);
    try r.header("content-type", response.kind);
    try r.header("content-security-policy", "default-src 'none'; style-src 'self' 'unsafe-inline'; script-src 'self'; font-src 'self'; img-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'");
    try r.header("x-content-type-options", "nosniff");
    try r.header("referrer-policy", "same-origin");
    try r.header("cache-control", "no-store");
    if (response.to.len > 0) try r.header("location", response.to);
    try req.respond(response.body, .{ .status = @fromBackingInt(@intCast(response.status)), .keep_alive = false, .extra_headers = r.headers.items });
}

pub const Response = struct {
    status: u16 = 200,
    kind: S = "text/html; charset=utf-8",
    body: S = "",
    to: S = "",
};

fn allowed(host: S, names: S) bool {
    const name = network.withoutPort(host);
    if (name.len == 0) return false;
    if (host[0] == '[') {
        const end = std.mem.findScalar(u8, host, ']') orelse return false;
        if (end + 1 < host.len and host[end + 1] != ':') return false;
    }
    for ([_]S{ "localhost", "127.0.0.1", "::1" }) |own| if (std.ascii.eqlIgnoreCase(own, name)) return true;
    var it = std.mem.tokenizeAny(u8, names, ", ");
    while (it.next()) |own| if (std.ascii.eqlIgnoreCase(own, name)) return true;
    return false;
}

pub fn number(s: S) usize {
    const digits = std.mem.cutPrefix(u8, s, "+") orelse s;
    for (digits) |d| if (!std.ascii.isDigit(d)) return 0;
    return std.fmt.parseInt(usize, digits, 10) catch 0;
}

pub fn answer(a: *Admin, r: R, method: std.http.Method, target: S, h: request.Headers, mode: S, body: S) E!Response {
    if (!allowed(h.host, a.hosts)) return .{ .status = 421, .body = "This page doesn’t open with this name. List it in BOARDIE_ADMIN_HOSTS." };
    var parts = std.mem.splitScalar(u8, target, '?');
    const path = parts.first();
    const query: Query = .{ .text = parts.rest() };
    const site = h.@"sec-fetch-site";
    if (((eq(site, "cross-site") or eq(site, "same-site")) and (!eq(mode, "navigate") or query.text.len > 0)) or h.foreign(@tagName(method))) return .{ .status = 403, .body = "This request came from another website." };
    if (method == .GET or method == .HEAD) {
        if (std.mem.cutPrefix(u8, path, "/files/")) |file| {
            for (@import("admin_files").files) |f| if (eq(f.name, file)) {
                const ext = std.fs.path.extension(file);
                const kind: S = if (eq(ext, ".css")) "text/css" else if (eq(ext, ".woff2")) "font/woff2" else if (eq(ext, ".js")) "text/javascript" else if (eq(ext, ".svg")) "image/svg+xml" else "text/plain";
                return .{ .kind = kind, .body = f.bytes };
            };
        }
        if (eq(path, "/")) return pages.show(a, r, .seats, "", query, "");
        if (eq(path, "/teams")) return pages.show(a, r, .teams, "", query, "");
        if (eq(path, "/health")) return pages.show(a, r, .health, "", query, "");
        if (std.mem.cutPrefix(u8, path, "/teams/")) |owner| return pages.show(a, r, .team, owner, query, "");
    } else if (method == .POST) {
        const form: Query = .{ .text = body };
        var owner: S = "";
        change(a, r, path, form, &owner) catch |err| {
            if (err == error.OutOfMemory) return err;
            return pages.show(a, r, if (owner.len == 0) .seats else .team, owner, query, try form.get(r.a, "email"));
        };
        return .{ .status = 303, .to = if (owner.len == 0) "/" else try r.print("/teams/{s}", .{owner}) };
    }
    return .{ .status = 404, .body = "Not found" };
}

fn change(a: *Admin, r: R, path: S, form: Query, owner: *S) E!void {
    if (eq(path, "/seats")) {
        const n = number(try form.get(r.a, "seats"));
        if (n < 1 or n > 1000000) return r.fail(400, "Enter how many seats to add, from 1 to 1000000.", .{});
        return a.beta.setSeats(r, .{ .add = @intCast(n) });
    }
    if (eq(path, "/waiting/first")) return invites.change(a, r, .first, "", form);
    if (eq(path, "/invitations")) return invites.change(a, r, .address, "", form);
    var parts = std.mem.splitScalar(u8, path, '/');
    if (parts.first().len == 0) {
        const area = parts.next() orelse "";
        const id = parts.next() orelse "";
        const op = parts.rest();
        if (eq(area, "waiting") and eq(op, "invite")) return invites.change(a, r, .invite, id, form);
        if (eq(area, "waiting") and eq(op, "remove")) return invites.change(a, r, .remove, id, form);
        if (eq(area, "invitations") and eq(op, "again")) return invites.change(a, r, .again, id, form);
        if (eq(area, "invitations") and eq(op, "withdraw")) return invites.change(a, r, .withdraw, id, form);
        if (eq(area, "teams") and (eq(op, "pause") or eq(op, "resume"))) {
            owner.* = id;
            try pages.find(a, r, id);
            if (eq(op, "resume")) return a.access.resumeTeam(r, id);
            const message = try form.get(r.a, "message");
            if (!std.unicode.utf8ValidateSlice(message)) return r.fail(400, "Enter a valid message.", .{});
            return a.access.pauseTeam(r, id, try std.mem.replaceOwned(u8, r.a, message, "\r\n", "\n"));
        }
    }
    return r.fail(404, "Not found", .{});
}
