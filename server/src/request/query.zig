//! What comes after the question mark of an address, and forms without files.
const std = @import("std");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;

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
};
