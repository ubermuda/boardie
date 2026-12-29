//! The web app: its files, and pages that come with the data they show.
const std = @import("std");
const Allocator = std.mem.Allocator;
const dist = @import("dist");
const cdn = @import("cdn.zig");

/// What the licenses ask to say about what only this server contains. The list that comes with the web app
/// is made for the Go server.
const licenses = notices: {
    var all: []const u8 = "\n\nThis server is written in Zig. Of the parts in Go above, it only contains what is in the web app. It also\n" ++
        "contains SQLite, which is in the public domain, and the software below.\n";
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
    /// In four parts: up to what is added to the head, the title, the data, and the rest.
    parts: [4][]const u8,
    policy: []const u8,
    /// By the name without its hash.
    assets: std.StringHashMapUnmanaged(Asset) = .empty,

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
        const before, const titled = try cut(index, "<title>");
        _, const after = try cut(titled, "</title>");
        const head, const rest = try cut(after, "<!--head-->");
        const middle, const data = try cut(rest, "id=\"boot\">");
        _, const end = try cut(data, "</script>");
        l.parts = .{
            try std.mem.concat(a, u8, &.{ before, "<title>" }),
            try std.mem.concat(a, u8, &.{ "Boardie</title>", head, image.items }),
            try std.mem.concat(a, u8, &.{ middle, "id=\"boot\">" }),
            try std.mem.concat(a, u8, &.{ "</script>", end }),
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
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash((try cut(code, "</script>"))[0], &hash, .{});
            var b: [44]u8 = undefined;
            try p.print(a, " 'sha256-{s}'", .{std.base64.standard.Encoder.encode(&b, &hash)});
        }
        try p.print(a, "; style-src{s}; font-src{s}; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'", .{ files, files });
        return p.items;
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

    /// `other` is whether it loads its files from the other address.
    pub fn page(w: *const Web, a: Allocator, other: bool, name: []const u8, scripts: []const []const u8, boot: []const u8) Allocator.Error![]const u8 {
        const l = w.shown(other);
        var p: std.ArrayList(u8) = try .initCapacity(a, l.parts[0].len + l.parts[1].len + l.parts[2].len + l.parts[3].len + boot.len + 1024);
        try p.appendSlice(a, l.parts[0]);
        if (name.len > 0) {
            try escape(a, &p, name);
            try p.appendSlice(a, " · ");
        }
        try p.appendSlice(a, l.parts[1]);
        try p.print(a, "<link rel=\"preload\" as=\"font\" type=\"font/woff2\" crossorigin href=\"{s}\">", .{if (l.assets.get("figtree-latin-wght-normal.woff2")) |f| f.at else ""});
        for (scripts) |s| if (l.assets.get(s)) |f| {
            try p.print(a, "<link rel=\"modulepreload\" crossorigin href=\"{s}\"", .{f.at});
            if (f.sum) |sum| try p.print(a, " integrity=\"{s}\"", .{sum});
            try p.append(a, '>');
        };
        try p.appendSlice(a, l.parts[2]);
        // No < may end the script early.
        var rest = boot;
        while (std.mem.findAny(u8, rest, "<>&")) |i| {
            try p.print(a, "{s}\\u00{x:0>2}", .{ rest[0..i], rest[i] });
            rest = rest[i + 1 ..];
        }
        try p.appendSlice(a, rest);
        try p.appendSlice(a, l.parts[3]);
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
