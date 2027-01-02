//! The web app: its files, and pages that come with the data they show.
const std = @import("std");
const Allocator = std.mem.Allocator;
const dist = @import("dist");
const cdn = @import("cdn.zig");

/// The server's notices follow the generated list of web dependencies.
const licenses = notices: {
    var all: []const u8 = "\nSQLite is in the public domain. This server also includes the software below.\n";
    for ([_][2][]const u8{
        .{ "Zig, its standard library", @embedFile("licenses/zig.txt") },
        .{ "libjpeg-turbo", @embedFile("jpeg/LICENSE.md") },
        .{ "libjpeg-turbo, the part of the Independent JPEG Group", @embedFile("jpeg/README.ijg") },
        .{ "libwebp", @embedFile("webp/COPYING") ++ "\n" ++ @embedFile("webp/PATENTS") },
        .{ "Little CMS", @embedFile("lcms/LICENSE") },
    }) |x| all = all ++ "\n" ++ @as([80]u8, @splat('=')) ++ "\n" ++ x[0] ++ "\n\n" ++ x[1];
    break :notices all;
};

/// The page, with its files at one address.
const Look = struct {
    /// What is around that what page() fills in.
    parts: Parts,
    policy: []const u8,
    /// By the name without its hash.
    assets: std.StringHashMapUnmanaged(Asset) = .empty,

    /// The page up to each of these, and the rest. The app is what shows before the script runs.
    const Parts = struct { color: []const u8, title: []const u8, head: []const u8, app: []const u8, shell: []const u8, data: []const u8, rest: []const u8 };

    /// The browser checks the sum, for a file at another address.
    const Asset = struct { at: []const u8, sum: ?[]const u8 = null };
};

pub const Web = struct {
    files: std.StringHashMapUnmanaged([]const u8) = .empty,
    own: Look,
    /// With the files at another address, if there is one.
    other: ?Look = null,
    /// Whether pages load their files from there, see cdn.zig.
    elsewhere: std.atomic.Value(bool) = .init(false),

    /// What is made here stays as long as the server runs. The other address can be empty.
    pub fn init(a: Allocator, url: []const u8, other: []const u8) !Web {
        var w: Web = .{ .own = undefined };
        for (dist.files) |f| try w.files.put(a, f.name, f.bytes);
        try w.files.put(a, "licenses.txt", try std.mem.concat(a, u8, &.{ w.files.get("licenses.txt") orelse "", licenses }));
        const index = w.files.get("index.html") orelse return error.WebAppNotBuilt;
        w.own = try look(a, index, url, "", .empty);
        if (other.len > 0) {
            const changed, const sums = try cdn.elsewhere(a, index, other);
            w.other = try look(a, changed, url, other, sums);
        }
        return w;
    }

    /// The files are at the other address, or at the server's own when that is empty.
    fn look(a: Allocator, index: []const u8, url: []const u8, at: []const u8, sums: std.StringHashMapUnmanaged([]const u8)) !Look {
        var l: Look = .{ .parts = undefined, .policy = try policyOf(a, index, at) };
        for (dist.files) |f| {
            const name = std.mem.cutPrefix(u8, f.name, "assets/") orelse continue;
            const dot = std.mem.findScalarLast(u8, name, '.') orelse continue;
            if (dot < 10 or name[dot - 9] != '-') continue;
            for (name[dot - 8 .. dot]) |c| {
                if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') break;
            } else try l.assets.put(a, try std.mem.concat(a, u8, &.{ name[0 .. dot - 9], name[dot..] }), .{
                .at = try std.mem.concat(a, u8, &.{ at, "/", f.name }),
                .sum = sums.get(f.name),
            });
        }
        var image: std.ArrayList(u8) = .empty;
        try image.appendSlice(a, "<meta property=\"og:image\" content=\"");
        try escape(a, &image, url);
        try image.appendSlice(a, "/icon-maskable-512.png\">");
        const start, const colored = try cut(index, "data-c=\"");
        _, const html = try cut(colored, "\"");
        const before, const titled = try cut(html, "<title>");
        _, const after = try cut(titled, "</title>");
        const head, const rest = try cut(after, "<!--head-->");
        const body, const in = try cut(rest, "id=\"app\">");
        const shell, const out = try cut(in, "<!--/app-->");
        const middle, const data = try cut(out, "id=\"boot\">");
        _, const end = try cut(data, "</script>");
        l.parts = .{
            .color = try std.mem.concat(a, u8, &.{ start, "data-c=\"" }),
            .title = try std.mem.concat(a, u8, &.{ "\"", before, "<title>" }),
            .head = try std.mem.concat(a, u8, &.{ "Boardie</title>", head, image.items }),
            .app = try std.mem.concat(a, u8, &.{ body, "id=\"app\">" }),
            .shell = shell,
            .data = try std.mem.concat(a, u8, &.{ middle, "id=\"boot\">" }),
            .rest = try std.mem.concat(a, u8, &.{ "</script>", end }),
        };
        return l;
    }

    /// What a page may load.
    fn policyOf(a: Allocator, index: []const u8, at: []const u8) ![]const u8 {
        const files = if (at.len > 0) try std.mem.concat(a, u8, &.{ " 'self' ", at, "/assets/" }) else " 'self'";
        var p: std.ArrayList(u8) = .empty;
        try p.print(a, "default-src 'none'; script-src{s}", .{files});
        var it = std.mem.splitSequence(u8, index, "<script");
        _ = it.next();
        while (it.next()) |tag| {
            const code = std.mem.cutPrefix(u8, tag, ">") orelse std.mem.cutPrefix(u8, tag, " type=\"importmap\">") orelse continue;
            try allow(a, &p, (try cut(code, "</script>"))[0]);
        }
        try p.print(a, "; style-src{s}", .{files});
        try allow(a, &p, (try cut((try cut(index, "<style>"))[1], "</style>"))[0]);
        try p.print(a, "; font-src{s}; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'", .{files});
        return p.items;
    }

    /// Allows a script or style that is in the page itself.
    fn allow(a: Allocator, to: *std.ArrayList(u8), code: []const u8) Allocator.Error!void {
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(code, &hash, .{});
        var b: [44]u8 = undefined;
        try to.print(a, " 'sha256-{s}'", .{std.base64.standard.Encoder.encode(&b, &hash)});
    }

    fn shown(w: *const Web, other: bool) *const Look {
        return if (other) if (w.other) |*l| l else &w.own else &w.own;
    }

    pub fn policy(w: *const Web, other: bool) []const u8 {
        return w.shown(other).policy;
    }

    fn cut(s: []const u8, at: []const u8) error{UnknownPage}!struct { []const u8, []const u8 } {
        const i = std.mem.find(u8, s, at) orelse return error.UnknownPage;
        return .{ s[0..i], s[i + at.len ..] };
    }

    /// `other` is whether it loads its files from the other address. Only with a color does it show the
    /// bar before the script runs, so not for who isn't signed in.
    pub fn page(w: *const Web, a: Allocator, other: bool, color: ?[]const u8, name: []const u8, scripts: []const []const u8, boot: []const u8) Allocator.Error![]const u8 {
        const l = w.shown(other);
        var p: std.ArrayList(u8) = try .initCapacity(a, boot.len + 8192);
        try p.appendSlice(a, l.parts.color);
        try p.appendSlice(a, color orelse "blue");
        try p.appendSlice(a, l.parts.title);
        if (name.len > 0) {
            try escape(a, &p, name);
            try p.appendSlice(a, " · ");
        }
        try p.appendSlice(a, l.parts.head);
        try p.print(a, "<link rel=\"preload\" as=\"font\" type=\"font/woff2\" crossorigin href=\"{s}\">", .{if (l.assets.get("figtree-latin-wght-normal.woff2")) |f| f.at else ""});
        for (scripts) |s| if (l.assets.get(s)) |f| {
            try p.print(a, "<link rel=\"modulepreload\" crossorigin href=\"{s}\"", .{f.at});
            if (f.sum) |sum| try p.print(a, " integrity=\"{s}\"", .{sum});
            try p.append(a, '>');
        };
        try p.appendSlice(a, l.parts.app);
        if (color != null) try p.appendSlice(a, l.parts.shell);
        try p.appendSlice(a, l.parts.data);
        // No < may end the script early.
        var rest = boot;
        while (std.mem.findAny(u8, rest, "<>&")) |i| {
            try p.print(a, "{s}\\u00{x:0>2}", .{ rest[0..i], rest[i] });
            rest = rest[i + 1 ..];
        }
        try p.appendSlice(a, rest);
        try p.appendSlice(a, l.parts.rest);
        return p.items;
    }

    pub const File = struct { kind: []const u8, encoding: ?[]const u8 = null, bytes: []const u8 };

    pub fn file(w: *const Web, a: Allocator, path: []const u8, accept: []const u8) Allocator.Error!?File {
        const dot = std.mem.findScalarLast(u8, path, '.') orelse return null;
        const kind = kinds.get(path[dot + 1 ..]) orelse return null;
        inline for (.{ .{ "br", ".br" }, .{ "gzip", ".gz" } }) |e| {
            if (std.mem.find(u8, accept, e[0]) != null) {
                if (w.files.get(try std.mem.concat(a, u8, &.{ path, e[1] }))) |b| return .{ .kind = kind, .encoding = e[0], .bytes = b };
            }
        }
        return .{ .kind = kind, .bytes = w.files.get(path) orelse return null };
    }
};

const kinds: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "js", "text/javascript; charset=utf-8" },
    .{ "css", "text/css; charset=utf-8" },
    .{ "svg", "image/svg+xml" },
    .{ "png", "image/png" },
    .{ "woff2", "font/woff2" },
    .{ "json", "application/json" },
    .{ "txt", "text/plain; charset=utf-8" },
    .{ "gz", "application/gzip" },
});

fn escape(a: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    for (s) |c| switch (c) {
        '&' => try out.appendSlice(a, "&amp;"),
        '<' => try out.appendSlice(a, "&lt;"),
        '>' => try out.appendSlice(a, "&gt;"),
        '"' => try out.appendSlice(a, "&#34;"),
        '\'' => try out.appendSlice(a, "&#39;"),
        else => try out.append(a, c),
    };
}
