//! Views of a board: what it is filtered by, saved under a name, the same for everyone on it. Several of a
//! kind mean any of them, and another kind narrows that down. The web app has the same rules in
//! web/src/filters.ts.
const std = @import("std");
const rules = @import("rules.zig");
const labels = @import("labels.zig");
const m = @import("model.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const S = []const u8;
const eql = std.mem.eql;

pub const max = 60;
/// On one board.
pub const most = 50;
/// Of each kind in one view.
pub const picks = 50;
/// Texts in all views of a board, because reading the boards looks for each of them.
pub const texts = 20;

/// Whoever is looking, and no one.
pub const me = "me";
pub const nobody = "nobody";

pub fn list(r: R, from: m.Raw) E![]const m.View {
    return std.json.parseFromSliceLeaky([]const m.View, r.a, from.text, .{}) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else r.internal("views aren't readable", .{});
}

/// One by its ID, by its name whatever the capitals, or by how it is called in an address.
pub fn find(r: R, all: []const m.View, given: S) E!usize {
    const id = try rules.parseId(r.a, given) orelse "";
    for (all, 0..) |v, i| if (eql(u8, v.id, id)) return i;
    const name = try rules.joined(r.a, given);
    for (all, 0..) |v, i| if (try labels.same(r, v.name, name)) return i;
    const small = try rules.lower(r.a, name);
    for (all, 0..) |v, i| if (eql(u8, v.slug, small)) return i;
    return r.fail(404, "This board has no view “{s}”.", .{try rules.short(r.a, name)});
}

/// A name that no other view of the board has.
pub fn named(r: R, all: []const m.View, but: ?usize, given: S) E!S {
    const name = try r.line("The name of the view", given, max);
    for (all, 0..) |v, i| if (i != but and try labels.same(r, v.name, name)) return r.fail(409, "This board already has a view “{s}”.", .{v.name});
    return name;
}

/// What its address ends with: small letters and digits, and a minus for all between them. Two names can
/// come to the same, and then the later one gets a number.
pub fn slug(r: R, all: []const m.View, but: ?usize, name: S) E!S {
    var out: std.ArrayList(u8) = .empty;
    var it: std.unicode.Utf8Iterator = .{ .bytes = try rules.lower(r.a, name), .i = 0 };
    while (it.nextCodepointSlice()) |c| {
        const keep = switch (std.unicode.utf8Decode(c) catch 0) {
            0...0x7f => std.ascii.isAlphanumeric(c[0]),
            // Signs such as «, curly quotes, and dashes.
            0x80...0xbf, 0x2000...0x206f, 0x3000...0x3003 => false,
            else => true,
        };
        if (keep) try out.appendSlice(r.a, c) else if (out.items.len > 0 and out.getLast() != '-') try out.append(r.a, '-');
    }
    const plain = std.mem.trimEnd(u8, out.items, "-");
    const first = if (plain.len > 0) plain else "view";
    var s = first;
    var n: usize = 2;
    while (for (all, 0..) |v, i| {
        if (i != but and eql(u8, v.slug, s)) break true;
    } else false) : (n += 1) s = try r.print("{s}-{d}", .{ first, n });
    return s;
}

/// What a view asks of cards, and for whom.
pub const Filter = struct {
    view: m.View,
    /// The person or agent who is looking.
    who: S,
    /// Such as 2027-01-15, and the last day that is soon.
    today: S,
    soon: S,
    /// The cards that have one of its texts, for a view that has any.
    found: std.StringHashMapUnmanaged(void) = .empty,

    pub fn of(r: R, v: m.View, who: S, today: S, days: i64) E!Filter {
        const day = m.Time.parse(try r.print("{s}T00:00:00Z", .{today})) orelse return r.fail(422, "A day is written such as 2027-01-15.", .{});
        return .{ .view = v, .who = who, .today = today, .soon = try date(r, .{ .us = day.us + days * 86_400_000_000 }) };
    }

    /// What cards must have besides a text. assignee is the ID of the person or agent who has the card.
    pub fn fits(f: Filter, on: []const S, assignee: ?S, due: ?S, done: bool) bool {
        const v = f.view;
        if (v.labels.len > 0) {
            var n: usize = 0;
            for (v.labels) |x| for (on) |l| {
                if (!eql(u8, l, x) and !eql(u8, labels.Label.of(l).name, x)) continue;
                n += 1;
                break;
            };
            if (n < if (v.allLabels) v.labels.len else 1) return false;
        }
        if (v.people.len > 0) for (v.people) |x| {
            if (eql(u8, if (eql(u8, x, me)) f.who else x, assignee orelse nobody)) break;
        } else return false;
        if (v.due.len > 0) {
            const is = f.when(due, done) orelse return false;
            for (v.due) |x| {
                if (x == is) break;
            } else return false;
        }
        return true;
    }

    /// Whether a date is late or soon. What is done is neither.
    pub fn when(f: Filter, due: ?S, done: bool) ?m.Due {
        const d = due orelse return null;
        if (done or std.mem.order(u8, d, f.soon) == .gt) return null;
        return if (std.mem.lessThan(u8, d, f.today)) .late else .soon;
    }
};

/// The day it is at a time, in UTC.
pub fn date(r: R, t: m.Time) E!S {
    var b: [27]u8 = undefined;
    return r.a.dupe(u8, t.text(&b)[0..10]);
}

/// The same views once a label or one of its values has another name.
pub fn relabeled(r: R, all: []m.View, change: m.Relabel) E!void {
    for (all) |*v| {
        const now = try r.a.dupe(S, v.labels);
        for (now) |*x| {
            var l: labels.Label = .of(x.*);
            if (!eql(u8, l.name, change.name)) continue;
            if (change.value) |was| if (l.value) |value| if (eql(u8, was, value)) {
                l.value = change.newValue;
            };
            l.name = change.newName;
            x.* = try l.text(r);
        }
        v.labels = now;
    }
}

fn testing(arena: *std.heap.ArenaAllocator) rules.Request {
    return .{ .io = std.testing.io, .a = arena.allocator() };
}

test slug {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testing(&arena);
    const all = [_]m.View{ .{ .id = "1", .name = "Beta", .slug = "beta" }, .{ .id = "2", .name = "beta 2", .slug = "beta-2" } };
    for ([_][2]S{
        .{ "My week", "my-week" },
        .{ "  “Late” & soon!", "late-soon" },
        .{ "Une été", "une-été" },
        .{ "???", "view" },
        .{ "Beta!", "beta-3" },
        .{ "週", "週" },
    }) |x| try std.testing.expectEqualStrings(x[1], try slug(&r, &all, null, x[0]));
    try std.testing.expectEqualStrings("beta", try slug(&r, &all, 0, "BETA"));
}

test find {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testing(&arena);
    const all = [_]m.View{ .{ .id = "01990000-0000-7000-8000-000000000001", .name = "My week", .slug = "my-week" }, .{ .id = "01990000-0000-7000-8000-000000000002", .name = "Beta", .slug = "beta" } };
    for ([_]S{ "beta", "BETA ", "01990000-0000-7000-8000-000000000002" }) |x| try std.testing.expectEqual(1, try find(&r, &all, x));
    for ([_]S{ "my-week", "my week" }) |x| try std.testing.expectEqual(0, try find(&r, &all, x));
    try std.testing.expectError(error.Known, find(&r, &all, "week"));
    try std.testing.expectError(error.Known, named(&r, &all, 0, "beta"));
    try std.testing.expectEqualStrings("BETA", try named(&r, &all, 1, " BETA"));
}

test Filter {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testing(&arena);
    const Case = struct { view: m.View, on: []const S = &.{}, who: ?S = null, due: ?S = null, done: bool = false, fits: bool = true };
    const v: m.View = .{ .id = "", .name = "", .slug = "" };
    var some, var both, var mine, var late = .{ v, v, v, v };
    some.labels = &.{ "bug", "milestone:beta" };
    both.labels = some.labels;
    both.allLabels = true;
    mine.people = &.{ me, nobody };
    late.due = &.{.late};
    var soon = late;
    soon.due = &.{.soon};
    for ([_]Case{
        .{ .view = some, .on = &.{"bug:frontend"} },
        .{ .view = some, .on = &.{"milestone:1.0"}, .fits = false },
        .{ .view = both, .on = &.{"bug"}, .fits = false },
        .{ .view = both, .on = &.{ "bug", "milestone:beta", "x" } },
        .{ .view = mine, .who = "robin" },
        .{ .view = mine },
        .{ .view = mine, .who = "linda", .fits = false },
        .{ .view = late, .due = "2027-02-27" },
        .{ .view = late, .due = "2027-02-27", .done = true, .fits = false },
        .{ .view = late, .due = "2027-02-28", .fits = false },
        .{ .view = soon, .due = "2027-02-28" },
        .{ .view = soon, .due = "2027-03-02" },
        .{ .view = soon, .due = "2027-03-03", .fits = false },
        .{ .view = soon, .fits = false },
    }) |c| try std.testing.expectEqual(c.fits, (try Filter.of(&r, c.view, "robin", "2027-02-28", 2)).fits(c.on, c.who, c.due, c.done));
    try std.testing.expectError(error.Known, Filter.of(&r, v, "", "2027-02-30", 2));
}

test relabeled {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r = testing(&arena);
    var all = [_]m.View{.{ .id = "", .name = "", .slug = "", .labels = &.{ "a:1", "a", "b:1" } }};
    try relabeled(&r, &all, .{ .name = "a", .newName = "c", .value = "1", .newValue = "2" });
    try std.testing.expectEqualDeep(@as([]const S, &.{ "c:2", "c", "b:1" }), all[0].labels);
}
