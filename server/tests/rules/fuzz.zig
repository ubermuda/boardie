const std = @import("std");
const rules = @import("rules");
const expect = std.testing.expect;
const titles = [_][]const u8{ "", "Home renovation", "a", "É à la carte", "2024 plan", "it's", "日本語", "Supercalifragilistic", "ﬁne ǅ" };
const long: [500][7]u8 = @splat("**é** ".*);
const markdown = [_][]const u8{ "", "# Head\n\n- [ ] one **bold** _it_\n- two [link](https://x.y \"t\")", "```\nfence\n```", "> > 1. __a__ ~~b~~", "![](", std.mem.asBytes(&long), "a\u{2028}b\x00c", "\n\n---\n***" };

fn codes(name: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const first = try rules.freeCode(arena.allocator(), name, &.{});
    const next = try rules.freeCode(arena.allocator(), name, &.{first});
    try expect(rules.isBoardCode(first) and rules.isBoardCode(next));
    try expect(!std.mem.eql(u8, first, next));
}

fn excerpts(was: []const u8, now: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(was) or !std.unicode.utf8ValidateSlice(now)) return;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ try rules.excerpt(a, now, rules.max_excerpt), try rules.changedPart(a, was, now) }) |line| {
        try expect(std.unicode.utf8ValidateSlice(line));
        try expect(try std.unicode.utf8CountCodepoints(line) <= rules.max_excerpt + 2);
        try expect(std.mem.findAny(u8, line, "\r\n") == null);
    }
}

test "unused board codes" {
    for (titles) |name| try codes(name);
    try std.testing.fuzz({}, struct {
        fn run(_: void, s: *std.testing.Smith) !void {
            var buf: [1024]u8 = undefined;
            try codes(buf[0..s.slice(&buf)]);
        }
    }.run, .{});
}

test "one line for excerpts and edits" {
    inline for (markdown) |line| try excerpts(line, "one " ++ line ++ " two");
    try std.testing.fuzz({}, struct {
        fn run(_: void, s: *std.testing.Smith) !void {
            var left: [4096]u8 = undefined;
            var right: [4096]u8 = undefined;
            const was = markdown[s.index(markdown.len)];
            const now = markdown[s.index(markdown.len)];
            try excerpts(was, try std.fmt.bufPrint(&right, "{s}{s}", .{ now, left[0..s.slice(left[0..256])] }));
            try excerpts(left[0..s.slice(&left)], right[0..s.slice(&right)]);
        }
    }.run, .{});
}
