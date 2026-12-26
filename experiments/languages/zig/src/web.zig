//! The web app: its files, and pages that come with the data they show.
const std = @import("std");
const Allocator = std.mem.Allocator;
const dist = @import("dist");

pub const Web = struct {
    files: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Names without their hash, and the address.
    assets: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The page in four parts: up to what is added to the head, the title, the data, and the rest.
    parts: [4][]const u8,
    policy: []const u8,

    /// What is made here stays as long as the server runs.
    pub fn init(a: Allocator, url: []const u8) !Web {
        var w: Web = .{ .parts = undefined, .policy = undefined };
        for (dist.files) |f| {
            try w.files.put(a, f.name, f.bytes);
            const name = std.mem.cutPrefix(u8, f.name, "assets/") orelse continue;
            const dot = std.mem.findScalarLast(u8, name, '.') orelse continue;
            if (dot < 10 or name[dot - 9] != '-') continue;
            for (name[dot - 8 .. dot]) |c| {
                if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') break;
            } else try w.assets.put(a, try std.mem.concat(a, u8, &.{ name[0 .. dot - 9], name[dot..] }), try std.mem.concat(a, u8, &.{ "/", f.name }));
        }

        const index = w.files.get("index.html") orelse return error.WebAppNotBuilt;
        var policy: std.ArrayList(u8) = .empty;
        try policy.appendSlice(a, "default-src 'none'; script-src 'self'");
        var it = std.mem.splitSequence(u8, index, "<script>");
        _ = it.next();
        while (it.next()) |rest| {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(rest[0..std.mem.find(u8, rest, "</script>").?], &hash, .{});
            var b: [44]u8 = undefined;
            try policy.print(a, " 'sha256-{s}'", .{std.base64.standard.Encoder.encode(&b, &hash)});
        }
        try policy.appendSlice(a, "; style-src 'self'; font-src 'self'; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
        w.policy = policy.items;

        var image: std.ArrayList(u8) = .empty;
        try image.appendSlice(a, "<meta property=\"og:image\" content=\"");
        try escape(a, &image, url);
        try image.appendSlice(a, "/icon-maskable-512.png\">");
        const before, const titled = try cut(index, "<title>");
        _, const after = try cut(titled, "</title>");
        const head, const rest = try cut(after, "<!--head-->");
        const middle, const data = try cut(rest, "id=\"boot\">");
        _, const end = try cut(data, "</script>");
        w.parts = .{
            try std.mem.concat(a, u8, &.{ before, "<title>" }),
            try std.mem.concat(a, u8, &.{ "Boardie</title>", head, image.items }),
            try std.mem.concat(a, u8, &.{ middle, "id=\"boot\">" }),
            try std.mem.concat(a, u8, &.{ "</script>", end }),
        };
        return w;
    }

    fn cut(s: []const u8, at: []const u8) error{UnknownPage}!struct { []const u8, []const u8 } {
        const i = std.mem.find(u8, s, at) orelse return error.UnknownPage;
        return .{ s[0..i], s[i + at.len ..] };
    }

    pub fn page(w: *const Web, a: Allocator, name: []const u8, scripts: []const []const u8, boot: []const u8) Allocator.Error![]const u8 {
        var p: std.ArrayList(u8) = try .initCapacity(a, w.parts[0].len + w.parts[1].len + w.parts[2].len + w.parts[3].len + boot.len + 1024);
        try p.appendSlice(a, w.parts[0]);
        if (name.len > 0) {
            try escape(a, &p, name);
            try p.appendSlice(a, " · ");
        }
        try p.appendSlice(a, w.parts[1]);
        try p.print(a, "<link rel=\"preload\" as=\"font\" type=\"font/woff2\" crossorigin href=\"{s}\">", .{w.assets.get("figtree-latin-wght-normal.woff2") orelse ""});
        for (scripts) |s| if (w.assets.get(s)) |at| try p.print(a, "<link rel=\"modulepreload\" crossorigin href=\"{s}\">", .{at});
        try p.appendSlice(a, w.parts[2]);
        // No < may end the script early.
        var rest = boot;
        while (std.mem.findAny(u8, rest, "<>&")) |i| {
            try p.print(a, "{s}\\u00{x:0>2}", .{ rest[0..i], rest[i] });
            rest = rest[i + 1 ..];
        }
        try p.appendSlice(a, rest);
        try p.appendSlice(a, w.parts[3]);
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
