//! One case per fresh database. The SMTP and HTTP fixtures listen on loopback.
//! The admin program contacts them from its usual helper processes.
const std = @import("std");
const Io = std.Io;
const admin = @import("admin.zig");
const rules = @import("rules.zig");
const Config = @import("config.zig").Config;
const store = @import("store.zig");
const boards = @import("boards.zig");
const Access = @import("access.zig").Access;
const invites = @import("admin_invites.zig");
const pages = @import("admin_pages.zig");
const Request = rules.Request;
const S = []const u8;
const Headers = @import("request").Headers;
const nobody = "0197b2c4-5d6e-7f80-9a1b-2c3d4e5f6071";

fn check(ok: bool) !void {
    if (!ok) return error.WrongAnswer;
}
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn has(text: S, part: S) bool {
    return std.mem.find(u8, text, part) != null;
}
fn contains(text: S, parts: []const S) !void {
    for (parts) |part| if (!has(text, part)) {
        std.debug.print("Missing {s}: {s}\n", .{ part, text });
        return error.Missing;
    };
}

const Page = struct {
    a: *admin.Admin,
    r: *Request,

    fn send(p: Page, method: std.http.Method, path: S, h: Headers, mode: S, form: S, status: u16) !S {
        var r: Request = .{ .io = p.r.io, .a = p.r.a };
        const got = try admin.answer(p.a, &r, method, path, h, mode, form);
        if (got.status != status) {
            std.debug.print("{s} {s} got {d}, wanted {d}: {s}\n", .{ @tagName(method), path, got.status, status, got.body });
            return error.WrongStatus;
        }
        return got.body;
    }
    fn get(p: Page, path: S, parts: []const S) !S {
        const text = try p.send(.GET, path, .{ .host = "localhost:8099" }, "", "", 200);
        try contains(text, parts);
        return text;
    }
    fn post(p: Page, path: S, form: S) !void {
        _ = try p.send(.POST, path, .{ .host = "localhost:8099" }, "", form, 303);
    }
    fn refused(p: Page, path: S, form: S, status: u16, parts: []const S) !void {
        try contains(try p.send(.POST, path, .{ .host = "localhost:8099" }, "", form, status), parts);
    }
    fn team(p: Page, name: S) !store.Person {
        var person = (try p.a.access.addTeam(p.r, name)).person;
        person.email = try p.r.print("{s}@example.com", .{try rules.lower(p.r.a, name)});
        person.password_hash = "hash";
        const c = &p.a.boards.db.writer;
        try store.updatePerson(c, p.r, person);
        try store.touchPerson(c, p.r, person.ref.id, p.r.now());
        _ = try p.a.boards.change(p.r, .of(person), "", boards.Tx.createBoard, .{@import("model.zig").NewBoard{ .name = "zebra plans" }});
        _ = try p.a.boards.change(p.r, .of(person), "", Access.invite, .{ &p.a.access, try p.r.print("{s}’s friend", .{name}), "" });
        return person;
    }
    fn waits(p: Page, names: []const S) !void {
        for (names, 0..) |name, index| {
            const email = try p.r.print("{s}@example.com", .{name});
            const at = @import("model.zig").Time{ .us = p.r.now().us + @as(i64, @intCast(index)) * 1000000 };
            _ = try p.a.boards.db.writer.run(p.r, "INSERT INTO waiting (id,email,at) VALUES (?1,?2,?3)", .{ try p.r.newId(), email, at });
        }
    }
    fn list(p: Page, want: S) ![]invites.Waiting {
        const all = try invites.waiting(p.a, p.r);
        var names: std.ArrayList(u8) = .empty;
        for (all, 0..) |w, i| {
            if (i > 0) try names.append(p.r.a, ' ');
            try names.appendSlice(p.r.a, std.mem.cutSuffix(u8, w.email, "@example.com").?);
        }
        if (!eq(names.items, want)) {
            std.debug.print("Waiting: {s}, wanted {s}\n", .{ names.items, want });
            return error.WrongList;
        }
        return all;
    }
    fn sent(p: Page, n: usize, email: S) !invites.Invitation {
        const all = try invites.invitations(p.a, p.r);
        try check(all.len == n);
        for (all) |item| if (eq(item.email, email)) return item;
        return error.Missing;
    }
    fn expire(p: Page, i: invites.Invitation) !void {
        try store.setInvite(&p.a.boards.db.writer, p.r, i.id, "past", .{ .us = p.r.now().us - 3600000000 }, i.email);
    }
};

const Case = enum { pages, private, host, timing, health, days, invitations, refused, again, twice, outage, pagination, terms, command };

pub fn list(io: Io) !void {
    inline for (@typeInfo(Case).@"enum".field_names) |field| try Io.File.stdout().writeStreamingAll(io, field ++ "\n");
}

// Each case runs in its own process. Hold the calendar still while rendering
// relative dates, but leave monotonic time alone for database timeouts.
var clock: Io = undefined;
var instant: Io.Timestamp = undefined;
fn fixedDate(_: ?*anyopaque, kind: Io.Clock) Io.Timestamp {
    return if (kind == .real) instant else kind.now(clock);
}

pub fn run(r: *Request, settings: Config, name: S) !void {
    const case = std.meta.stringToEnum(Case, name) orelse return error.UnknownCase;
    clock = r.io;
    var table = clock.vtable.*;
    defer r.io = clock;
    if (case == .terms or case == .days or case == .pages) {
        instant = Io.Clock.real.now(clock);
        table.now = fixedDate;
        r.io.vtable = &table;
    }
    var config = settings;
    if (case == .terms) config.terms = .{ .version = "2", .url = "https://example.com/terms", .privacy = "https://example.com/privacy" };
    var tasks: Io.Group = .init;
    defer tasks.cancel(r.io);
    var listener: Io.net.Server = undefined;
    switch (case) {
        .invitations, .refused, .again, .twice, .health => {
            listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(r.io, .{});
            config.smtp.?.port = listener.socket.address.getPort();
            try tasks.concurrent(r.io, fixture, .{ r.io, &listener, case == .health });
        },
        else => {},
    }
    const a = try admin.Admin.init(r, config, "admin.example.com");
    defer a.close();
    const p: Page = .{ .a = a, .r = r };
    switch (case) {
        .pages => try testPages(p),
        .private => {
            for ([_]S{ "127.0.0.1:8099", "localhost:1", "[::1]:1", "10.0.0.5:1", "192.168.1.2:1", "100.101.1.2:1", "[fd00::1]:1" }) |x| try check(admin.private(x) != null);
            for ([_]S{ ":8099", "0.0.0.0:8099", "[::]:8099", "[::ffff:0.0.0.0]:1", "203.0.113.5:1", "[2001:db8::1]:1", "example.com:1", "8099" }) |x| try check(admin.private(x) == null);
        },
        .host => {
            for ([_]S{ "localhost:8099", "127.0.0.1", "[::1]:8099", "Admin.example.com" }) |x| _ = try p.send(.GET, "/", .{ .host = x }, "", "", 200);
            for ([_]S{ "evil.example.com", "localhost.evil.com:8099", "" }) |x| _ = try p.send(.GET, "/", .{ .host = x }, "", "", 421);
            for ([_]Headers{ .{ .origin = "https://evil.example.com" }, .{ .@"sec-fetch-site" = "cross-site" }, .{ .@"sec-fetch-site" = "same-site" }, .{ .origin = "null" } }) |given| {
                var h = given;
                h.host = "localhost:8099";
                _ = try p.send(.POST, "/seats", h, "", "seats=5", 403);
            }
            _ = try p.get("/", &.{"No limit on seats"});
        },
        .timing => {
            for ([_]struct { S, S, S, u16 }{
                .{ "cross-site", "no-cors", "/teams", 403 },  .{ "same-site", "cors", "/teams", 403 },                  .{ "cross-site", "navigate", "/teams?find=linda", 403 },
                .{ "cross-site", "navigate", "/teams", 200 }, .{ "same-origin", "navigate", "/teams?find=linda", 200 }, .{ "none", "navigate", "/teams?find=linda", 200 },
            }) |x| _ = try p.send(.GET, x[2], .{ .host = "localhost", .@"sec-fetch-site" = x[0] }, x[1], "", x[3]);
        },
        .health => {
            _ = try p.get("/health", &.{ "Doesn’t answer at http://localhost:1", "Something to look at", "free", "Database" });
            a.config.url = try r.print("http://127.0.0.1:{d}", .{config.smtp.?.port});
            _ = try p.get("/health", &.{"Doesn’t answer at http://localhost:1"});
            a.health.at = null;
            _ = try p.get("/health", &.{"Version 1.2.3"});
        },
        .days => {
            try check(eq(try pages.day(r, r.now(), false), "Today"));
            try check(eq(try pages.day(r, .{ .us = r.now().us - 86400000000 }, false), "Yesterday"));
            try check(eq(try pages.day(r, @import("model.zig").Time.parse("2020-02-03T12:00:00Z"), false), "Feb 3, 2020"));
            try check(eq(try pages.day(r, null, false), "Never") and pages.percent(0, 5) == 1 and pages.percent(5 << 20, 5) == 100 and pages.mb(1) == 1 and eq(try pages.size(r, 5 << 30), "5.0 GB"));
        },
        .invitations => try testInvitations(p),
        .refused => {
            try p.post("/seats", "seats=9");
            try p.waits(&.{ "bad1", "bad2", "bad3", "ann", "ben" });
            try p.refused("/waiting/first", "many=5", 400, &.{"0 of 5 were invited"});
            try p.post("/waiting/first", "many=2");
            _ = try p.list("bad1 bad2 bad3");
            try p.refused("/waiting/first", "many=3", 400, &.{"0 of 3 were invited"});
        },
        .again => try askingAgain(p),
        .twice => try twice(p),
        .outage => {
            try p.post("/seats", "seats=9");
            try p.waits(&.{ "ann", "ben", "cat", "dan" });
            try p.refused("/waiting/first", "many=4", 400, &.{ "0 of 4 were invited", "9 seats left" });
            try check((try invites.invitations(a, r)).len == 0);
        },
        .pagination => {
            try p.post("/seats", "seats=9");
            var names: [60]S = undefined;
            for (&names, 0..) |*x, i| x.* = try r.print("p{d}", .{i});
            try p.waits(&names);
            try check(!has(try p.get("/", &.{ "p49@", "Show 10 more" }), "p50@"));
            _ = try p.get("/?show=100", &.{"p59@"});
        },
        .terms => {
            const linda = try p.team("Linda");
            const url = try r.print("/teams/{s}", .{linda.ref.id});
            _ = try p.get(url, &.{ "Accepted the terms", "Not yet" });
            for ([_]S{ "1", "2" }, 0..) |version, i| try store.acceptTerms(&a.boards.db.writer, r, linda.ref.id, .{ .version = version, .at = .{ .us = r.now().us - @as(i64, @intCast(1 - i)) * 1000000 } });
            try check(!has(try p.get(url, &.{"Version 2, today"}), "Version 1"));
        },
        .command => {
            const linda = try p.team("Linda");
            _ = try p.get(try r.print("/teams/{s}", .{linda.ref.id}), &.{"boardie delete-team linda@example.com<"});
            for ([_]S{ "a;reboot@example.com", "$(reboot)@example.com", "`reboot`@example.com", "--yes@example.com", "a b@example.com", "" }) |wrong| try check(eq(try pages.command(r, wrong, "7"), "boardie delete-team 7"));
        },
    }
}

fn testPages(p: Page) !void {
    const r = p.r;
    _ = try p.get("/", &.{"No limit on seats"});
    _ = try p.get("/teams", &.{"There are no teams yet"});
    try p.post("/seats", "seats=10");
    try p.post("/seats", "seats=5");
    const linda = try p.team("Linda");
    const omar = try p.team("<b>Omar");
    _ = try p.a.access.addTeam(r, "Kei");
    _ = try p.get("/", &.{ "10 seats left", "left of 15" });
    for ([_]S{ "", "0", "-3", "x", "99999999" }) |wrong| try p.refused("/seats", try r.print("seats={s}", .{wrong}), 400, &.{ "Enter how many seats", "10 seats left" });
    const url = try r.print("/teams/{s}", .{linda.ref.id});
    const all = try p.get("/teams", &.{ ">Linda<", "linda@example.com", "&lt;b&gt;Omar", "Today" });
    const one = try p.get(url, &.{ "Linda’s team", "Linda’s friend has an open invitation from Linda" });
    for ([_]S{ "zebra", "Kei", "<b>Omar", "hash" }) |secret| try check(!has(all, secret) and !has(one, secret));
    try check(!has(try p.get("/teams?find=LINDA@", &.{">Linda<"}), "Omar"));
    _ = try p.get("/teams?find=nobody", &.{"Nobody here has"});
    for ([_]S{ "/teams/" ++ nobody, "/teams/x" }) |missing| {
        _ = try p.send(.GET, missing, .{ .host = "localhost" }, "", "", 404);
        try p.refused(try r.print("{s}/pause", .{missing}), "", 404, &.{});
    }
    const pause = try r.print("{s}/pause", .{url});
    try p.post(pause, "message=Write+to+us.%0D%0A%3Ci%3ESoon");
    try check(eq((try p.a.access.paused(r, linda.ref.id)).?.message.?, "Write to us.\n<i>Soon"));
    try check(try p.a.access.paused(r, omar.ref.id) == null);
    _ = try p.get(url, &.{ "This team is paused", "&lt;i&gt;Soon" });
    _ = try p.get("/teams", &.{"Paused today"});
    try p.post(try r.print("{s}/resume", .{url}), "");
    _ = try p.get(url, &.{"Pause this team"});
    try p.refused(pause, "message=" ++ @as([501]u8, @splat('x')), 400, &.{"can’t be longer"});
    try p.refused("/seats", "seats=999999", 400, &.{"There can’t be more than 1000000 seats."});
}

fn testInvitations(p: Page) !void {
    const r = p.r;
    _ = try p.get("/", &.{ "once there is a limit", "There are none." });
    try p.post("/seats", "seats=8");
    _ = try p.get("/", &.{"Nobody is waiting."});
    _ = try p.team("Linda");
    _ = try p.get("/", &.{"1 was sent by people who are in"});
    try p.waits(&.{ "ann", "bad1", "ben", "<b>", "kei" });
    const ids = try p.list("ann bad1 ben <b> kei");
    _ = try p.get("/", &.{ "ann@example.com", "&lt;b&gt;@example.com", "Invite several", "max=\"5\"" });
    const ann = try r.print("/waiting/{s}/invite", .{ids[0].id});
    try p.post(ann, "");
    for ([_]S{ ann, "/waiting/x/invite" }) |at| try p.refused(at, "", 404, &.{"aren’t on the waiting list any more"});
    try p.post(try r.print("/waiting/{s}/remove", .{ids[3].id}), "");
    try p.refused(try r.print("/waiting/{s}/invite", .{ids[1].id}), "", 400, &.{"couldn’t be sent"});
    _ = try p.list("bad1 ben kei");
    _ = try p.get("/", &.{ "5 seats left", "1 more was sent by people who are in" });
    for ([_]S{ "", "0", "51", "x" }) |wrong| try p.refused("/waiting/first", try r.print("many={s}", .{wrong}), 400, &.{"from 1 to 50"});
    try p.refused("/waiting/first", "many=2", 400, &.{ "1 of 2 were invited", "couldn’t be sent" });
    _ = try p.list("bad1 kei");
    try p.post(try r.print("/waiting/{s}/remove", .{ids[1].id}), "");
    try p.post("/waiting/first", "many=9");
    try p.refused("/invitations", "email=kei@example.com", 400, &.{ "already has an invitation", "value=\"kei@example.com\"" });
    try p.refused("/invitations", "email=%22%3E%3Cb%3E", 400, &.{"&lt;b&gt;"});
    try p.post("/invitations", "email=noor@example.com");
    const noor = try p.sent(4, "noor@example.com");
    _ = try p.get("/", &.{ "2 seats left", "noor@example.com" });
    const url = try r.print("/invitations/{s}", .{noor.id});
    try p.post(try r.print("{s}/again", .{url}), "");
    try p.expire(noor);
    _ = try p.get("/", &.{ "3 seats left", "Ran out" });
    try p.post(try r.print("{s}/withdraw", .{url}), "");
    for ([_]S{ url, "/invitations/x", "/invitations/" ++ nobody }) |path| {
        try p.refused(try r.print("{s}/withdraw", .{path}), "", 404, &.{});
        try p.refused(try r.print("{s}/again", .{path}), "", 404, &.{});
    }
    try p.waits(&.{ "one", "two", "three", "four", "five" });
    try p.refused("/waiting/first", "many=5", 400, &.{ "3 of 5 were invited", "no spots left" });
    _ = try p.list("four five");
    try check(!has(try p.get("/", &.{"0 seats left"}), "Invite several"));
}

fn askingAgain(p: Page) !void {
    try p.post("/seats", "seats=3");
    _ = try p.team("Linda");
    try p.post("/seats", "seats=3");
    try p.waits(&.{ "ann", "ben" });
    try p.post("/waiting/first", "many=2");
    const was = try p.sent(2, "ann@example.com");
    try p.expire(was);
    try p.waits(&.{ "Ann", "ben", "linda", "cat" });
    try p.refused("/waiting/first", "many=4", 400, &.{ "3 of 4 were invited", "already uses" });
    _ = try p.list("linda");
    const now = try p.sent(3, "ann@example.com");
    try check(eq(was.id, now.id) and now.until.us > p.r.now().us);
    try p.waits(&.{ "dan", "eve" });
    try p.refused("/waiting/first", "many=3", 400, &.{ "1 of 3 were invited", "no spots left" });
    try p.post("/seats", "seats=1");
    try p.post("/waiting/first", "many=1");
    _ = try p.list("linda");
}

fn press(a: *admin.Admin, path: S, body: S) !u16 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena.deinit();
    var r: Request = .{ .a = arena.allocator(), .io = a.io };
    return (try admin.answer(a, &r, .POST, path, .{ .host = "localhost" }, "", body)).status;
}

fn twice(p: Page) !void {
    try p.post("/seats", "seats=9");
    try p.waits(&.{"ann"});
    const all = try p.list("ann");
    const url = try p.r.print("/waiting/{s}/invite", .{all[0].id});
    var clicks: [8]Io.Future(@typeInfo(@TypeOf(press)).@"fn".return_type.?) = undefined;
    for (&clicks, 0..) |*f, i| f.* = try p.r.io.concurrent(press, .{ p.a, if (i % 2 == 0) url else "/invitations", if (i % 2 == 0) "" else "email=ann@example.com" });
    var successes: usize = 0;
    for (&clicks) |*f| if (try f.await(p.r.io) == 303) {
        successes += 1;
    };
    try check(successes == 1);
    _ = try p.get("/", &.{"8 seats left"});
}

fn fixture(io: Io, listener: *Io.net.Server, health: bool) void {
    while (true) {
        const stream = listener.accept(io) catch return;
        defer stream.close(io);
        respond(io, stream, health) catch |err| std.log.err("test fixture: {t}", .{err});
    }
}

fn respond(io: Io, stream: Io.net.Stream, health: bool) !void {
    var room: [16384]u8 = undefined;
    var out: [1024]u8 = undefined;
    var in = stream.reader(io, &room);
    var w = stream.writer(io, &out);
    if (health) {
        var server = std.http.Server.init(&in.interface, &w.interface);
        var req = try server.receiveHead();
        try check(eq(req.head.target, "/api/v1/session"));
        return req.respond("{\"version\":\"1.2.3\"}", .{ .keep_alive = false });
    }
    try w.interface.writeAll("220 test\r\n");
    var data = false;
    while (true) {
        try w.interface.flush();
        const line = in.interface.takeDelimiterInclusive('\n') catch |e| if (e == error.EndOfStream) return else return e;
        if (data) {
            if (!eq(line, ".\r\n")) continue;
            data = false;
        } else if (std.mem.startsWith(u8, line, "DATA")) {
            data = true;
            try w.interface.writeAll("354 go on\r\n");
            continue;
        } else if (std.mem.startsWith(u8, line, "RCPT") and has(line, "bad")) {
            try w.interface.writeAll("550 no such address\r\n");
            continue;
        } else if (std.mem.startsWith(u8, line, "QUIT")) {
            try w.interface.writeAll("221 bye\r\n");
            return w.interface.flush();
        }
        try w.interface.writeAll("250 ok\r\n");
    }
}
