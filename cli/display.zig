//! Human output. JSON preserves the full API answer.
const std = @import("std");
const c = @import("main.zig");
const api = @import("api.zig");
const time = @import("time.zig");
const S = c.S;
const V = c.V;
const eq = c.eq;
const cat = c.cat;
const str = c.str;
const field = c.field;
const num = c.num;
const rows = c.rows;
const fmt = c.fmt;
const line = c.line;

pub fn actor(who: V, me: S) S {
    const name = str(who, "name");
    const person = str(who, "for");
    return if (person.len == 0 or eq(me, str(who, "personId"))) name else cat(&.{ name, " for ", person });
}
fn count(n: i64, what: S) S {
    return fmt("{d} {s}{s}", .{ n, what, if (n == 1) "" else "s" });
}
fn size(n: i64) S {
    if (n >= 1 << 20) return fmt("{d:.1} MB", .{@as(f64, @floatFromInt(n)) / (1 << 20)});
    if (n >= 1024) return fmt("{d} KB", .{n >> 10});
    return fmt("{d} bytes", .{n});
}
fn mark(v: V) S {
    return if (str(v, "archivedAt").len > 0) " (archived)" else "";
}
fn sharing(v: V) !S {
    const people = rows(v, "people");
    var names: c.Strings = .empty;
    for (people) |p| try names.append(c.a, str(p, "name"));
    const shared = if (people.len > 1) cat(&.{ "shared: ", c.join(names.items, ", ") }) else "";
    if (eq(str(v, "role"), "read")) return if (shared.len > 0) cat(&.{ shared, ", read-only" }) else "read-only";
    return shared;
}

const Table = struct {
    data: std.ArrayList([]const S) = .empty,
    width: [5]usize = @splat(0),
    fn add(t: *Table, cells: []const S) !void {
        const row = try c.a.alloc(S, cells.len);
        for (cells, 0..) |cell, i| {
            const text = try c.a.dupe(u8, cell);
            std.mem.replaceScalar(u8, text, '\n', ' ');
            std.mem.replaceScalar(u8, text, '\t', ' ');
            row[i] = text;
            t.width[i] = @max(t.width[i], std.unicode.utf8CountCodepoints(text) catch text.len);
        }
        try t.data.append(c.a, row);
    }
    fn print(t: *Table) !void {
        for (t.data.items) |row| {
            var text: std.ArrayList(u8) = .empty;
            for (row, 0..) |cell, i| {
                try text.appendSlice(c.a, cell);
                if (i + 1 != row.len) try text.appendNTimes(c.a, ' ', 2 + t.width[i] - (std.unicode.utf8CountCodepoints(cell) catch cell.len));
            }
            try line("{s}", .{text.items});
        }
    }
};
pub fn archive(v: V) !void {
    if (c.json) return c.print(v);
    if (c.list(v).len == 0) return line("The archive is empty.", .{});
    var t = Table{};
    for (c.list(v)) |x| {
        const where = if (eq(str(x, "type"), "board")) "" else cat(&.{ "on ", str(x, "boardName") });
        try t.add(&.{ c.first(str(x, "code"), str(x, "id")), str(x, "type"), str(x, "name"), where, when(str(x, "archivedAt")) });
    }
    try t.print();
}
fn strings(all: []const V) !S {
    var out: c.Strings = .empty;
    for (all) |x| if (x == .string) try out.append(c.a, x.string);
    return c.join(out.items, ", ");
}
pub fn labels(v: V) !void {
    if (c.json) return c.print(v);
    if (c.list(v).len == 0) return line("No card on this board has a label.", .{});
    var t = Table{};
    for (c.list(v)) |l| try t.add(&.{ str(l, "name"), str(l, "color"), count(num(l, "cards"), "card"), try strings(rows(l, "values")) });
    try t.print();
}
/// The views of a board in the list of boards.
pub fn views(b: V) !void {
    if (c.json) return c.print(field(b, "views"));
    if (rows(b, "views").len == 0) return line("This board has no views.", .{});
    var t = Table{};
    for (rows(b, "views")) |v| {
        var n: i64 = 0;
        for (rows(v, "cardsPerList")) |x| n += x.integer;
        try t.add(&.{ str(v, "name"), count(n, "card"), cat(&.{ api.url, "/b/", str(b, "code"), "/", api.escape(str(v, "slug")) }) });
    }
    try t.print();
}
pub fn boards(v: V) !void {
    if (c.json) return c.print(v);
    if (c.list(v).len == 0) return line("There are no boards yet.", .{});
    var t = Table{};
    for (c.list(v)) |b| {
        var total: i64 = 0;
        for (rows(b, "cardsPerList")) |n| {
            if (n == .integer) total += n.integer;
        }
        try t.add(&.{ str(b, "code"), str(b, "name"), count(total, "card"), try sharing(b) });
    }
    try t.print();
}
pub fn matches(v: V) !void {
    if (c.json) return c.print(v);
    if (rows(v, "cards").len == 0) try line("No card has that.", .{});
    var t = Table{};
    for (rows(v, "cards")) |x| try t.add(&.{ str(x, "code"), str(x, "title"), cat(&.{ "in ", str(x, "listName"), " on ", str(x, "boardName") }) });
    try t.print();
    if (c.yes(v, "more")) try line("There are more. Use more words to find them.", .{});
    if (field(v, "archived") != .null) try line("The archive has {d}. Add --archived to see {s}.", .{ num(v, "archived"), if (num(v, "archived") == 1) "it" else "them" });
}
pub fn assigned(v: V) !void {
    if (c.json) return c.print(v);
    const me = try api.me();
    if (rows(v, "cards").len == 0) try line("No card is waiting.", .{});
    for (rows(v, "cards")) |x| {
        const due = if (str(x, "due").len > 0) cat(&.{ ", due ", str(x, "due") }) else "";
        const nobody = if (field(x, "assignee") == .object) "" else ", assigned to nobody";
        try line("{s}  {s}  in {s} on {s}{s}{s}", .{ str(x, "code"), str(x, "title"), str(x, "listName"), str(x, "boardName"), due, nobody });
        const m = field(x, "lastComment");
        if (m == .object) try line("  {s}, {s}: {s}", .{ actor(field(m, "author"), me), when(str(m, "createdAt")), str(m, "text") });
    }
    if (c.yes(v, "more")) try line("There are more, older than these.", .{});
    for (rows(v, "done")) |d| try line("and {d} in {s} on {s}", .{ num(d, "count"), str(d, "listName"), str(d, "boardName") });
}
fn extras(x: V, me: S) !S {
    var parts: c.Strings = .empty;
    if (field(x, "assignee") == .object) try parts.append(c.a, actor(field(x, "assignee"), me));
    if (str(x, "due").len > 0) try parts.append(c.a, cat(&.{ "due ", str(x, "due") }));
    for (rows(x, "labels")) |l| if (l == .string) try parts.append(c.a, l.string);
    if (num(x, "itemsTotal") > 0) try parts.append(c.a, fmt("{d}/{d} done", .{ num(x, "itemsDone"), num(x, "itemsTotal") }));
    if (num(x, "comments") > 0) try parts.append(c.a, count(num(x, "comments"), "comment"));
    if (num(x, "attachments") > 0) try parts.append(c.a, count(num(x, "attachments"), "file"));
    return if (parts.items.len == 0) "" else cat(&.{ " [", c.join(parts.items, ", "), "]" });
}
fn comment(m: V, me: S, indent: S) !void {
    try line("{s}{s}  {s}, {s}\n{s}  {s}", .{ indent, str(m, "id"), actor(field(m, "author"), me), when(str(m, "createdAt")), indent, try std.mem.replaceOwned(u8, c.a, str(m, "text"), "\n", cat(&.{ "\n  ", indent })) });
}
pub fn board(v: V) !void {
    if (c.json) return c.print(v);
    const me = try api.me();
    const b = field(v, "board");
    const code = str(b, "code");
    try line("{s}{s}\n{s}  {s}/b/{s}", .{ str(b, "name"), mark(b), code, api.url, code });
    const who = try sharing(v);
    if (who.len > 0) try line("{c}{s}", .{ std.ascii.toUpper(who[0]), who[1..] });
    for (rows(v, "lists")) |l| {
        const id = str(l, "id");
        var n: i64 = 0;
        var older: i64 = 0;
        for (rows(v, "cards")) |x| {
            if (eq(str(x, "listId"), id)) n += 1;
        }
        for (rows(v, "older")) |x| {
            if (eq(str(x, "listId"), id)) older = num(x, "count");
        }
        const limit = if (num(l, "cardLimit") > 0) fmt(", limit {d}", .{num(l, "cardLimit")}) else "";
        try line("\n{s} ({s}{s}{s})  {s}", .{ str(l, "name"), count(n + older, "card"), limit, if (c.yes(l, "done")) ", done" else "", id });
        for (rows(v, "cards")) |x| {
            if (!eq(str(x, "listId"), id)) continue;
            try line("  {s}  {s}{s}", .{ str(x, "code"), str(x, "title"), try extras(x, me) });
            for (rows(v, "descriptions")) |d| if (eq(str(d, "cardId"), str(x, "id"))) try line("    {s}", .{try std.mem.replaceOwned(u8, c.a, str(d, "text"), "\n", "\n    ")});
            for (rows(v, "comments")) |m| if (eq(str(m, "cardId"), str(x, "id"))) try comment(m, me, "    ");
        }
        if (older > 0) try line("  and {s}, see them with --list {s}", .{ count(older, "older card"), c.encode(str(l, "name")) });
    }
}
pub fn card(v: V) !void {
    if (c.json) return c.print(v);
    const x = field(v, "card");
    const b = try api.get(cat(&.{ "/boards/", str(x, "boardId") }));
    const me = try api.me();
    const name = @import("find.zig").listName(b, str(x, "listId"));
    const code = str(x, "code");
    try line("{s}{s}\n{s}  {s}/b/{s}\nIn {s}{s}{s}", .{ str(x, "title"), mark(x), code, api.url, code, name, if (name.len > 0) " on " else "", str(field(b, "board"), "name") });
    if (field(x, "assignee") == .object) try line("Assigned to {s}", .{actor(field(x, "assignee"), me)});
    if (str(x, "due").len > 0) try line("Due {s}", .{str(x, "due")});
    if (rows(x, "labels").len > 0) try line("Labels: {s}", .{try strings(rows(x, "labels"))});
    if (str(v, "description").len > 0) try line("\n{s}", .{str(v, "description")});
    if (rows(v, "links").len > 0) try line("\nLinks:", .{});
    for (rows(v, "links")) |l| try line("  {s}  {s}  {s}", .{ str(l, "id"), str(l, "name"), str(l, "url") });
    for (rows(v, "checklists")) |l| {
        try line("\nChecklist: {s}  {s}", .{ str(l, "name"), str(l, "id") });
        for (rows(v, "items")) |i| if (eq(str(i, "checklistId"), str(l, "id"))) try line("  [{s}] {s}  {s}", .{ if (c.yes(i, "done")) "x" else " ", str(i, "id"), str(i, "text") });
    }
    if (rows(v, "comments").len > 0) try line("\nComments:", .{});
    for (rows(v, "comments")) |m| try comment(m, me, "  ");
    if (rows(v, "attachments").len > 0) try line("\nFiles:", .{});
    for (rows(v, "attachments")) |f| try line("  {s}  {s} ({s}, {s})", .{ str(f, "id"), str(f, "name"), str(f, "type"), size(num(f, "size")) });
}

const SystemTime = extern struct { year: u16, month: u16, day_of_week: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };
extern "kernel32" fn SystemTimeToTzSpecificLocalTime(tz: ?*anyopaque, utc: *const SystemTime, local: *SystemTime) callconv(.winapi) i32;
var local_zone: ?std.tz.Tz = null;
var loaded = false;
fn loadZone() ?std.tz.Tz {
    const tz = c.env.get("TZ") orelse "";
    const path = if (tz.len == 0) "/etc/localtime" else if (tz[0] == '/') tz else cat(&.{ "/usr/share/zoneinfo/", tz });
    const file = std.Io.Dir.cwd().openFile(c.io, path, .{}) catch return null;
    defer file.close(c.io);
    var buf: [8192]u8 = undefined;
    var r = file.reader(c.io, &buf);
    return std.tz.Tz.parse(std.heap.page_allocator, &r.interface) catch null;
}
fn offset(seconds: i64) i64 {
    if (!loaded) {
        local_zone = loadZone();
        loaded = true;
    }
    const zone = local_zone orelse return 0;
    var delta: i64 = 0;
    for (zone.transitions) |tr| {
        if (tr.ts > seconds) break;
        delta = tr.timetype.offset;
    }
    return delta;
}
pub fn when(s: S) S {
    const sec = time.parse(s);
    if (@import("builtin").os.tag == .windows) {
        const t = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(0, sec)) };
        const yr = t.getEpochDay().calculateYearDay();
        const d = yr.calculateMonthDay();
        const h = t.getDaySeconds();
        const utc = SystemTime{ .year = yr.year, .month = @backingInt(d.month), .day_of_week = 0, .day = d.day_index + 1, .hour = h.getHoursIntoDay(), .minute = h.getMinutesIntoHour(), .second = h.getSecondsIntoMinute(), .ms = 0 };
        var local: SystemTime = undefined;
        if (SystemTimeToTzSpecificLocalTime(null, &utc, &local) != 0) return fmt("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ local.year, local.month, local.day, local.hour, local.minute });
    }
    const stamp = time.format(sec + offset(sec));
    return cat(&.{ stamp[0..10], " ", stamp[11..16] });
}
