//! The files of the web app at another address, such as a CDN. Pages load them from there while it has
//! the same ones as the server.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const dist = @import("dist");
const fetch = @import("outside").fetch;
const rules = @import("rules.zig");
const web = @import("web.zig");

const eql = std.mem.eql;
const endsWith = std.mem.endsWith;

/// The files that a page loads by itself, the main script first. Its name changes with every other one,
/// because it loads them. The page asks for the pictures here.
fn loaded(a: Allocator) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (dist.files) |f| {
        if (!std.mem.startsWith(u8, f.name, "assets/")) continue;
        const script = endsWith(u8, f.name, ".js");
        if (!script and !endsWith(u8, f.name, ".css") and !endsWith(u8, f.name, ".woff2")) continue;
        try names.insert(a, if (script and std.mem.startsWith(u8, f.name, "assets/index-")) 0 else names.items.len, f.name);
    }
    return names.items;
}

fn bytesOf(name: []const u8) []const u8 {
    for (dist.files) |f| if (eql(u8, f.name, name)) return f.bytes;
    return "";
}

fn integrity(a: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    const Sha384 = std.crypto.hash.sha2.Sha384;
    var sum: [Sha384.digest_length]u8 = undefined;
    Sha384.hash(bytes, &sum, .{});
    var b: [std.base64.standard.Encoder.calcSize(sum.len)]u8 = undefined;
    return std.mem.concat(a, u8, &.{ "sha384-", std.base64.standard.Encoder.encode(&b, &sum) });
}

/// The page, changed to load its files from another address, and what the browser checks, by the name of
/// the file. It refuses a script or style that isn't the same as the server's own.
pub fn elsewhere(a: Allocator, index: []const u8, at: []const u8) !struct { []const u8, std.StringHashMapUnmanaged([]const u8) } {
    var sums: std.StringHashMapUnmanaged([]const u8) = .empty;
    var out: std.ArrayList(u8) = .empty;
    const title = std.mem.find(u8, index, "<title>") orelse return error.UnknownPage;
    try out.appendSlice(a, index[0..title]);

    // The sums of the scripts that load later.
    try out.appendSlice(a, "<script type=\"importmap\">{\"integrity\":{");
    var first = true;
    // In the order of their names, as the Go server has them.
    const names = try a.dupe([]const u8, try loaded(a));
    std.mem.sort([]const u8, names, {}, struct {
        fn before(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.before);
    for (names) |name| {
        const sum = try integrity(a, bytesOf(name));
        try sums.put(a, name, sum);
        if (!endsWith(u8, name, ".js")) continue;
        try out.print(a, "{s}\"{s}/{s}\":\"{s}\"", .{ if (first) "" else ",", at, name, sum });
        first = false;
    }
    try out.appendSlice(a, "}}</script>");
    // Opens the page again with the server's own files when the browser can't get these.
    try out.print(a, "<script>addEventListener('error',e=>{{const u=new URL(location);if((e.target.src||e.target.href||'').startsWith(\"{s}/\")&&!u.searchParams.has('files')){{u.searchParams.set('files','own');location.replace(u)}}}},true)</script>", .{at});

    var rest = index[title..];
    while (std.mem.find(u8, rest, "=\"/assets/")) |i| {
        const from = i + 3;
        const end = std.mem.findScalarPos(u8, rest, from, '"') orelse return error.UnknownPage;
        const name = rest[from..end];
        try out.print(a, "{s}=\"{s}/{s}\"", .{ rest[0..i], at, name });
        if (sums.get(name)) |sum| try out.print(a, " integrity=\"{s}\"", .{sum});
        rest = rest[end + 1 ..];
    }
    try out.appendSlice(a, rest);
    return .{ out.items, sums };
}

pub const Watch = struct {
    web: *web.Web,
    fetch: *fetch.Fetch,
    gpa: Allocator,
    /// The other address, and the one of this server.
    at: []const u8,
    url: []const u8,

    /// Looks at the other address every minute. Pages use it only while it has the same files as the server.
    pub fn run(w: Watch, io: Io) void {
        var warned = false;
        while (true) {
            w.look(io, &warned);
            io.sleep(.fromSeconds(60), .awake) catch return;
        }
    }

    fn look(w: Watch, io: Io, warned: *bool) void {
        var arena: std.heap.ArenaAllocator = .init(w.gpa);
        defer arena.deinit();
        var r: rules.Request = .{ .io = io, .a = arena.allocator() };
        const was = w.web.elsewhere.load(.acquire);
        const problem: ?[]const u8 = w.wrong(&r, was) catch |e| @errorName(e);
        if (problem) |why| {
            w.web.elsewhere.store(false, .release);
            if (was or !warned.*) std.log.warn("pages load their files from this server, because {s} doesn't have them: {s}", .{ w.at, why });
            warned.* = true;
        } else if (!was) {
            w.web.elsewhere.store(true, .release);
            std.log.info("pages load their files from {s}", .{w.at});
        }
    }

    /// What is wrong with the files there, if anything. Once they were all right, only the main one is
    /// looked at.
    fn wrong(w: Watch, r: *rules.Request, only_main: bool) !?[]const u8 {
        const names = try loaded(r.a);
        const end = Io.Clock.awake.now(r.io).toSeconds() + 30;
        for (names[0..if (only_main) @min(1, names.len) else names.len]) |name| {
            const own = bytesOf(name);
            const answer = w.fetch.get(r.a, .{
                .url = try r.print("{s}/{s}", .{ w.at, name }),
                .accept = "*/*",
                .origin = w.url,
                .limit = own.len + 1,
                .seconds = @max(1, end - Io.Clock.awake.now(r.io).toSeconds()),
            }) catch |e| return try r.print("{s}: {t}", .{ name, e });
            if (try differs(r, answer, own, w.url)) |why| return try r.print("{s} {s}", .{ name, why });
        }
        return null;
    }

    fn differs(r: *rules.Request, answer: fetch.Answer, own: []const u8, url: []const u8) !?[]const u8 {
        if (answer.status != 200) return try r.print("gives status {d}", .{answer.status});
        if (!eql(u8, answer.body, own)) return "isn't the same";
        if (!eql(u8, answer.allows, "*") and !eql(u8, answer.allows, url)) return "has no Access-Control-Allow-Origin header";
        return null;
    }
};

/// How Cloudflare Pages and Netlify are told what to send along.
const headers =
    \\/assets/*
    \\  Access-Control-Allow-Origin: *
    \\  Cache-Control: public, max-age=31536000, immutable
    \\
;

/// Writes a tar with the files that another address has to have.
pub fn write(a: Allocator, to: *Io.Writer) !void {
    var out: std.tar.Writer = .{ .underlying_writer = to };
    try out.writeFileBytes("_headers", headers, .{ .mode = 0o644 });
    for (try loaded(a)) |name| try out.writeFileBytes(name, bytesOf(name), .{ .mode = 0o644 });
    try out.finishPedantically();
}

test Watch {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r: rules.Request = .{ .io = t.io, .a = a };
    const at = "https://files.example.com/boardie";
    const url = "https://boardie.example.com";

    const main = (try loaded(a))[0];
    try t.expect(std.mem.startsWith(u8, main, "assets/index-") and endsWith(u8, main, ".js"));
    const own = bytesOf(main);
    try t.expect(own.len > 0);
    try t.expect(try Watch.differs(&r, .{ .status = 200, .body = own, .allows = "*" }, own, url) == null);
    try t.expect(try Watch.differs(&r, .{ .status = 200, .body = own, .allows = url }, own, url) == null);
    try t.expect(try Watch.differs(&r, .{ .status = 200, .body = own }, own, url) != null);
    try t.expect(try Watch.differs(&r, .{ .status = 404, .body = own, .allows = "*" }, own, url) != null);
    try t.expect(try Watch.differs(&r, .{ .status = 200, .body = own[1..], .allows = "*" }, own, url) != null);

    const w: web.Web = try .init(a, url, at);
    const mine = try w.page(a, false, null, "", &.{"settings.js"}, "{}");
    const other = try w.page(a, true, "plum", "", &.{"settings.js"}, "{}");
    try t.expect(std.mem.find(u8, mine, at) == null and std.mem.find(u8, w.policy(false), at) == null);
    try t.expect(std.mem.find(u8, other, "=\"/assets/") == null);
    try t.expect(std.mem.find(u8, other, try r.print("src=\"{s}/{s}\" integrity=\"sha384-", .{ at, main })) != null);
    try t.expectEqual(3, std.mem.count(u8, w.policy(true), at ++ "/assets/"));
    try t.expectEqual(std.mem.count(u8, w.policy(false), "'sha256-") + 2, std.mem.count(u8, w.policy(true), "'sha256-"));

    // The tar has every file.
    var tar: Io.Writer.Allocating = .init(a);
    try write(a, &tar.writer);
    var in: Io.Reader = .fixed(tar.written());
    var name: [256]u8 = undefined;
    var link: [256]u8 = undefined;
    var it: std.tar.Iterator = .init(&in, .{ .file_name_buffer = &name, .link_name_buffer = &link });
    try t.expectEqualStrings("_headers", (try it.next()).?.name);
    for (try loaded(a)) |n| {
        const f = (try it.next()).?;
        try t.expectEqualStrings(n, f.name);
        try t.expectEqual(bytesOf(n).len, f.size);
    }
    try t.expect(try it.next() == null);
}
