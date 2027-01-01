//! Copies everything from one database to another, which may be of the other kind.
const std = @import("std");
const rules = @import("rules.zig");
const db = @import("db.zig");
const R = *rules.Request;
const C = *db.Connection;
const E = db.Error;

/// Tables that others refer to come first. The one called install isn't here: each database has its own.
const tables = [_][]const u8{
    "account",       "people",          "pictures",       "reset_links",      "browsers",
    "secrets",       "sessions",        "agents",         "paused_teams",     "boards",
    "board_codes",   "board_people",    "lists",          "cards",            "card_codes",
    "checklists",    "checklist_items", "links",          "comments",         "card_history",
    "attachments",   "streams",         "events",         "event_things",     "unseen",
    "oauth_clients", "oauth_documents", "oauth_requests", "oauth_challenges", "oauth_grants",
    "updates",       "seats",           "accepted_terms", "waiting",
};

const Kind = enum { text, json, number, truth, time, bytes };
const Column = struct { name: []const u8, kind: Kind };

/// Returns how many rows it copied.
pub fn run(r: R, from: C, to: C) E!usize {
    try from.look(r);
    defer from.undo(r) catch {};
    try to.change(r);
    errdefer to.undo(r) catch {};
    const used = try to.maybe(r, struct { is: bool }, "SELECT EXISTS (SELECT 1 FROM boards) OR EXISTS (SELECT 1 FROM account)", .{});
    if (used.?.is) return r.fail(409, "the database to copy to already has boards or an account, so nothing was copied", .{});
    // A server that ran on it for a moment leaves keys and settings behind.
    var i = tables.len;
    while (i > 0) {
        i -= 1;
        _ = try to.texts(r, try r.a.dupeSentinel(u8, try r.print("DELETE FROM {s}", .{tables[i]}), 0), &.{});
    }
    var rows: usize = 0;
    for (tables) |t| rows += try table(r, from, to, t);
    try to.commit(r);
    return rows;
}

fn table(r: R, from: C, to: C, name: []const u8) E!usize {
    // The order of the columns can differ, and so can how each one is stored.
    const all = try columns(r, from, name);
    const there = try columns(r, to, name);
    var read: std.ArrayList(u8) = .empty;
    var list: std.ArrayList(u8) = .empty;
    var values: std.ArrayList(u8) = .empty;
    for (all, 1..) |c, i| {
        const kind = for (there) |x| {
            if (std.mem.eql(u8, x.name, c.name)) break x.kind;
        } else return r.internal("the other database has no {s} in {s}", .{ c.name, name });
        // JSON is text in PostgreSQL, and can be bytes in SQLite.
        const text = kind == .text or c.kind == .text;
        const comma = if (i > 1) ", " else "";
        try list.print(r.a, "{s}{s}", .{ comma, c.name });
        // In between, everything is text: a number, a time in microseconds, or bytes as letters.
        const postgres = from.* == .postgres;
        try read.print(r.a, "{s}", .{comma});
        try switch (if (text) .text else c.kind) {
            .text, .json, .number => read.print(r.a, "CAST({s} AS text)", .{c.name}),
            .truth => read.print(r.a, "CAST(CAST({s} AS integer) AS text)", .{c.name}),
            .time => if (postgres) read.print(r.a, "CAST(CAST(extract(epoch FROM {s}) * 1000000 AS bigint) AS text)", .{c.name}) else read.print(r.a, "CAST({s} AS text)", .{c.name}),
            .bytes => if (postgres) read.print(r.a, "encode({s}, 'hex')", .{c.name}) else read.print(r.a, "CASE WHEN {s} IS NOT NULL THEN hex({s}) END", .{ c.name, c.name }),
        };
        try values.print(r.a, "{s}", .{comma});
        try if (to.* == .postgres) switch (kind) {
            // PostgreSQL finds out what it is.
            .text, .json, .number => values.print(r.a, "${d}", .{i}),
            .truth => values.print(r.a, "CAST(CAST(${d} AS integer) AS boolean)", .{i}),
            .time => values.print(r.a, "timestamptz 'epoch' + CAST(${d} AS bigint) * interval '1 microsecond'", .{i}),
            .bytes => values.print(r.a, "decode(${d}, 'hex')", .{i}),
        } else switch (if (text and kind == .bytes) .json else kind) {
            .text => values.print(r.a, "?{d}", .{i}),
            .json => values.print(r.a, "CAST(?{d} AS blob)", .{i}),
            .number, .truth, .time => values.print(r.a, "CAST(?{d} AS integer)", .{i}),
            .bytes => values.print(r.a, "unhex(?{d})", .{i}),
        };
    }
    const insert = try r.a.dupeSentinel(u8, try r.print("INSERT INTO {s} ({s}) VALUES ({s})", .{ name, list.items, values.items }), 0);
    // A few rows at a time, so it never holds a whole table.
    const some = 200;
    if (from.* == .postgres) _ = try from.texts(r, try r.a.dupeSentinel(u8, try r.print("DECLARE all_of_{s} CURSOR FOR SELECT {s} FROM {s}", .{ name, read.items, name }), 0), &.{});
    var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena.deinit();
    var n: usize = 0;
    while (true) {
        _ = arena.reset(.retain_capacity);
        var part: rules.Request = .{ .io = r.io, .a = arena.allocator() };
        const sql = if (from.* == .postgres)
            try part.print("FETCH {d} FROM all_of_{s}", .{ some, name })
        else
            try part.print("SELECT {s} FROM {s} LIMIT {d} OFFSET {d}", .{ read.items, name, some, n });
        const rows = try from.texts(&part, try part.a.dupeSentinel(u8, sql, 0), &.{});
        for (rows) |row| _ = try to.texts(&part, insert, row);
        n += rows.len;
        if (rows.len < some) return n;
    }
}

pub fn columns(r: R, c: C, name: []const u8) E![]const Column {
    const rows = try c.texts(r, if (c.* == .postgres)
        "SELECT column_name, data_type FROM information_schema.columns WHERE table_schema = current_schema() AND table_name = $1 ORDER BY ordinal_position"
    else
        "SELECT name, type FROM pragma_table_info(?1)", &.{try r.a.dupeSentinel(u8, name, 0)});
    const kinds: std.StaticStringMap(Kind) = comptime .initComptime(.{
        .{ "integer", .number }, .{ "bigint", .number }, .{ "boolean", .truth }, .{ "timestamp", .time }, .{ "timestamp with time zone", .time }, .{ "blob", .bytes }, .{ "bytea", .bytes },
    });
    const out = try r.a.alloc(Column, rows.len);
    for (out, rows) |*x, row| x.* = .{ .name = row[0].?, .kind = kinds.get(try std.ascii.allocLowerString(r.a, row[1].?)) orelse .text };
    return out;
}
