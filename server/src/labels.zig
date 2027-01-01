//! Labels of cards. One is a name, or a name and a value, such as bug and milestone:beta. A card has each
//! name once, and all values of a name have its color.
const std = @import("std");
const rules = @import("rules.zig");
const m = @import("model.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const S = []const u8;
const eql = std.mem.eql;

pub const max = 60;
/// On one card.
pub const most = 30;
/// Names on one board.
pub const names = 200;

pub const Label = struct {
    name: S,
    value: ?S = null,

    /// At the first colon, as it was saved.
    pub fn of(s: S) Label {
        const i = std.mem.findScalar(u8, s, ':') orelse return .{ .name = s };
        return .{ .name = s[0..i], .value = s[i + 1 ..] };
    }

    pub fn text(l: Label, r: R) E!S {
        return if (l.value) |v| r.print("{s}:{s}", .{ l.name, v }) else l.name;
    }
};

/// Reads what somebody typed. A colon with nothing after it is only the name.
pub fn read(r: R, given: S) E!Label {
    const s = try r.line("The label", given, max);
    const i = std.mem.findScalar(u8, s, ':') orelse return .{ .name = s };
    const name = try r.line("The name of the label", s[0..i], max);
    const value = rules.trim(s[i + 1 ..]);
    return .{ .name = name, .value = if (value.len > 0) try valued(r, value) else null };
}

/// A plus is kept free, so that a card can have several values of a name one day.
pub fn valued(r: R, given: S) E!S {
    const value = try r.line("The value", given, max);
    if (std.mem.findScalar(u8, value, '+') != null) return r.fail(422, "A value can’t have a +.", .{});
    return value;
}

pub fn named(r: R, given: S) E!S {
    const name = try r.line("The name of the label", given, max);
    if (std.mem.findScalar(u8, name, ':') != null) return r.fail(422, "The name of a label can’t have a colon.", .{});
    return name;
}

/// Capitals make no difference.
pub fn same(r: R, a: S, b: S) E!bool {
    return eql(u8, a, b) or eql(u8, try rules.lower(r.a, a), try rules.lower(r.a, b));
}

/// The labels in a column, or none.
pub fn list(r: R, from: ?m.Raw) E![]const S {
    const c = from orelse return &.{};
    return std.json.parseFromSliceLeaky([]const S, r.a, c.text, .{}) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else r.internal("labels aren't readable", .{});
}

pub fn colors(r: R, from: m.Raw) E![]const m.LabelColors {
    return std.json.parseFromSliceLeaky([]const m.LabelColors, r.a, from.text, .{}) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else r.internal("the colors of labels aren't readable", .{});
}

/// What is saved for some labels, in their order, or nothing for none.
pub fn column(r: R, all: []S) E!?m.Raw {
    if (all.len == 0) return null;
    try sort(r, all);
    return .{ .text = try rules.json(r.a, all) };
}

/// By name and then by value, whatever the capitals.
pub fn sort(r: R, all: []S) E!void {
    const Key = struct { small: S, label: S };
    const keys = try r.a.alloc(Key, all.len);
    for (all, keys) |x, *k| k.* = .{ .small = try rules.lower(r.a, x), .label = x };
    std.mem.sort(Key, keys, {}, struct {
        fn before(_: void, a: Key, b: Key) bool {
            return switch (std.mem.order(u8, a.small, b.small)) {
                .eq => std.mem.lessThan(u8, a.label, b.label),
                else => |o| o == .lt,
            };
        }
    }.before);
    for (keys, all) |k, *x| x.* = k.label;
}

/// The first color that no name has yet.
pub fn next(all: []const m.LabelColors) m.LabelColor {
    const order = [_]m.LabelColor{ .blue, .green, .orange, .pink, .violet, .teal, .yellow, .red };
    for (order) |c| {
        for (all) |x| {
            if (x.color == c) break;
        } else return c;
    }
    return order[all.len % order.len];
}

test read {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = std.testing.io, .a = arena.allocator() };
    for ([_][2]S{
        .{ "bug", "bug" },
        .{ "  milestone :  public   beta ", "milestone:public beta" },
        .{ "bug:", "bug" },
        .{ "a:b:c", "a:b:c" },
        .{ "c++", "c++" },
        .{ "needs review", "needs review" },
    }) |x| try std.testing.expectEqualStrings(x[1], try (try read(&r, x[0])).text(&r));
    for ([_]S{ "", " ", ":", ": beta", "bug:frontend+backend", &@as([61]u8, @splat('a')) }) |x| {
        try std.testing.expectError(error.Known, read(&r, x));
        try std.testing.expectEqual(422, r.status);
    }
    try std.testing.expectEqualStrings("b:c", Label.of("a:b:c").value.?);
    try std.testing.expect(try same(&r, "Bug", "bUG") and !try same(&r, "a", "b"));
}

test column {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = std.testing.io, .a = arena.allocator() };
    try std.testing.expectEqual(null, try column(&r, &.{}));
    var some = [_]S{ "milestone:1", "Bug", "area:\"x\"" };
    const saved = (try column(&r, &some)).?;
    try std.testing.expectEqualStrings("[\"area:\\\"x\\\"\",\"Bug\",\"milestone:1\"]", saved.text);
    try std.testing.expectEqual(3, (try list(&r, saved)).len);
}

test next {
    try std.testing.expectEqual(.blue, next(&.{}));
    try std.testing.expectEqual(.orange, next(&.{ .{ .name = "a", .color = .green }, .{ .name = "b", .color = .blue } }));
}
