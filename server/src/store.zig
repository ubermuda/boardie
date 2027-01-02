//! All SQL except that of beta.zig, on the tables that the Go server made. The columns of a query are in the order of the
//! fields of what it returns.
const std = @import("std");
const Io = std.Io;
const m = @import("model.zig");
const rules = @import("rules.zig");
const db = @import("db.zig");
const views = @import("views.zig");
const Query = @import("search.zig").Query;

pub const Connection = db.Connection;
const Blob = db.Blob;
const R = *rules.Request;
const C = *Connection;
const E = db.Error;
const Id = m.Id;

pub const Db = struct {
    const readers = 4;

    address: [:0]const u8,
    gpa: std.mem.Allocator,
    writer: Connection,
    writing: Io.Mutex = .init,

    pool: [readers]Connection = undefined,
    idle: [readers]*Connection = undefined,
    idle_len: usize = 0,
    made: usize = 0,
    lock: Io.Mutex = .init,
    free: Io.Condition = .init,

    pub fn open(gpa: std.mem.Allocator, address: [:0]const u8) !Db {
        return .{ .address = address, .gpa = gpa, .writer = try .open(gpa, address, true) };
    }

    /// Lets what is being saved finish, and nothing after it. The last connection to an SQLite
    /// file that closes puts everything in that one file. PostgreSQL notices by itself.
    pub fn close(d: *Db, io: Io) void {
        d.writing.lockUncancelable(io);
        d.lock.lockUncancelable(io);
        if (d.writer != .sqlite) return;
        for (d.idle[0..d.idle_len]) |c| c.close();
        d.writer.close();
    }

    /// Whether the database answers.
    pub fn ping(d: *Db, r: R) E!void {
        const c = try d.read(r);
        defer d.done(r, c);
        _ = try c.maybe(r, struct { one: i64 }, "SELECT 1", .{});
    }

    /// Starts reads that all see the same moment.
    pub fn read(d: *Db, r: R) E!C {
        const c = take: {
            d.lock.lockUncancelable(r.io);
            defer d.lock.unlock(r.io);
            while (true) {
                if (d.idle_len > 0) {
                    d.idle_len -= 1;
                    break :take d.idle[d.idle_len];
                }
                if (d.made < readers) {
                    const c = &d.pool[d.made];
                    c.* = Connection.open(d.gpa, d.address, false) catch return r.internal("opening the database", .{});
                    d.made += 1;
                    break :take c;
                }
                d.free.waitUncancelable(r.io, &d.lock);
            }
        };
        errdefer d.give(r, c);
        try c.look(r);
        return c;
    }

    pub fn done(d: *Db, r: R, c: C) void {
        c.undo(r) catch {};
        d.give(r, c);
    }

    fn give(d: *Db, r: R, c: C) void {
        d.lock.lockUncancelable(r.io);
        d.idle[d.idle_len] = c;
        d.idle_len += 1;
        d.lock.unlock(r.io);
        d.free.signal(r.io);
    }
};

// Events

pub fn lastSeq(c: C, r: R, owner: Id) E!i64 {
    return (try c.maybe(r, i64, "SELECT coalesce(max(seq), 0) FROM streams WHERE owner_id = ?1", .{owner})).?;
}

pub fn nextSeq(c: C, r: R, owner: Id) E!i64 {
    return (try c.maybe(r, i64, "INSERT INTO streams (owner_id, seq) VALUES (?1, 1) ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq + 1 RETURNING seq", .{owner})).?;
}

/// Lets other servers on the same database wait with what they change for this owner, until this transaction
/// ends. On this server only one transaction changes something at a time.
pub fn lockTeam(c: C, r: R, owner: Id) E!void {
    if (c.* == .postgres) _ = try c.run(r, "INSERT INTO streams (owner_id, seq) VALUES (?1, 0) ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq", .{owner});
}

pub fn insertEvent(c: C, r: R, owner: Id, seq: i64, payload: []const u8, at: m.Time) E!void {
    const sql = "INSERT INTO events (owner_id, seq, payload, created_at) VALUES (?1, ?2, ?3, ?4)";
    // Other servers on the same database hear of it when it is saved.
    _ = try c.run(r, .{ .sqlite = sql, .postgres = db.post(sql ++ " RETURNING pg_notify('events', owner_id::text || ' ' || seq)") }, .{ owner, seq, payload, at });
}

/// The bytes of everything that a team wrote, with some more for each thing. Events aren't part of it.
pub fn teamText(c: C, r: R, owner: Id, more: i64) E!i64 {
    const on_card = " JOIN cards c ON c.id = x.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1";
    const parts = [_][2][:0]const u8{
        .{ "octet_length(x.name) + octet_length(x.labels) + octet_length(x.views)", "boards x WHERE x.owner_id = ?1" },
        .{ "octet_length(x.code)", "board_codes x WHERE x.owner_id = ?1" },
        .{ "octet_length(x.name)", "lists x JOIN boards b ON b.id = x.board_id WHERE b.owner_id = ?1" },
        .{ "octet_length(x.title) + octet_length(x.description) + coalesce(octet_length(x.labels), 0)", "cards x JOIN boards b ON b.id = x.board_id WHERE b.owner_id = ?1" },
        .{ "octet_length(x.name)", "checklists x" ++ on_card },
        .{ "octet_length(x.text)", "checklist_items x" ++ on_card },
        .{ "octet_length(x.url) + octet_length(x.name)", "links x" ++ on_card },
        .{ "octet_length(x.text)", "comments x" ++ on_card },
        .{ "octet_length(x.text) + coalesce(octet_length(x.previous_description), 0)", "card_history x" ++ on_card },
        .{ "octet_length(x.name)", "people x WHERE x.owner_id = ?1" },
        .{ "octet_length(x.name)", "agents x JOIN people p ON p.id = x.person_id WHERE p.owner_id = ?1" },
    };
    // The length is stored with a text, so the texts themselves aren't read.
    const sql: [:0]const u8 = comptime sql: {
        var all: [:0]const u8 = "";
        for (parts, 0..) |p, i| all = all ++ (if (i > 0) " UNION ALL " else "") ++ "SELECT count(*) * CAST(?2 AS bigint) + coalesce(sum(" ++ p[0] ++ "), 0) AS n FROM " ++ p[1];
        break :sql "SELECT CAST(sum(s.n) AS bigint) FROM (" ++ all ++ ") s";
    };
    return (try c.maybe(r, i64, sql, .{ owner, more })).?;
}

/// Removes the oldest events of a team until half of the most is left, when they take more than that. The last
/// one always stays. Returns what they take then.
pub fn trimEvents(c: C, r: R, owner: Id, most: i64, more: i64) E!i64 {
    const all = try eventsSize(c, r, owner, more);
    if (all <= most) return all;
    _ = try c.run(r, comptime .{ .sqlite = oldEvents("octet_length(payload)"), .postgres = db.post(oldEvents("pg_column_size(payload)")) }, .{ owner, more, @divTrunc(most, 2) });
    return eventsSize(c, r, owner, more);
}

fn eventsSize(c: C, r: R, owner: Id, more: i64) E!i64 {
    const start, const end = .{ "SELECT CAST(count(*) * CAST(?2 AS bigint) + coalesce(sum(", "), 0) AS bigint) FROM events WHERE owner_id = ?1" };
    return (try c.maybe(r, i64, comptime .{ .sqlite = start ++ "octet_length(payload)" ++ end, .postgres = db.post(start ++ "pg_column_size(payload)" ++ end) }, .{ owner, more })).?;
}

fn oldEvents(comptime length: []const u8) [:0]const u8 {
    return "DELETE FROM events WHERE owner_id = ?1 AND seq <= (SELECT max(e.seq) FROM (SELECT seq, sum(" ++ length ++ " + CAST(?2 AS bigint)) OVER (ORDER BY seq DESC) AS size FROM events WHERE owner_id = ?1) e WHERE e.size > CAST(?3 AS bigint)) AND seq < (SELECT s.seq FROM streams s WHERE s.owner_id = ?1)";
}

/// Keeps an event until those on its board have seen it, except for one.
pub fn insertUnseen(c: C, r: R, owner: Id, seq: i64, on: Id, except: Id) E!void {
    _ = try c.run(r, "INSERT INTO unseen (person_id, board_id, owner_id, seq) SELECT person_id, board_id, ?1, ?2 FROM board_people WHERE board_id = ?3 AND person_id <> ?4", .{ owner, seq, on, except });
}

/// Tells other servers that access may have ended for somebody.
pub fn askToCheck(c: C, r: R) E!void {
    if (c.* == .postgres) _ = try c.run(r, .{ .sqlite = "", .postgres = "SELECT pg_notify('events', ' 0')" }, .{});
}

pub const Saved = struct { seq: i64, payload: []const u8 };

/// The next events, but no more than so many, and none after the first that goes over so many bytes.
pub fn eventsSince(c: C, r: R, owner: Id, seq: i64, limit: i64, bytes: i64) E![]Saved {
    const all = try c.all(r, Saved, comptime .{ .sqlite = nextEvents("payload"), .postgres = db.post(nextEvents("payload::text")) }, .{ owner, seq, limit, bytes });
    for (all) |*e| e.payload = try inOrder(c, r, e.payload);
    return all;
}

fn nextEvents(comptime text: []const u8) [:0]const u8 {
    return "SELECT seq, payload FROM (SELECT seq, payload, sum(size) OVER (ORDER BY seq) - size AS ahead FROM (SELECT seq, payload, octet_length(" ++ text ++ ") AS size FROM events WHERE owner_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3) e) f WHERE ahead < ?4 ORDER BY seq";
}

/// Keeps what an event holds texts of next to it, to find it quickly once one of them is deleted. ids is
/// a JSON list, with each once.
pub fn insertEventThings(c: C, r: R, owner: Id, seq: i64, ids: []const u8) E!void {
    _ = try c.run(r, .{
        .sqlite = "INSERT INTO event_things (owner_id, seq, thing_id) SELECT ?1, ?2, value FROM json_each(?3)",
        .postgres = "INSERT INTO event_things (owner_id, seq, thing_id) SELECT $1::uuid, $2::bigint, value::uuid FROM jsonb_array_elements_text($3::jsonb)",
    }, .{ owner, seq, ids });
}

/// The events that hold one of some things. ids is a JSON list. The + keeps SQLite from reading all
/// events of the owner instead of using the index on things.
pub fn eventsAbout(c: C, r: R, owner: Id, before: i64, ids: []const u8) E![]i64 {
    return c.all(r, i64, .{
        .sqlite = "SELECT DISTINCT seq FROM event_things WHERE thing_id IN (SELECT value FROM json_each(?3)) AND +owner_id = ?1 AND seq < ?2",
        .postgres = "SELECT DISTINCT seq FROM event_things WHERE thing_id = ANY(ARRAY(SELECT jsonb_array_elements_text($3::jsonb)::uuid)) AND owner_id = $1 AND seq < $2",
    }, .{ owner, before, ids });
}

/// Takes the values and texts of some things out of an event.
pub fn changeEvent(c: C, r: R, owner: Id, seq: i64, ids: []const Id) E!void {
    const payload = try c.maybe(r, []const u8, "SELECT payload FROM events WHERE owner_id = ?1 AND seq = ?2", .{ owner, seq }) orelse return;
    const kept = m.eventWithout(r.a, payload, ids) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else r.internal("an event isn't readable: {t}", .{e});
    _ = try c.run(r, "UPDATE events SET payload = ?3 WHERE owner_id = ?1 AND seq = ?2", .{ owner, seq, kept orelse return });
}

fn inOrder(c: C, r: R, payload: []const u8) E![]const u8 {
    if (c.* == .sqlite) return payload;
    return m.eventInOrder(r.a, payload) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else r.internal("an event isn't readable: {t}", .{e});
}

fn allInOrder(c: C, r: R, all: [][]const u8) E![][]const u8 {
    for (all) |*e| e.* = try inOrder(c, r, e.*);
    return all;
}

/// Selects events without what changed.
fn withoutChanges(comptime rest: [:0]const u8) struct { sqlite: [:0]const u8, postgres: [:0]const u8 } {
    return comptime .{ .sqlite = "SELECT json_remove(e.payload, '$.changes')" ++ rest, .postgres = db.post("SELECT e.payload - 'changes'" ++ rest) };
}

/// With a CAST around the board, SQLite goes by the number of the events, which has only a few to look at.
pub fn eventsTold(c: C, r: R, owner: Id, on: Id, after: i64, before: i64, limit: i64) E![][]const u8 {
    const rest = " FROM events e WHERE owner_id = ?1 AND seq > ?2 AND seq < ?3 AND payload ->> 'boardId' = CAST(?4 AS text) AND payload ->> 'did' IS NOT NULL ORDER BY seq DESC LIMIT ?5";
    return allInOrder(c, r, try c.all(r, []const u8, withoutChanges(rest), .{ owner, after, before, on, limit }));
}

pub fn eventsUnseen(c: C, r: R, person: Id, on: Id, limit: i64) E![][]const u8 {
    return allInOrder(c, r, try c.all(r, []const u8, withoutChanges(" FROM unseen u JOIN events e ON e.owner_id = u.owner_id AND e.seq = u.seq WHERE u.person_id = ?1 AND u.board_id = ?2 ORDER BY u.seq DESC LIMIT ?3"), .{ person, on, limit }));
}

pub fn seeEvents(c: C, r: R, person: Id, on: Id, s: m.Seen) E!usize {
    return c.run(r, "DELETE FROM unseen WHERE person_id = ?1 AND board_id = ?2 AND seq > ?3 AND seq <= ?4", .{ person, on, s.after, s.through });
}

/// Changes the name next to what a person did, and the lines of the history that name them.
pub fn renameEverywhere(c: C, r: R, owner: Id, person: Id, name: []const u8, lines: []const m.Line) E!void {
    _ = try c.run(r, "UPDATE comments SET author_name = ?2 WHERE author_person = ?1 AND NOT author_automated", .{ person, name });
    _ = try c.run(r, "UPDATE card_history SET actor_name = ?2 WHERE actor_person = ?1 AND NOT actor_automated", .{ person, name });
    const of_team = " AND card_id IN (SELECT c.id FROM cards c JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1)";
    for (lines) |l| _ = try c.run(r, comptime .{
        .sqlite = "UPDATE card_history SET text = substr(text, 1, length(text) - length(?3)) || ?4 WHERE substr(text, 1, length(?2)) = ?2 AND substr(text, -length(?3)) = ?3" ++ of_team,
        .postgres = db.post("UPDATE card_history SET text = substr(text, 1, length(text) - length(?3::text)) || ?4::text WHERE substr(text, 1, length(?2::text)) = ?2::text AND right(text, length(?3::text)) = ?3::text" ++ of_team),
    }, .{ owner, l.head, l.tail, l.now });
    // Also in the events of the last days, a few at a time because some can be large.
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    var last: i64 = 0;
    while (true) {
        _ = arena.reset(.{ .retain_with_limit = 1 << 20 });
        var part: rules.Request = .{ .io = r.io, .a = arena.allocator() };
        const wrong = "events still have a name that should go";
        const some = eventsSince(c, &part, owner, last, 500, 1 << 20) catch |e| return if (e == error.OutOfMemory) e else r.internal(wrong, .{});
        if (some.len == 0) return;
        for (some) |e| {
            last = e.seq;
            const now = m.eventRenamed(part.a, e.payload, person, name, lines) catch |x| return if (x == error.OutOfMemory) error.OutOfMemory else r.internal(wrong, .{});
            _ = try c.run(r, "UPDATE events SET payload = ?3 WHERE owner_id = ?1 AND seq = ?2", .{ owner, e.seq, now orelse continue });
        }
    }
}

// Who is on a board

const member_columns = "p.id, p.name, p.color, p.picture, m.role, CASE WHEN p.invite_hash IS NOT NULL AND p.last_active_at IS NULL THEN true END";
pub const OnBoard = struct { board: Id, member: m.Member };

pub fn boardPeople(c: C, r: R, on: Id) E![]m.Member {
    return c.all(r, m.Member, "SELECT " ++ member_columns ++ " FROM board_people m JOIN people p ON p.id = m.person_id WHERE m.board_id = ?1 ORDER BY p.created_at, p.id", .{on});
}

/// Everyone on each board that a person is on.
fn allBoardPeople(c: C, r: R, person: Id) E![]OnBoard {
    return c.all(r, OnBoard, "SELECT m.board_id, " ++ member_columns ++ " FROM board_people mine JOIN board_people m ON m.board_id = mine.board_id JOIN people p ON p.id = m.person_id WHERE mine.person_id = ?1 ORDER BY p.created_at, p.id", .{person});
}

/// A board that a person is on, and whether nobody else is an admin there.
pub const Of = struct { board: Id, alone: bool };

/// The boards of a person, and whether nobody else is an admin there. Somebody who was invited and
/// hasn't come in yet can't manage a board.
pub fn boardsOf(c: C, r: R, person: Id) E![]Of {
    return c.all(r, Of,
        \\SELECT m.board_id, m.role = 'admin' AND NOT EXISTS (
        \\    SELECT 1 FROM board_people o JOIN people p ON p.id = o.person_id
        \\    WHERE o.board_id = m.board_id AND o.person_id <> m.person_id AND o.role = 'admin' AND (p.invite_hash IS NULL OR p.last_active_at IS NOT NULL))
        \\FROM board_people m WHERE m.person_id = ?1 ORDER BY m.board_id
    , .{person});
}

pub fn peopleOn(c: C, r: R, on: Id) E![]Id {
    return c.all(r, Id, "SELECT person_id FROM board_people WHERE board_id = ?1", .{on});
}

pub fn setBoardPerson(c: C, r: R, on: Id, person: Id, role: m.Role) E!void {
    _ = try c.run(r, "INSERT INTO board_people (board_id, person_id, role) VALUES (?1, ?2, ?3) ON CONFLICT (board_id, person_id) DO UPDATE SET role = excluded.role", .{ on, person, @as([]const u8, @tagName(role)) });
}

pub fn removeBoardPerson(c: C, r: R, on: Id, person: Id) E!void {
    _ = try c.run(r, "DELETE FROM unseen WHERE person_id = ?1 AND board_id = ?2", .{ person, on });
    _ = try c.run(r, "DELETE FROM board_people WHERE board_id = ?1 AND person_id = ?2", .{ on, person });
}

// Boards

/// The boards of a person, in the order that they gave them. Those who can only read, can only read everywhere.
pub fn boards(c: C, r: R, person: Id, read_only: bool) E![]m.BoardSummary {
    const Row = struct { id: Id, code: []const u8, name: []const u8, color: []const u8, createdAt: m.Time, role: m.Role, place: i64, dueSoon: i64, views: m.Raw, cards: m.Raw };
    const rows = try c.all(r, Row, .{ .sqlite =
        \\SELECT b.id, b.code, b.name, b.color, b.created_at, m.role, m.place, b.due_soon, b.views,
        \\       (SELECT json_group_array(n.cards) FROM (
        \\           SELECT (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
        \\           FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL ORDER BY l.position) n)
        \\FROM boards b JOIN board_people m ON m.board_id = b.id WHERE m.person_id = ?1 AND b.archived_at IS NULL ORDER BY m.place = 0, m.place, b.created_at, b.id
    , .postgres =
        \\SELECT b.id, b.code, b.name, b.color, b.created_at, m.role, m.place, b.due_soon, b.views,
        \\       (SELECT coalesce(json_agg(n.cards ORDER BY n.position), '[]') FROM (
        \\           SELECT l.position, (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
        \\           FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL) n)
        \\FROM boards b JOIN board_people m ON m.board_id = b.id WHERE m.person_id = $1 AND b.archived_at IS NULL ORDER BY m.place = 0, m.place, b.created_at, b.id
    }, .{person});
    const everyone = try allBoardPeople(c, r, person);
    const out = try r.a.alloc(m.BoardSummary, rows.len);
    for (rows, out) |b, *o| {
        var members: std.ArrayList(m.Member) = .empty;
        for (everyone) |x| if (std.mem.eql(u8, x.board, b.id)) try members.append(r.a, x.member);
        o.* = .{ .id = b.id, .code = b.code, .name = b.name, .color = b.color, .createdAt = b.createdAt, .role = if (read_only) .read else b.role, .people = members.items, .cardsPerList = b.cards, .place = if (b.place > 0) b.place else null, .dueSoon = b.dueSoon, .views = try views.list(r, b.views) };
    }
    return out;
}

/// Cards of a list that are the same to a view: how many, without those in the archive.
pub const Alike = struct { board: Id, list: Id, done: bool, labels: ?m.Raw, assignee: ?Id, due: ?[]const u8, cards: i64 };

/// Those on the boards of a person that have views, from left to right. An empty list has one with no cards.
pub fn alike(c: C, r: R, person: Id) E![]Alike {
    return c.all(r, Alike,
        \\SELECT l.board_id, l.id, l.done, c.labels, coalesce(c.assignee_agent, c.assignee_person), c.due, count(c.id)
        \\FROM board_people m JOIN boards b ON b.id = m.board_id JOIN lists l ON l.board_id = b.id LEFT JOIN cards c ON c.list_id = l.id AND c.archived_at IS NULL
        \\WHERE m.person_id = ?1 AND b.views <> '[]' AND b.archived_at IS NULL AND l.archived_at IS NULL
        \\GROUP BY l.board_id, l.id, l.done, l.position, c.labels, c.assignee_agent, c.assignee_person, c.due ORDER BY l.board_id, l.position, l.id
    , .{person});
}

/// Says where a board is among those of a person.
pub fn placeBoard(c: C, r: R, on: Id, person: Id, place: i64) E!void {
    _ = try c.run(r, "UPDATE board_people SET place = ?3 WHERE board_id = ?1 AND person_id = ?2", .{ on, person, place });
}

/// A board, and what a person may do there.
pub const Seen = struct { board: m.Board, role: m.Role };

pub fn board(c: C, r: R, person: Id, id: Id) E!Seen {
    return c.one(r, "board", Seen, "SELECT b.id, b.code, b.name, b.color, b.created_at, b.archived_at, b.card_front, b.due_soon, b.labels, b.label_place, b.views, m.role FROM boards b JOIN board_people m ON m.board_id = b.id WHERE m.person_id = ?1 AND b.id = ?2", .{ person, id });
}

pub fn boardByCode(c: C, r: R, owner: Id, code: []const u8) E!Id {
    return c.one(r, "board", Id, "SELECT board_id FROM board_codes WHERE owner_id = ?1 AND code = ?2", .{ owner, code });
}

pub fn claimCode(c: C, r: R, owner: Id, on: Id, code: []const u8) E!Id {
    return c.one(r, "board", Id, "INSERT INTO board_codes (owner_id, code, board_id) VALUES (?1, ?2, ?3) ON CONFLICT (owner_id, code) DO UPDATE SET board_id = board_codes.board_id RETURNING board_id", .{ owner, code, on });
}

pub fn codes(c: C, r: R, owner: Id) E![][]const u8 {
    return c.all(r, []const u8, "SELECT code FROM board_codes WHERE owner_id = ?1", .{owner});
}

pub fn insertBoard(c: C, r: R, owner: Id, b: m.Board) E!void {
    return c.insert(r, "board", "INSERT INTO boards (id, owner_id, code, name, color, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)", .{ b.id, owner, b.code, b.name, b.color, b.createdAt });
}

/// Whether events of a board with this ID are still kept, also after it was deleted.
pub fn boardLeftovers(c: C, r: R, owner: Id, id: Id) E!bool {
    return try c.maybe(r, i64, "SELECT seq FROM events WHERE owner_id = ?1 AND payload ->> 'boardId' = ?2 LIMIT 1", .{ owner, id }) != null;
}

/// Whether attachments of a card with this ID are still kept, also after it was deleted.
pub fn cardLeftovers(c: C, r: R, id: Id) E!bool {
    return try c.maybe(r, Id, "SELECT id FROM attachments WHERE card_id = ?1 LIMIT 1", .{id}) != null;
}

pub fn deleteBoard(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM boards WHERE id = ?1", .{id});
}

pub fn updateBoard(c: C, r: R, b: m.Board) E!void {
    _ = try c.run(r, "UPDATE boards SET code = ?2, name = ?3, color = ?4, archived_at = ?5, card_front = ?6, due_soon = ?7, labels = ?8, label_place = ?9, views = ?10 WHERE id = ?1", .{ b.id, b.code, b.name, b.color, b.archivedAt, b.cardFront, b.dueSoon, b.labels, b.labelPlace, b.views });
}

// Lists

pub fn lists(c: C, r: R, on: Id) E![]m.List {
    return c.all(r, m.List, "SELECT id, board_id, name, color, card_limit, show_last, show_days, done, collapsed, position, archived_at FROM lists WHERE board_id = ?1 AND archived_at IS NULL ORDER BY position, id", .{on});
}

/// Archived ones too, after the others.
pub fn allLists(c: C, r: R, on: Id) E![]m.List {
    return c.all(r, m.List, "SELECT id, board_id, name, color, card_limit, show_last, show_days, done, collapsed, position, archived_at FROM lists WHERE board_id = ?1 ORDER BY archived_at IS NOT NULL, position, id", .{on});
}

pub fn list(c: C, r: R, person: Id, id: Id) E!m.List {
    return c.one(r, "list", m.List, "SELECT l.id, l.board_id, l.name, l.color, l.card_limit, l.show_last, l.show_days, l.done, l.collapsed, l.position, l.archived_at FROM lists l JOIN board_people m ON m.board_id = l.board_id WHERE m.person_id = ?1 AND l.id = ?2", .{ person, id });
}

pub fn insertList(c: C, r: R, l: m.List) E!void {
    return c.insert(r, "list", "INSERT INTO lists (id, board_id, name, color, card_limit, collapsed, position, show_last, show_days, done) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)", .{ l.id, l.boardId, l.name, l.color, l.cardLimit, l.collapsed, l.position, l.showLast, l.showDays, l.done });
}

pub fn updateList(c: C, r: R, l: m.List) E!void {
    _ = try c.run(r, "UPDATE lists SET name = ?2, color = ?3, card_limit = ?4, collapsed = ?5, position = ?6, archived_at = ?7, show_last = ?8, show_days = ?9, done = ?10 WHERE id = ?1", .{ l.id, l.name, l.color, l.cardLimit, l.collapsed, l.position, l.archivedAt, l.showLast, l.showDays, l.done });
}

// Cards

const assignee_columns = "CASE WHEN g.id IS NULL THEN a.name ELSE g.name END, g.id IS NOT NULL, a.id, CASE WHEN g.id IS NOT NULL THEN a.name END, g.id, CASE WHEN g.id IS NULL THEN a.color ELSE g.color END, g.icon, " ++
    "CASE WHEN g.id IS NULL THEN a.picture END";
const card_columns = "c.id, b.code || '-' || c.number, c.board_id, c.list_id, c.title, c.position, c.description <> '', c.items_done, c.items_total, c.comment_count, c.attachment_count, " ++ assignee_columns ++ ", c.created_at, c.in_list_since, c.assigned_at, c.archived_at, c.due, c.labels";
/// Who has the card: an agent or script and whose it is, or a person.
const card_assignee = " LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person) ";

pub fn cards(c: C, r: R, on: Id) E![]m.Card {
    return c.all(r, m.Card, "SELECT " ++ card_columns ++
        \\ FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
    ++ card_assignee ++
        \\WHERE c.board_id = ?1 AND c.archived_at IS NULL AND l.archived_at IS NULL ORDER BY c.position, c.id
    , .{on});
}

/// A place among the cards of a list, by when they came into it. ID decides between those of the same time.
pub const Place = struct {
    at: m.Time = .{ .us = 253_370_764_800_000_000 }, // the year 9999
    id: Id = "ffffffff-ffff-ffff-ffff-ffffffffffff",
};

/// The cards of a list that came in after a time, from a place on. The one that came in last is first.
pub fn latestCards(c: C, r: R, in: Id, after: m.Time, from: Place, limit: i64) E![]m.Card {
    return c.all(r, m.Card, "SELECT " ++ card_columns ++
        \\ FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
    ++ card_assignee ++
        \\WHERE c.list_id = ?1 AND c.archived_at IS NULL AND c.in_list_since > ?2 AND c.in_list_since <= ?3 AND (c.in_list_since < ?3 OR c.id <= ?4)
        \\ORDER BY c.in_list_since DESC, c.id DESC LIMIT ?5
    , .{ in, after, from.at, from.id, limit });
}

pub fn countCards(c: C, r: R, in: Id, from: Place) E!i64 {
    return c.one(r, "list", i64, "SELECT count(*) FROM cards c WHERE c.list_id = ?1 AND c.archived_at IS NULL AND c.in_list_since <= ?2 AND (c.in_list_since < ?2 OR c.id <= ?3)", .{ in, from.at, from.id });
}

pub fn card(c: C, r: R, person: Id, id: Id) E!m.Card {
    return c.one(r, "card", m.Card, "SELECT " ++ card_columns ++ " FROM cards c JOIN boards b ON b.id = c.board_id JOIN board_people m ON m.board_id = c.board_id" ++ card_assignee ++ "WHERE m.person_id = ?1 AND c.id = ?2", .{ person, id });
}

/// The card with a code, or the one that had it before it went to another board. No number is used twice.
pub fn cardByCode(c: C, r: R, owner: Id, code: []const u8, number: i64) E!Id {
    return c.one(r, "card", Id,
        \\SELECT c.id FROM board_codes k JOIN cards c ON c.board_id = k.board_id WHERE k.owner_id = ?1 AND k.code = ?2 AND c.number = ?3
        \\UNION ALL SELECT x.card_id FROM board_codes k JOIN card_codes x ON x.board_id = k.board_id WHERE k.owner_id = ?1 AND k.code = ?2 AND x.number = ?3
    , .{ owner, code, number });
}

pub fn deleteCard(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM cards WHERE id = ?1", .{id});
}

/// The IDs of all cards in a list, in their order, and then the archived ones.
pub fn cardsIn(c: C, r: R, list_id: Id) E![]Id {
    return c.all(r, Id, "SELECT id FROM cards WHERE list_id = ?1 ORDER BY archived_at IS NOT NULL, position, id", .{list_id});
}

pub fn deleteList(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM lists WHERE id = ?1", .{id});
}

/// Gives the card the next number of its board, and returns its code.
pub fn insertCard(c: C, r: R, x: m.Card, text: []const u8) E![]const u8 {
    const n = try nextNumber(c, r, x.boardId);
    try c.insert(r, "card", "INSERT INTO cards (id, board_id, list_id, title, description, position, created_at, in_list_since, number, assigned_at, due, labels, assignee_person, assignee_agent) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)", .{ x.id, x.boardId, x.listId, x.title, text, x.position, x.createdAt, x.inListSince, n.number, x.assignedAt, x.due, x.labels } ++ assigned(x.assignee));
    return r.print("{s}-{d}", .{ n.code, n.number });
}

const Next = struct { code: []const u8, number: i64 };
fn nextNumber(c: C, r: R, on: Id) E!Next {
    return c.one(r, "board", Next, "UPDATE boards SET last_card = last_card + 1 WHERE id = ?1 RETURNING code, last_card", .{on});
}

/// Puts a card on another board with the next number there, and returns its new code. The old one is kept.
pub fn changeBoard(c: C, r: R, id: Id, to: Id) E![]const u8 {
    const n = try nextNumber(c, r, to);
    _ = try c.run(r, "INSERT INTO card_codes (board_id, number, card_id) SELECT board_id, number, id FROM cards WHERE id = ?1", .{id});
    _ = try c.run(r, "UPDATE cards SET board_id = ?2, number = ?3 WHERE id = ?1", .{ id, to, n.number });
    return r.print("{s}-{d}", .{ n.code, n.number });
}

pub fn updateCard(c: C, r: R, x: m.Card) E!void {
    _ = try c.run(r, "UPDATE cards SET list_id = ?2, title = ?3, position = ?4, items_done = ?5, items_total = ?6, comment_count = ?7, attachment_count = ?8, archived_at = ?9, in_list_since = ?10, assigned_at = ?11, due = ?12, labels = ?13, assignee_person = ?14, assignee_agent = ?15 WHERE id = ?1", .{ x.id, x.listId, x.title, x.position, x.itemsDone, x.itemsTotal, x.comments, x.attachments, x.archivedAt, x.inListSince, x.assignedAt, x.due, x.labels } ++ assigned(x.assignee));
}

/// What a card keeps of who has it: the person, or the agent or script.
fn assigned(to: ?m.ActorRef) struct { ?Id, ?Id } {
    const a = to orelse return .{ null, null };
    return if (a.automated) .{ null, a.agentId } else .{ a.personId, null };
}

/// What an agent has on a board, or a person and all their agents. Archived cards too.
pub fn assignedCards(c: C, r: R, on: Id, a: m.ActorRef) E![]Id {
    const person, const by = assigned(a);
    return c.all(r, Id, "SELECT c.id FROM cards c LEFT JOIN agents g ON g.id = c.assignee_agent WHERE c.board_id = ?1 AND (c.assignee_person = ?2 OR g.person_id = ?2 OR c.assignee_agent = ?3) ORDER BY c.id", .{ on, person, by });
}

/// Cards of a board that have the same labels: how many, without those in the archive.
pub const Labeled = struct { labels: m.Raw, shown: i64 };

pub fn labels(c: C, r: R, on: Id) E![]Labeled {
    return c.all(r, Labeled, "SELECT c.labels, sum(CASE WHEN c.archived_at IS NULL AND l.archived_at IS NULL THEN 1 ELSE 0 END) FROM cards c JOIN lists l ON l.id = c.list_id WHERE c.board_id = ?1 AND c.labels IS NOT NULL GROUP BY c.labels", .{on});
}

/// Gives all cards of a board that have some labels others instead.
pub fn relabel(c: C, r: R, on: Id, was: m.Raw, now: ?m.Raw) E!void {
    _ = try c.run(r, "UPDATE cards SET labels = ?3 WHERE board_id = ?1 AND labels = ?2", .{ on, was, now });
}

pub fn description(c: C, r: R, of: Id) E![]const u8 {
    return c.one(r, "card", []const u8, "SELECT description FROM cards WHERE id = ?1", .{of});
}

pub fn setDescription(c: C, r: R, of: Id, text: []const u8) E!void {
    _ = try c.run(r, "UPDATE cards SET description = ?2 WHERE id = ?1", .{ of, text });
}

/// The lowest position above another in a list, or "".
pub fn positionAfter(c: C, r: R, in: Id, position: []const u8, except: Id) E![]const u8 {
    return (try c.maybe(r, []const u8, "SELECT coalesce(min(position), '') FROM cards WHERE list_id = ?1 AND position > ?2 AND id <> ?3 AND archived_at IS NULL", .{ in, position, except })).?;
}

pub fn lastPosition(c: C, r: R, in: Id, except: Id) E![]const u8 {
    return (try c.maybe(r, []const u8, "SELECT coalesce(max(position), '') FROM cards WHERE list_id = ?1 AND id <> ?2 AND archived_at IS NULL", .{ in, except })).?;
}

pub fn descriptions(c: C, r: R, in: Id) E![]m.Description {
    return c.all(r, m.Description, "SELECT id, description FROM cards WHERE list_id = ?1 AND archived_at IS NULL AND description <> ''", .{in});
}

/// How a query of search is written for a database. Which cards there are comes before reading their texts, so
/// that what others have doesn't slow it down: SQLite takes the tables in this order.
const scanning = struct {
    const cards_seen = " WHERE p.person_id = ?1 AND (?2{0s} IS NULL OR c.board_id {1s}) AND b.archived_at IS NULL AND (c.archived_at IS NOT NULL OR l.archived_at IS NOT NULL) = ?4";

    fn sqlite(comptime start: []const u8, comptime end: []const u8) [:0]const u8 {
        const code = "lower(b.code || '-' || c.number)";
        return start ++ " FROM board_people p CROSS JOIN boards b ON b.id = p.board_id CROSS JOIN lists l ON l.board_id = b.id CROSS JOIN cards c ON c.list_id = l.id" ++ std.fmt.comptimePrint(cards_seen, .{ "", "IN (SELECT value FROM json_each(?2))" }) ++
            " AND NOT EXISTS (SELECT 1 FROM json_each(?3) w WHERE NOT has(c.title, w.value) AND NOT has(c.description, w.value) AND " ++ code ++ " <> w.value" ++
            " AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND has(m.text, w.value))" ++
            " AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND has(i.text, w.value)))" ++ end;
    }

    fn postgres(comptime start: []const u8, comptime end: []const u8) [:0]const u8 {
        return db.post("WITH n AS MATERIALIZED (SELECT c.id, lower(b.code || '-' || c.number) AS code, l.done, b.due_soon FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people p ON p.board_id = c.board_id" ++ std.fmt.comptimePrint(cards_seen, .{ "::jsonb", "= ANY(ARRAY(SELECT jsonb_array_elements_text(?2::jsonb)::uuid))" }) ++ ") " ++
            start ++ " FROM n JOIN cards c ON c.id = n.id WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(?3::jsonb) AS w(value) WHERE NOT " ++ has("c.title") ++ " AND NOT " ++ has("c.description") ++ " AND n.code <> w.value" ++
            " AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND " ++ has("m.text") ++ ")" ++
            " AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND " ++ has("i.text") ++ "))" ++ end);
    }

    /// Making only A to Z small is 3 times faster, and enough for a text that has nothing else.
    fn has(comptime text: []const u8) []const u8 {
        return "(strpos(lower(" ++ text ++ " COLLATE \"C\"), w.value) > 0 OR (octet_length(" ++ text ++ ") <> length(" ++ text ++ ") AND strpos(lower(" ++ text ++ "), w.value) > 0))";
    }
};

/// The cards that search found, as somebody sees them, in no order.
pub fn foundCards(c: C, r: R, person: Id, ids: []const u8, archive: bool) E![]m.FoundCard {
    const Row = struct {
        id: Id,
        code: []const u8,
        boardId: Id,
        listId: Id,
        title: []const u8,
        position: []const u8,
        hasDescription: bool,
        itemsDone: i64,
        itemsTotal: i64,
        comments: i64,
        attachments: i64,
        assignee: ?m.ActorRef,
        createdAt: m.Time,
        inListSince: m.Time,
        assignedAt: ?m.Time,
        archivedAt: ?m.Time,
        due: ?[]const u8,
        labels: ?m.Raw,
        listName: []const u8,
        boardName: []const u8,
        listColor: []const u8,
    };
    const from = "SELECT " ++ card_columns ++ ", l.name, b.name, l.color FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people p ON p.board_id = c.board_id" ++ card_assignee ++
        "WHERE p.person_id = ?1 AND b.archived_at IS NULL AND (c.archived_at IS NOT NULL OR l.archived_at IS NOT NULL) = ?3 AND c.id ";
    const rows = try c.all(r, Row, comptime .{
        .sqlite = from ++ "IN (SELECT value FROM json_each(?2))",
        .postgres = db.post(from ++ "= ANY(ARRAY(SELECT jsonb_array_elements_text($2::jsonb)::uuid))"),
    }, .{ person, ids, archive });
    const out = try r.a.alloc(m.FoundCard, rows.len);
    for (rows, out) |x, *o| {
        o.found = null;
        inline for (comptime std.meta.fieldNames(Row)) |name| @field(o, name) = @field(x, name);
    }
    return out;
}

/// A card with all the words, and what a filter asks about. named says that its title has them all, or its code.
pub const Scanned = struct { id: Id, named: bool, board: Id, done: bool, dueSoon: i64, labels: ?m.Raw, assignee: ?Id, due: ?[]const u8 };

/// The best first. on has the boards to look on, and words what to find, both as JSON.
pub fn scanCards(c: C, r: R, q: Query, on: ?[]const u8, words: []const u8) E![]Scanned {
    const filtered = ", c.labels, coalesce(c.assignee_agent, c.assignee_person), c.due";
    return c.all(r, Scanned, comptime .{
        .sqlite = scanning.sqlite("SELECT c.id, NOT EXISTS (SELECT 1 FROM json_each(?3) w WHERE NOT has(c.title, w.value) AND lower(b.code || '-' || c.number) <> w.value) AS named, c.board_id, l.done, b.due_soon" ++ filtered, " ORDER BY c.board_id IS NOT ?5, named DESC, c.created_at DESC, c.id"),
        .postgres = scanning.postgres("SELECT c.id, NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(?3::jsonb) AS w(value) WHERE strpos(lower(c.title), w.value) = 0 AND n.code <> w.value) AS named, c.board_id, n.done, n.due_soon" ++ filtered, " ORDER BY c.board_id IS DISTINCT FROM ?5::uuid, named DESC, c.created_at DESC, c.id"),
    }, .{ q.person, on, words, q.archived, q.first });
}

pub fn scanCount(c: C, r: R, q: Query, on: ?[]const u8, words: []const u8) E!i64 {
    return c.one(r, "card", i64, comptime .{
        .sqlite = scanning.sqlite("SELECT count(*)", ""),
        .postgres = scanning.postgres("SELECT count(*)", ""),
    }, .{ q.person, on, words, q.archived });
}

/// The labels of all boards that a person sees.
pub fn labelsOfAll(c: C, r: R, person: Id, first: ?Id) E![]m.Raw {
    const Row = struct { labels: m.Raw };
    const rows = try c.all(r, Row, "SELECT b.labels FROM board_people p JOIN boards b ON b.id = p.board_id WHERE p.person_id = ?1 AND b.archived_at IS NULL ORDER BY b.id = ?2 DESC, p.place = 0, p.place, b.created_at", .{ person, first orelse std.mem.zeroes(Id) });
    const out = try r.a.alloc(m.Raw, rows.len);
    for (rows, out) |x, *o| o.* = x.labels;
    return out;
}

/// Everyone who has a card on the boards that a person sees.
pub fn assignees(c: C, r: R, person: Id) E![]m.ActorRef {
    return c.all(r, m.ActorRef, "SELECT DISTINCT " ++ assignee_columns ++ " FROM board_people p JOIN boards b ON b.id = p.board_id JOIN cards c ON c.board_id = b.id" ++ card_assignee ++
        "WHERE p.person_id = ?1 AND b.archived_at IS NULL AND (c.assignee_person IS NOT NULL OR c.assignee_agent IS NOT NULL)", .{person});
}

/// The texts of a card with a word that its title doesn't have: some of each, from a bit before the word.
/// at is the character where the word starts, or 0 when there is none.
pub const TextsOf = struct {
    id: Id,
    title: []const u8,
    description: []const u8,
    description_at: i64,
    item: []const u8,
    item_at: i64,
    comment: []const u8,
    comment_at: i64,
    author: ?m.ActorRef,

    /// How many characters come before the word, and how many there are in all.
    pub const before = 200;
    pub const most = 600;
};

pub fn scanTexts(c: C, r: R, cards_json: []const u8, words: []const u8) E![]TextsOf {
    const Sql = struct {
        fn write(comptime in: []const u8, comptime fold: []const u8, comptime each: []const u8, comptime ids: []const u8) [:0]const u8 {
            const at = struct {
                fn at(comptime text: []const u8) []const u8 {
                    return "(SELECT min(" ++ in ++ "(" ++ fold ++ "(" ++ text ++ "), w.value)) FROM " ++ each ++ " WHERE " ++ in ++ "(" ++ fold ++ "(" ++ text ++ "), w.value) > 0 AND " ++ in ++ "(" ++ fold ++ "(c.title), w.value) = 0)";
                }
                fn part(comptime text: []const u8) []const u8 {
                    return std.fmt.comptimePrint("coalesce(substr({s}, CASE WHEN {s} > {d} THEN {s} - {d} ELSE 1 END, {d}), ''), coalesce({s}, 0)", .{ text, at(text), TextsOf.before, at(text), TextsOf.before, TextsOf.most, at(text) });
                }
            };
            return "SELECT c.id, c.title, " ++ at.part("c.description") ++ ", " ++ at.part("i.text") ++ ", " ++ at.part("m.text") ++ ", " ++ author_columns ++
                " FROM cards c LEFT JOIN checklist_items i ON i.id = (SELECT x.id FROM checklist_items x JOIN checklists k ON k.id = x.checklist_id WHERE x.card_id = c.id AND " ++ at.at("x.text") ++ " > 0 ORDER BY k.position, k.id, x.position, x.id LIMIT 1)" ++
                " LEFT JOIN comments m ON m.id = (SELECT x.id FROM comments x WHERE x.card_id = c.id AND " ++ at.at("x.text") ++ " > 0 ORDER BY x.created_at DESC, x.id DESC LIMIT 1)" ++
                " LEFT JOIN people p ON p.id = m.author_person WHERE c.id " ++ ids;
        }
    };
    return c.all(r, TextsOf, comptime .{
        .sqlite = Sql.write("instr", "fold", "json_each(?2) w", "IN (SELECT value FROM json_each(?1))"),
        .postgres = db.post(Sql.write("strpos", "lower", "jsonb_array_elements_text($2::jsonb) AS w(value)", "= ANY(ARRAY(SELECT jsonb_array_elements_text($1::jsonb)::uuid))")),
    }, .{ cards_json, words });
}

/// What a person, or an agent or script, has on the boards that somebody sees, with the last comment. In a
/// list for cards that are done, only when it is asked for. A person also has the cards with a due date
/// that nobody has.
pub fn assignedTo(c: C, r: R, viewer: Id, a: m.ActorRef, in: ?Id, limit: i64) E![]m.AssignedCard {
    const Row = struct {
        id: Id,
        code: []const u8,
        boardId: Id,
        listId: Id,
        title: []const u8,
        position: []const u8,
        hasDescription: bool,
        itemsDone: i64,
        itemsTotal: i64,
        comments: i64,
        attachments: i64,
        assignee: ?m.ActorRef,
        createdAt: m.Time,
        inListSince: m.Time,
        assignedAt: ?m.Time,
        archivedAt: ?m.Time,
        due: ?[]const u8,
        labels: ?m.Raw,
        listName: []const u8,
        listColor: []const u8,
        boardName: []const u8,
        comment: ?Id,
        author: ?m.ActorRef,
        text: ?[]const u8,
        said: ?m.Time,
        edited: ?m.Time,
    };
    const from = "SELECT " ++ card_columns ++ ", l.name, l.color, b.name, m.id, " ++ author_columns ++
        \\, substr(m.text, 1, 2001), m.created_at, m.edited_at
        \\FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people s ON s.board_id = c.board_id
    ++ card_assignee ++
        \\LEFT JOIN comments m ON m.id = (SELECT x.id FROM comments x WHERE x.card_id = c.id ORDER BY x.created_at DESC, x.id DESC LIMIT 1)
        \\LEFT JOIN people p ON p.id = m.author_person
        \\WHERE s.person_id = ?1 AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL AND c.id
    ++ " ";
    const ids =
        \\(SELECT id FROM cards WHERE assignee_person = ?2 AND archived_at IS NULL
        \\ UNION ALL SELECT id FROM cards WHERE assignee_agent = ?3 AND archived_at IS NULL
        \\ UNION ALL SELECT x.id FROM board_people o JOIN cards x ON x.board_id = o.board_id JOIN lists y ON y.id = x.list_id
        \\  WHERE o.person_id = ?2 AND x.due IS NOT NULL AND x.assignee_person IS NULL AND x.assignee_agent IS NULL AND x.archived_at IS NULL AND NOT y.done)
    ;
    const end = " DESC, c.id DESC LIMIT ?5";
    const person, const by = assigned(a);
    const rows = try c.all(r, Row, comptime .{
        // Nothing is the greatest of all for SQLite.
        .sqlite = from ++ "IN " ++ ids ++ " AND ((?4 IS NULL AND NOT l.done) OR c.list_id = ?4) ORDER BY max(coalesce(c.assigned_at, c.created_at), coalesce(m.created_at, c.assigned_at, c.created_at))" ++ end,
        // Without statistics, it would go through all of them again for each card.
        .postgres = db.post(from ++ "= ANY(ARRAY" ++ ids ++ ") AND ((CAST(?4 AS uuid) IS NULL AND NOT l.done) OR c.list_id = ?4) ORDER BY greatest(coalesce(c.assigned_at, c.created_at), m.created_at)" ++ end),
    }, .{ viewer, person, by, in, limit });
    const out = try r.a.alloc(m.AssignedCard, rows.len);
    for (rows, out) |x, *o| {
        inline for (comptime std.meta.fieldNames(m.AssignedCard)) |name| {
            if (@hasField(Row, name)) @field(o, name) = @field(x, name);
        }
        o.lastComment = if (x.comment) |id| .{ .id = id, .cardId = x.id, .author = x.author.?, .text = x.text.?, .createdAt = x.said.?, .editedAt = x.edited } else null;
    }
    return out;
}

/// How many of them are in the lists for cards that are done.
pub fn assignedDone(c: C, r: R, viewer: Id, a: m.ActorRef) E![]m.DoneCards {
    const person, const by = assigned(a);
    return c.all(r, m.DoneCards,
        \\SELECT b.id, b.name, l.id, l.name, l.color, count(*)
        \\FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people s ON s.board_id = c.board_id
        \\WHERE s.person_id = ?1 AND (c.assignee_person = ?2 OR c.assignee_agent = ?3)
        \\  AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL AND l.done
        \\GROUP BY b.id, l.id ORDER BY b.created_at, b.id, l.position, l.id
    , .{ viewer, person, by });
}

// What is on a card

pub fn checklists(c: C, r: R, on: Id) E![]m.Checklist {
    return c.all(r, m.Checklist, "SELECT id, card_id, name, position FROM checklists WHERE card_id = ?1 ORDER BY position, id", .{on});
}

pub fn checklist(c: C, r: R, person: Id, id: Id) E!m.Checklist {
    return c.one(r, "checklist", m.Checklist, "SELECT k.id, k.card_id, k.name, k.position FROM checklists k JOIN cards c ON c.id = k.card_id JOIN board_people m ON m.board_id = c.board_id WHERE m.person_id = ?1 AND k.id = ?2", .{ person, id });
}

pub fn insertChecklist(c: C, r: R, k: m.Checklist) E!void {
    return c.insert(r, "checklist", "INSERT INTO checklists (id, card_id, name, position) VALUES (?1, ?2, ?3, ?4)", .{ k.id, k.cardId, k.name, k.position });
}

pub fn updateChecklist(c: C, r: R, k: m.Checklist) E!void {
    _ = try c.run(r, "UPDATE checklists SET name = ?2 WHERE id = ?1", .{ k.id, k.name });
}

pub fn deleteChecklist(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM checklists WHERE id = ?1", .{id});
}

pub fn items(c: C, r: R, on: Id) E![]m.Item {
    return c.all(r, m.Item, "SELECT id, checklist_id, card_id, text, done, position FROM checklist_items WHERE card_id = ?1 ORDER BY position, id", .{on});
}

pub fn item(c: C, r: R, person: Id, id: Id) E!m.Item {
    return c.one(r, "checklist item", m.Item, "SELECT i.id, i.checklist_id, i.card_id, i.text, i.done, i.position FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN board_people m ON m.board_id = c.board_id WHERE m.person_id = ?1 AND i.id = ?2", .{ person, id });
}

pub fn insertItem(c: C, r: R, i: m.Item) E!void {
    return c.insert(r, "checklist item", "INSERT INTO checklist_items (id, checklist_id, card_id, text, done, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6)", .{ i.id, i.checklistId, i.cardId, i.text, i.done, i.position });
}

pub fn updateItem(c: C, r: R, i: m.Item) E!void {
    _ = try c.run(r, "UPDATE checklist_items SET text = ?2, done = ?3 WHERE id = ?1", .{ i.id, i.text, i.done });
}

pub fn deleteItem(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM checklist_items WHERE id = ?1", .{id});
}

pub fn links(c: C, r: R, on: Id) E![]m.Link {
    return c.all(r, m.Link, "SELECT id, card_id, url, name, created_at FROM links WHERE card_id = ?1 ORDER BY created_at DESC, id DESC", .{on});
}

pub fn link(c: C, r: R, person: Id, id: Id) E!m.Link {
    return c.one(r, "link", m.Link, "SELECT l.id, l.card_id, l.url, l.name, l.created_at FROM links l JOIN cards c ON c.id = l.card_id JOIN board_people m ON m.board_id = c.board_id WHERE m.person_id = ?1 AND l.id = ?2", .{ person, id });
}

pub fn insertLink(c: C, r: R, l: m.Link) E!void {
    return c.insert(r, "link", "INSERT INTO links (id, card_id, url, name, created_at) VALUES (?1, ?2, ?3, ?4, ?5)", .{ l.id, l.cardId, l.url, l.name, l.createdAt });
}

pub fn deleteLink(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM links WHERE id = ?1", .{id});
}

// A person has the name they have now, and an agent or script the one it had.
const author_columns = "CASE WHEN m.author_automated OR p.id IS NULL THEN m.author_name ELSE p.name END, m.author_automated, m.author_person, " ++
    "CASE WHEN m.author_automated THEN p.name END, m.author_agent, CASE WHEN m.author_automated OR p.id IS NULL THEN m.author_color ELSE p.color END, m.author_icon, " ++
    "CASE WHEN NOT m.author_automated THEN p.picture END";
const comment_columns = "m.id, m.card_id, " ++ author_columns ++ ", m.text, m.created_at, m.edited_at FROM comments m LEFT JOIN people p ON p.id = m.author_person";

pub fn comments(c: C, r: R, on: Id) E![]m.Comment {
    return c.all(r, m.Comment, "SELECT " ++ comment_columns ++ " WHERE m.card_id = ?1 ORDER BY m.created_at, m.id", .{on});
}

/// How many bytes the descriptions or comments of a list have.
pub fn textSize(c: C, r: R, in: Id, what: enum { descriptions, comments }) E!i64 {
    return switch (what) {
        .descriptions => c.one(r, "list", i64, .{
            .sqlite = "SELECT coalesce(sum(length(CAST(description AS BLOB))), 0) FROM cards WHERE list_id = ?1 AND archived_at IS NULL",
            .postgres = "SELECT coalesce(sum(octet_length(description)), 0)::bigint FROM cards WHERE list_id = $1 AND archived_at IS NULL",
        }, .{in}),
        .comments => c.one(r, "list", i64, .{
            .sqlite = "SELECT coalesce(sum(length(CAST(m.text AS BLOB))), 0) FROM comments m JOIN cards c ON c.id = m.card_id WHERE c.list_id = ?1 AND c.archived_at IS NULL",
            .postgres = "SELECT coalesce(sum(octet_length(m.text)), 0)::bigint FROM comments m JOIN cards c ON c.id = m.card_id WHERE c.list_id = $1 AND c.archived_at IS NULL",
        }, .{in}),
    };
}

pub fn listComments(c: C, r: R, in: Id) E![]m.Comment {
    return c.all(r, m.Comment, "SELECT " ++ comment_columns ++ " JOIN cards c ON c.id = m.card_id WHERE c.list_id = ?1 AND c.archived_at IS NULL ORDER BY m.created_at, m.id", .{in});
}

pub fn comment(c: C, r: R, person: Id, id: Id) E!m.Comment {
    return c.one(r, "comment", m.Comment, "SELECT " ++ comment_columns ++ " JOIN cards c ON c.id = m.card_id JOIN board_people b ON b.board_id = c.board_id WHERE b.person_id = ?1 AND m.id = ?2", .{ person, id });
}

pub fn insertComment(c: C, r: R, x: m.Comment) E!void {
    const by = x.author;
    return c.insert(r, "comment", "INSERT INTO comments (id, card_id, author_name, author_automated, author_person, author_agent, author_color, author_icon, text, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)", .{ x.id, x.cardId, by.name, by.automated, by.personId, by.agentId, @as([]const u8, by.color orelse ""), @as([]const u8, by.icon orelse ""), x.text, x.createdAt });
}

pub fn updateComment(c: C, r: R, x: m.Comment) E!void {
    _ = try c.run(r, "UPDATE comments SET text = ?2, edited_at = ?3 WHERE id = ?1", .{ x.id, x.text, x.editedAt });
}

pub fn deleteComment(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM comments WHERE id = ?1", .{id});
}

/// How many entries come at a time.
pub const history_page = 50;

pub fn history(c: C, r: R, of: Id, before: ?Id) E![]m.HistoryEntry {
    const columns = "SELECT h.id, h.card_id, CASE WHEN h.actor_automated OR p.id IS NULL THEN h.actor_name ELSE p.name END, h.actor_automated, h.actor_person, " ++
        "CASE WHEN h.actor_automated THEN p.name END, NULL, CASE WHEN NOT h.actor_automated THEN p.color END, NULL, CASE WHEN NOT h.actor_automated THEN p.picture END, " ++
        "h.text, h.at, CASE WHEN h.previous_description IS NOT NULL THEN true END FROM card_history h LEFT JOIN people p ON p.id = h.actor_person ";
    return c.all(r, m.HistoryEntry, .{
        .sqlite = columns ++ "WHERE h.card_id = ?1 AND (?2 IS NULL OR h.id < ?2) ORDER BY h.id DESC LIMIT 50",
        .postgres = columns ++ "WHERE h.card_id = $1 AND ($2::uuid IS NULL OR h.id < $2) ORDER BY h.id DESC LIMIT 50",
    }, .{ of, before });
}

pub fn insertHistory(c: C, r: R, h: m.HistoryEntry, previous: ?[]const u8) E!void {
    _ = try c.run(r, "INSERT INTO card_history (id, card_id, actor_name, actor_automated, actor_person, text, at, previous_description) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ h.id, h.cardId, h.actor.name, h.actor.automated, h.actor.personId, h.text, h.at, previous });
}

pub fn previousDescription(c: C, r: R, person: Id, entry: Id) E!m.Description {
    return c.one(r, "earlier description", m.Description,
        \\SELECT h.card_id, h.previous_description
        \\FROM card_history h JOIN cards c ON c.id = h.card_id JOIN board_people m ON m.board_id = c.board_id
        \\WHERE m.person_id = ?1 AND h.id = ?2 AND h.previous_description IS NOT NULL
    , .{ person, entry });
}

/// The latest things in the archive that a person can bring back, of all kinds or one.
pub fn archived(c: C, r: R, person: Id, kind: []const u8, before: m.Time, limit: i64) E![]m.Archived {
    const start =
        \\SELECT kind, id, code, name, board_id, board_name, list_name, count, earlier, earlier_names, archived_at FROM (
        \\    SELECT 'card' AS kind, c.id, b.code || '-' || c.number AS code, c.title AS name, b.id AS board_id, b.name AS board_name, l.name AS list_name,
        \\        0 AS count, 0 AS earlier, NULL AS earlier_names, c.archived_at
        \\    FROM cards c JOIN boards b ON b.id = c.board_id JOIN lists l ON l.id = c.list_id JOIN board_people p ON p.board_id = b.id
        \\    WHERE p.person_id = ?1 AND p.role <> 'read' AND c.archived_at IS NOT NULL
        \\    UNION ALL
        \\    SELECT 'list', l.id, '', l.name, b.id, b.name, '',
        \\        (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL),
        \\        (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL),
        \\        (SELECT
    ;
    const end =
        \\ FROM (SELECT c.title, c.archived_at, c.id FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL ORDER BY c.archived_at DESC, c.id LIMIT 3) n), l.archived_at
        \\    FROM lists l JOIN boards b ON b.id = l.board_id JOIN board_people p ON p.board_id = b.id
        \\    WHERE p.person_id = ?1 AND p.role <> 'read' AND l.archived_at IS NOT NULL
        \\    UNION ALL
        \\    SELECT 'board', b.id, b.code, b.name, b.id, b.name, '',
        \\        (SELECT count(*) FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL), 0, NULL, b.archived_at
        \\    FROM boards b JOIN board_people p ON p.board_id = b.id
        \\    WHERE p.person_id = ?1 AND p.role = 'admin' AND b.archived_at IS NOT NULL
        \\) a WHERE (?2 = '' OR kind = ?2) AND archived_at < ?3 ORDER BY archived_at DESC LIMIT ?4
    ;
    return c.all(r, m.Archived, comptime .{
        .sqlite = start ++ " CASE WHEN count(*) > 0 THEN json_group_array(n.title) END" ++ end,
        .postgres = db.post(start ++ " json_agg(n.title ORDER BY n.archived_at DESC, n.id)" ++ end),
    }, .{ person, kind, before, limit });
}

const kept_columns = "a.id, a.card_id, a.name, a.size, a.type, a.has_preview, a.created_at, a.file_key FROM attachments a";
const Kept = @import("attachments.zig").Kept;

pub fn attachment(c: C, r: R, person: Id, id: Id) E!Kept {
    return c.one(r, "attachment", Kept, "SELECT " ++ kept_columns ++ " JOIN cards c ON c.id = a.card_id JOIN board_people m ON m.board_id = c.board_id WHERE a.id = ?1 AND m.person_id = ?2", .{ id, person });
}

pub fn insertAttachment(c: C, r: R, a: m.Attachment, key: []const u8) E!void {
    try c.insert(r, "attachment", "INSERT INTO attachments (id, card_id, name, size, type, has_preview, file_key, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ a.id, a.cardId, a.name, a.size, a.type, a.hasPreview, key, a.createdAt });
}

pub fn deleteAttachment(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM attachments WHERE id = ?1", .{id});
}

/// Attachments whose card was deleted, and whose key starts like this.
pub fn lostAttachments(c: C, r: R, start: []const u8) E![]Kept {
    const all = "SELECT " ++ kept_columns ++ " WHERE NOT EXISTS (SELECT 1 FROM cards c WHERE c.id = a.card_id) AND ";
    return c.all(r, Kept, comptime .{
        // This way it uses the index.
        .sqlite = all ++ "a.file_key >= ?1 AND a.file_key < ?1 || char(1114111)",
        .postgres = db.post(all ++ "starts_with(a.file_key, ?1)"),
    }, .{start});
}

/// Adds up the files on all cards of a team, with some bytes more for each file and each preview.
pub fn filesSize(c: C, r: R, owner: Id, file: i64, preview: i64) E!i64 {
    return (try c.maybe(r, i64, "SELECT CAST(coalesce(sum(a.size + CAST(?2 AS bigint) + CASE WHEN a.has_preview THEN CAST(?3 AS bigint) ELSE 0 END), 0) AS bigint) FROM attachments a JOIN cards c ON c.id = a.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1", .{ owner, file, preview })).?;
}

pub fn usesFile(c: C, r: R, key: []const u8) E!bool {
    return (try c.maybe(r, struct { is: bool }, "SELECT EXISTS (SELECT 1 FROM attachments WHERE file_key = ?1)", .{key})).?.is;
}

/// Never the same in two databases, unless one is a backup of the other.
pub fn installId(c: C, r: R) E!Id {
    return (try c.one(r, "install", struct { id: Id }, "SELECT id FROM install", .{})).id;
}

/// Removes all but the newest 100 descriptions kept with the history of a card.
pub fn forgetDescriptions(c: C, r: R, of: Id) E!void {
    _ = try c.run(r,
        \\UPDATE card_history SET previous_description = NULL WHERE card_history.card_id = ?1 AND previous_description IS NOT NULL AND id <= (
        \\    SELECT h.id FROM card_history h WHERE h.card_id = ?1 AND h.previous_description IS NOT NULL ORDER BY h.id DESC LIMIT 1 OFFSET 100)
    , .{of});
}

pub fn attachments(c: C, r: R, on: Id) E![]m.Attachment {
    return c.all(r, m.Attachment, "SELECT id, card_id, name, size, type, has_preview, created_at FROM attachments WHERE card_id = ?1 ORDER BY created_at, id", .{on});
}

// The account

/// What holds for the whole install. It is there once somebody has set it up. With several teams there is
/// none, because the install is nobody's: each team has its own owner.
pub const Account = struct {
    owner: Id,
    /// unset, ask, or skip
    local_sign_in: []const u8,
    hidden_is_local: bool = false,

    /// Whether people on the local network pick who they are.
    pub fn skips(a: Account) bool {
        return std.mem.eql(u8, a.local_sign_in, "skip");
    }
};

pub fn account(c: C, r: R) E!?Account {
    return c.maybe(r, Account, "SELECT owner_id, local_sign_in, hidden_is_local FROM account", .{});
}

pub fn insertAccount(c: C, r: R, a: Account) E!void {
    return c.insert(r, "account", "INSERT INTO account (owner_id, local_sign_in, hidden_is_local, created_at) VALUES (?1, ?2, ?3, ?4)", .{ a.owner, a.local_sign_in, a.hidden_is_local, r.now() });
}

pub fn updateAccount(c: C, r: R, a: Account) E!void {
    _ = try c.run(r, "UPDATE account SET local_sign_in = ?1, hidden_is_local = ?2", .{ a.local_sign_in, a.hidden_is_local });
}

// People

/// Why a team can't use its boards for now.
pub const Pause = struct {
    /// What whoever runs the server wrote to the people on the team.
    message: ?[]const u8 = null,
    at: m.Time,
};

pub const Person = struct {
    ref: m.PersonRef,
    /// Of the install, or of their team when it has several.
    owner: Id,
    /// False until the owner has said what their name is.
    named: bool = true,
    email: []const u8 = "",
    password_hash: []const u8 = "",
    oidc_issuer: []const u8 = "",
    oidc_subject: []const u8 = "",
    /// Goes up to end all their sessions.
    round: i64 = 0,
    /// Only while they have a link to come in with.
    invite_until: ?m.Time = null,
    created_at: m.Time,
    last_active_at: ?m.Time = null,
    /// Without a message about what changed while they were away.
    quiet: bool = false,
    /// Nobody for the owner, and for those from before it was kept.
    invited_by: ?Id = null,
    /// Where Boardie sent that link, if it did.
    invite_email: []const u8 = "",

    /// Without a way to sign in, they only get in on the local network, by picking who they are.
    pub fn canSignIn(p: Person) bool {
        return p.password_hash.len > 0 or p.oidc_subject.len > 0;
    }
    /// They have a link, and never came in yet.
    pub fn invited(p: Person) bool {
        return p.invite_until != null and p.last_active_at == null;
    }
    /// Whether somebody invited them.
    pub fn by(p: Person, id: Id) bool {
        return p.invited_by != null and std.mem.eql(u8, p.invited_by.?, id);
    }
    pub fn owns(p: Person) bool {
        return std.mem.eql(u8, p.ref.id, p.owner);
    }
};

const person_columns = "p.id, p.name, p.color, p.picture, p.owner_id, p.named, p.email, p.password_hash, p.oidc_issuer, p.oidc_subject, p.round, p.invite_until, p.created_at, p.last_active_at, p.quiet, p.invited_by, p.invite_email";
const one_person = "SELECT " ++ person_columns ++ " FROM people p WHERE p.removed_at IS NULL AND ";

/// Whether anybody belongs to another owner than the account's.
pub fn hasTeams(c: C, r: R) E!bool {
    return (try c.maybe(r, bool, "SELECT EXISTS (SELECT 1 FROM people WHERE owner_id NOT IN (SELECT a.owner_id FROM account a))", .{})).?;
}

/// Everyone of one owner who wasn't removed, in the order they came.
pub fn people(c: C, r: R, owner: Id) E![]Person {
    return c.all(r, Person, "SELECT " ++ person_columns ++ " FROM people p WHERE p.owner_id = ?1 AND p.removed_at IS NULL ORDER BY p.created_at, p.id", .{owner});
}

/// Finds anybody, so it is for an ID that is known to be right, such as from a session. An ID that somebody
/// sent goes to personOf, which only finds the people of this owner.
pub fn findPerson(c: C, r: R, id: Id) E!?Person {
    return c.maybe(r, Person, one_person ++ "p.id = ?1", .{id});
}

/// As with findPerson, the ID has to be known to be right.
pub fn thePerson(c: C, r: R, id: Id) E!Person {
    return try findPerson(c, r, id) orelse r.fail(404, no_person, .{});
}

const no_person = "That person doesn’t exist.";

pub fn personOf(c: C, r: R, owner: Id, id: Id) E!Person {
    return try c.maybe(r, Person, one_person ++ "p.id = ?1 AND p.owner_id = ?2", .{ id, owner }) orelse r.fail(404, no_person, .{});
}

pub fn personByEmail(c: C, r: R, email: []const u8) E!?Person {
    return c.maybe(r, Person, one_person ++ "lower(p.email) = lower(?1) AND p.email <> ''", .{email});
}

pub fn personByOidc(c: C, r: R, issuer: []const u8, subject: []const u8) E!?Person {
    return c.maybe(r, Person, one_person ++ "p.oidc_issuer = ?1 AND p.oidc_subject = ?2 AND p.oidc_subject <> ''", .{ issuer, subject });
}

pub fn personByInvite(c: C, r: R, hash: []const u8) E!?Person {
    return c.maybe(r, Person, one_person ++ "p.invite_hash = ?1", .{Blob{ .bytes = hash }});
}

pub fn insertPerson(c: C, r: R, p: Person, invite: ?[]const u8) E!void {
    return c.insert(r, "person", "INSERT INTO people (id, owner_id, name, named, color, email, password_hash, oidc_issuer, oidc_subject, invite_hash, invite_until, created_at, invited_by, invite_email) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)", .{
        p.ref.id, p.owner, p.ref.name, p.named, p.ref.color, p.email, p.password_hash, p.oidc_issuer, p.oidc_subject, if (invite) |h| Blob{ .bytes = h } else @as(?Blob, null), p.invite_until, p.created_at, p.invited_by, p.invite_email,
    });
}

/// Leaves the invite and the round alone.
pub fn updatePerson(c: C, r: R, p: Person) E!void {
    return c.insert(r, "person", "UPDATE people SET name = ?2, named = ?3, color = ?4, picture = ?5, email = ?6, password_hash = ?7, oidc_issuer = ?8, oidc_subject = ?9, quiet = ?10 WHERE id = ?1", .{
        p.ref.id, p.ref.name, p.named, p.ref.color, @as([]const u8, p.ref.picture orelse ""), p.email, p.password_hash, p.oidc_issuer, p.oidc_subject, p.quiet,
    });
}

/// email is where the link is sent, or empty.
pub fn setInvite(c: C, r: R, id: Id, hash: ?[]const u8, until: ?m.Time, email: []const u8) E!void {
    _ = try c.run(r, "UPDATE people SET invite_hash = ?2, invite_until = ?3, invite_email = ?4 WHERE id = ?1", .{ id, if (hash) |h| Blob{ .bytes = h } else @as(?Blob, null), until, email });
}

/// For a link that wasn't sent after all.
pub fn forgetInviteEmail(c: C, r: R, id: Id, hash: []const u8) E!void {
    _ = try c.run(r, "UPDATE people SET invite_email = '' WHERE id = ?1 AND invite_hash = ?2", .{ id, Blob{ .bytes = hash } });
}

/// Removes the owner of a team that nobody came into yet, so there is nothing else to delete. It doesn't exist
/// for everybody else.
pub fn deleteInvited(c: C, r: R, id: Id) E!void {
    if (try c.run(r, "DELETE FROM people WHERE id = ?1 AND owner_id = ?1 AND last_active_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_hash IS NOT NULL", .{id}) == 0) return r.fail(404, "That invite doesn’t exist.", .{});
}

/// Does that for all whose link ran out before then, and forgets where the other ones were sent.
pub fn forgetInvites(c: C, r: R, before: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM people WHERE id = owner_id AND last_active_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_until < ?1", .{before});
    _ = try c.run(r, "UPDATE people SET invite_email = '' WHERE invite_email <> '' AND invite_until < ?1", .{before});
}

/// A version of the terms that somebody agreed to.
pub const Agreed = struct { version: []const u8, at: m.Time };

/// Keeps the first time somebody agreed to a version.
pub fn acceptTerms(c: C, r: R, person: Id, a: Agreed) E!void {
    _ = try c.run(r, "INSERT INTO accepted_terms (person_id, version, at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING", .{ person, a.version, a.at });
}

pub fn hasAccepted(c: C, r: R, person: Id, version: []const u8) E!bool {
    return (try c.maybe(r, bool, "SELECT EXISTS (SELECT 1 FROM accepted_terms WHERE person_id = ?1 AND version = ?2)", .{ person, version })).?;
}

/// What one person agreed to, the oldest first.
pub fn termsOf(c: C, r: R, person: Id) E![]Agreed {
    return c.all(r, Agreed, "SELECT version, at FROM accepted_terms WHERE person_id = ?1 ORDER BY at", .{person});
}

pub fn touchPerson(c: C, r: R, id: Id, now: m.Time) E!void {
    _ = try c.run(r, "UPDATE people SET last_active_at = ?2 WHERE id = ?1", .{ id, now });
}

/// Signs out every browser of a person, and forgets how each became them.
pub fn endSessions(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM browsers WHERE person_id = ?1", .{id});
    _ = try c.run(r, "UPDATE people SET round = round + 1 WHERE id = ?1", .{id});
}

pub fn pauseTeam(c: C, r: R, owner: Id, p: Pause) E!void {
    _ = try c.run(r, "INSERT INTO paused_teams (owner_id, message, paused_at) VALUES (?1, ?2, ?3) ON CONFLICT (owner_id) DO UPDATE SET message = excluded.message, paused_at = excluded.paused_at", .{ owner, @as([]const u8, p.message orelse ""), p.at });
}

pub fn resumeTeam(c: C, r: R, owner: Id) E!void {
    _ = try c.run(r, "DELETE FROM paused_teams WHERE owner_id = ?1", .{owner});
}

pub fn teamPause(c: C, r: R, owner: Id) E!?Pause {
    return c.maybe(r, Pause, "SELECT nullif(message, ''), paused_at FROM paused_teams WHERE owner_id = ?1", .{owner});
}

/// Ends somebody's access, and that of their agents. The name next to what they did stays.
pub fn removePerson(c: C, r: R, id: Id, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM agents WHERE person_id = ?1", .{id});
    try deleteResetLinks(c, r, id);
    _ = try c.run(r, "DELETE FROM browsers WHERE person_id = ?1", .{id});
    _ = try c.run(r, "DELETE FROM accepted_terms WHERE person_id = ?1", .{id});
    try setPicture(c, r, id, null);
    _ = try c.run(r, "UPDATE people SET removed_at = ?2, round = round + 1, picture = '', email = '', password_hash = '', oidc_issuer = '', oidc_subject = '', last_active_at = NULL, invite_hash = NULL, invite_until = NULL, invite_email = '' WHERE id = ?1", .{ id, now });
}

pub fn renameRemoved(c: C, r: R, id: Id, name: []const u8) E!void {
    _ = try c.run(r, "UPDATE people SET name = ?2 WHERE id = ?1", .{ id, name });
}

/// Deletes a team with everything it has in the database, but for the attachments: their files have to go too.
/// The people are also those who were removed. Their pictures, links, and browsers go with them.
pub fn deleteTeam(c: C, r: R, owner: Id) E!void {
    inline for (.{
        "DELETE FROM boards WHERE owner_id = ?1",
        "DELETE FROM events WHERE owner_id = ?1",
        "DELETE FROM streams WHERE owner_id = ?1",
        "DELETE FROM agents WHERE person_id IN (SELECT p.id FROM people p WHERE p.owner_id = ?1)",
        "DELETE FROM people WHERE owner_id = ?1",
        "DELETE FROM paused_teams WHERE owner_id = ?1",
    }) |sql| _ = try c.run(r, sql, .{owner});
}

/// What one of an owner's people looks like.
pub fn picture(c: C, r: R, owner: Id, id: Id) E![]const u8 {
    return (try c.one(r, "picture", Blob, "SELECT data FROM pictures WHERE person_id = ?1 AND EXISTS (SELECT 1 FROM people p WHERE p.id = person_id AND p.owner_id = ?2)", .{ id, owner })).bytes;
}

pub fn setPicture(c: C, r: R, id: Id, data: ?[]const u8) E!void {
    _ = if (data) |b|
        try c.run(r, "INSERT INTO pictures (person_id, data) VALUES (?1, ?2) ON CONFLICT (person_id) DO UPDATE SET data = excluded.data", .{ id, Blob{ .bytes = b } })
    else
        try c.run(r, "DELETE FROM pictures WHERE person_id = ?1", .{id});
}

/// Also removes the ones that are too old.
pub fn addResetLink(c: C, r: R, of: Id, hash: []const u8, until: m.Time, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM reset_links WHERE until <= ?1", .{now});
    _ = try c.run(r, "INSERT INTO reset_links (hash, person_id, until) VALUES (?1, ?2, ?3)", .{ Blob{ .bytes = hash }, of, until });
}

/// Whose link it is, while it still works.
pub fn resetLink(c: C, r: R, hash: []const u8, now: m.Time) E!?Id {
    return c.maybe(r, Id, "SELECT person_id FROM reset_links WHERE hash = ?1 AND until > ?2", .{ Blob{ .bytes = hash }, now });
}

pub fn deleteResetLinks(c: C, r: R, of: Id) E!void {
    _ = try c.run(r, "DELETE FROM reset_links WHERE person_id = ?1", .{of});
}

/// What one browser is to one person who can't sign in.
pub const Browser = struct {
    /// For the owner, who answers what it asks.
    id: Id,
    key: []const u8,
    /// Such as Firefox on Windows.
    name: []const u8,
    person: Id,
    state: State,
    at: m.Time,

    /// Something else in the database counts as the first.
    pub const State = enum { refused, asking, trusted };
};

/// Those that changed since then, the oldest first.
pub fn browsers(c: C, r: R, since: m.Time) E![]Browser {
    return c.all(r, Browser, "SELECT id, browser, name, person_id, state, at FROM browsers WHERE at > ?1 ORDER BY at, id", .{since});
}

/// Replaces what is known about the same browser and person, and removes everything that is as old as old.
pub fn saveBrowser(c: C, r: R, b: Browser, old: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM browsers WHERE at <= ?1", .{old});
    _ = try c.run(r, "INSERT INTO browsers (id, browser, name, person_id, state, at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT (browser, person_id) DO UPDATE SET name = excluded.name, state = excluded.state, at = excluded.at", .{ b.id, b.key, b.name, b.person, @as([]const u8, @tagName(b.state)), b.at });
}

/// Saves a fresh value the first time.
pub fn secret(c: C, r: R, name: []const u8, fresh: []const u8) E![]const u8 {
    return (try c.maybe(r, Blob, "INSERT INTO secrets (name, value) VALUES (?1, ?2) ON CONFLICT (name) DO UPDATE SET name = excluded.name RETURNING value", .{ name, Blob{ .bytes = fresh } })).?.bytes;
}

pub fn session(c: C, r: R, token: []const u8) E!?Blob {
    return c.maybe(r, Blob, "SELECT data FROM sessions WHERE token = ?1 AND expires > ?2", .{ token, r.now() });
}

pub fn saveSession(c: C, r: R, token: []const u8, data: []const u8, expires: m.Time) E!void {
    _ = try c.run(r, "INSERT INTO sessions (token, data, expires) VALUES (?1, ?2, ?3) ON CONFLICT (token) DO UPDATE SET data = excluded.data, expires = excluded.expires", .{ token, Blob{ .bytes = data }, expires });
}

pub fn updateSession(c: C, r: R, token: []const u8, data: []const u8) E!void {
    _ = try c.run(r, "UPDATE sessions SET data = ?2 WHERE token = ?1", .{ token, Blob{ .bytes = data } });
}

pub fn deleteSession(c: C, r: R, token: []const u8) E!usize {
    return c.run(r, "DELETE FROM sessions WHERE token = ?1", .{token});
}

// Agents and scripts

const agent_columns = "a.id, a.name, a.color, a.icon, a.kind, a.key_ending, a.created_at, a.last_active_at, a.read_only, a.paused";
pub const Known = struct { whose: Person, agent: m.Agent };
const known = "SELECT " ++ person_columns ++ ", " ++ agent_columns ++ " FROM agents a JOIN people p ON p.id = a.person_id WHERE ";

pub fn agents(c: C, r: R, of: Id) E![]m.Agent {
    return c.all(r, m.Agent, "SELECT " ++ agent_columns ++ " FROM agents a WHERE a.person_id = ?1 ORDER BY a.created_at, a.id", .{of});
}

/// Those that were added in a browser that only picked the person's name.
pub fn pickedAgents(c: C, r: R, of: Id) E![]m.Agent {
    return c.all(r, m.Agent, "SELECT " ++ agent_columns ++ " FROM agents a WHERE a.person_id = ?1 AND a.picked ORDER BY a.created_at, a.id", .{of});
}

pub fn agent(c: C, r: R, id: Id) E!?Known {
    return c.maybe(r, Known, known ++ "a.id = ?1", .{id});
}

pub fn agentByKey(c: C, r: R, hash: []const u8) E!?Known {
    return c.maybe(r, Known, known ++ "a.key_hash = ?1", .{Blob{ .bytes = hash }});
}

pub fn insertAgent(c: C, r: R, of: Id, g: m.Agent, key_hash: ?[]const u8, picked: bool) E!void {
    return c.insert(r, "agent or script", "INSERT INTO agents (id, person_id, name, color, icon, kind, key_hash, key_ending, created_at, read_only, picked) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)", .{ g.id, of, g.name, g.color, @as([]const u8, g.icon orelse ""), g.kind, if (key_hash) |h| Blob{ .bytes = h } else @as(?Blob, null), @as([]const u8, g.keyEnding orelse ""), g.createdAt, g.readOnly, picked });
}

pub fn updateAgent(c: C, r: R, g: m.Agent) E!void {
    _ = try c.run(r, "UPDATE agents SET name = ?2, icon = ?3, read_only = ?4, paused = ?5 WHERE id = ?1", .{ g.id, g.name, @as([]const u8, g.icon orelse ""), g.readOnly, g.paused });
}

pub fn setCommentIcons(c: C, r: R, id: Id, icon: []const u8) E!void {
    _ = try c.run(r, "UPDATE comments SET author_icon = ?2 WHERE author_agent = ?1", .{ id, icon });
}

pub fn deleteAgent(c: C, r: R, of: Id, id: Id) E!usize {
    return c.run(r, "DELETE FROM agents WHERE person_id = ?1 AND id = ?2", .{ of, id });
}

pub fn touchAgent(c: C, r: R, id: Id, now: m.Time) E!void {
    _ = try c.run(r, "UPDATE agents SET last_active_at = ?2 WHERE id = ?1", .{ id, now });
}

// Agents that are approved in the browser

pub fn client(c: C, r: R, id: []const u8) E!?[]const u8 {
    return c.maybe(r, []const u8, "SELECT metadata FROM oauth_clients WHERE id = ?1", .{id});
}

pub fn insertClient(c: C, r: R, id: []const u8, metadata: []const u8, now: m.Time) E!void {
    _ = try c.run(r, "INSERT INTO oauth_clients (id, metadata, created_at) VALUES (?1, ?2, ?3)", .{ id, metadata, now });
}

pub fn approveClient(c: C, r: R, id: []const u8) E!void {
    _ = try c.run(r, "UPDATE oauth_clients SET approved = true WHERE id = ?1", .{id});
}

/// Anyone can register, so those never approved don't stay forever.
pub fn pruneClients(c: C, r: R, old: m.Time) E!void {
    _ = try c.run(r,
        \\DELETE FROM oauth_clients WHERE NOT approved AND (created_at < ?1
        \\    OR id NOT IN (SELECT c.id FROM oauth_clients c WHERE NOT c.approved ORDER BY c.created_at DESC LIMIT 5000))
    , .{old});
}

const Document = struct { record: []const u8, expires_at: m.Time };

pub fn document(c: C, r: R, id: []const u8) E!?Document {
    return c.maybe(r, Document, "SELECT record, expires_at FROM oauth_documents WHERE id = ?1", .{id});
}

pub fn deleteDocument(c: C, r: R, id: []const u8) E!void {
    _ = try c.run(r, "DELETE FROM oauth_documents WHERE id = ?1", .{id});
}

/// Ends what lets a program get new access.
pub fn endClient(c: C, r: R, id: []const u8) E!void {
    _ = try c.run(r, "UPDATE oauth_grants SET active = false WHERE kind = 'refresh' AND client_id = ?1", .{id});
}

pub fn documentsOf(c: C, r: R, domain: []const u8) E!i64 {
    return (try c.maybe(r, i64, "SELECT count(*) FROM oauth_documents WHERE domain = ?1", .{domain})).?;
}

pub fn saveDocument(c: C, r: R, id: []const u8, domain: []const u8, record: []const u8, expires: m.Time) E!void {
    _ = try c.run(r,
        \\INSERT INTO oauth_documents (id, domain, record, expires_at) VALUES (?1, ?2, ?3, ?4)
        \\ON CONFLICT (id) DO UPDATE SET domain = excluded.domain, record = excluded.record, expires_at = excluded.expires_at
    , .{ id, domain, record, expires });
}

pub fn pruneDocuments(c: C, r: R, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM oauth_documents WHERE expires_at < ?1", .{now});
}

pub fn request(c: C, r: R, id: []const u8, now: m.Time) E!?[]const u8 {
    return c.maybe(r, []const u8, "SELECT query FROM oauth_requests WHERE id = ?1 AND expires_at > ?2", .{ id, now });
}

pub fn insertRequest(c: C, r: R, id: []const u8, query: []const u8, expires: m.Time) E!void {
    _ = try c.run(r, "INSERT INTO oauth_requests (id, query, expires_at) VALUES (?1, ?2, ?3)", .{ id, query, expires });
}

pub fn deleteRequest(c: C, r: R, id: []const u8, now: m.Time) E!usize {
    return c.run(r, "DELETE FROM oauth_requests WHERE id = ?1 AND expires_at > ?2", .{ id, now });
}

/// Only the newest are kept.
pub fn pruneRequests(c: C, r: R, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM oauth_requests WHERE expires_at < ?1 OR id NOT IN (SELECT r.id FROM oauth_requests r ORDER BY r.expires_at DESC LIMIT 5000)", .{now});
}

/// A code or a token: which approval it came from, and for whom.
pub const Grant = struct { request: []const u8, client: []const u8, agent: Id, data: []const u8, active: bool, expires: m.Time };

pub fn grant(c: C, r: R, kind: []const u8, signature: []const u8) E!?Grant {
    return c.maybe(r, Grant, "SELECT request_id, client_id, agent_id, data, active, expires_at FROM oauth_grants WHERE kind = ?1 AND signature = ?2", .{ kind, signature });
}

pub fn insertGrant(c: C, r: R, kind: []const u8, signature: []const u8, g: Grant) E!void {
    _ = try c.run(r, "INSERT INTO oauth_grants (kind, signature, request_id, client_id, agent_id, data, active, expires_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ kind, signature, g.request, g.client, g.agent, g.data, g.active, g.expires });
}

/// Only one change is made at a time, so nobody else can use it in the meantime.
pub fn useGrant(c: C, r: R, kind: []const u8, signature: []const u8) E!void {
    _ = try c.run(r, "UPDATE oauth_grants SET active = false WHERE kind = ?1 AND signature = ?2", .{ kind, signature });
}

pub fn endGrants(c: C, r: R, kind: []const u8, from: []const u8) E!void {
    _ = try c.run(r, "UPDATE oauth_grants SET active = false WHERE kind = ?1 AND request_id = ?2", .{ kind, from });
}

pub fn deleteGrants(c: C, r: R, kind: []const u8, from: []const u8) E!void {
    _ = try c.run(r, "DELETE FROM oauth_grants WHERE kind = ?1 AND request_id = ?2", .{ kind, from });
}

pub fn pruneGrants(c: C, r: R, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM oauth_grants WHERE expires_at < ?1", .{now});
}

// Tidying up

pub fn prune(c: C, r: R, now: m.Time) E!void {
    const day = 24 * 3600 * 1_000_000;
    _ = try c.run(r, "DELETE FROM events WHERE created_at < ?1", .{m.Time{ .us = now.us - 7 * day }});
    _ = try c.run(r, "DELETE FROM sessions WHERE expires <= ?1", .{now});
    _ = try c.run(r, "DELETE FROM oauth_grants WHERE expires_at < ?1", .{now});
    // Only the newest are kept.
    _ = try c.run(r, "DELETE FROM oauth_requests WHERE expires_at < ?1 OR id NOT IN (SELECT r.id FROM oauth_requests r ORDER BY r.expires_at DESC LIMIT 5000)", .{now});
    _ = try c.run(r, "DELETE FROM oauth_challenges WHERE expires_at < ?1", .{now});
    // Anyone can register, so those never approved don't stay forever.
    _ = try c.run(r,
        \\DELETE FROM oauth_clients WHERE NOT approved AND (created_at < ?1
        \\OR id NOT IN (SELECT c.id FROM oauth_clients c WHERE NOT c.approved ORDER BY c.created_at DESC LIMIT 5000))
    , .{m.Time{ .us = now.us - 30 * day }});
}

// New versions

const updates = @import("updates.zig");

pub fn knownUpdates(c: C, r: R) E!updates.State {
    const Row = struct { daily: bool, checked_at: ?m.Time, latest: ?[]const u8, dismissed: []const u8 };
    const row = try c.one(r, "install", Row, "SELECT daily, checked_at, CAST(latest AS text), dismissed FROM updates", .{});
    const Release = struct { version: []const u8, url: []const u8, notes: []const u8, publishedAt: []const u8 };
    const latest: ?updates.Release = if (row.latest) |text| latest: {
        const v = std.json.parseFromSliceLeaky(Release, r.a, text, .{ .ignore_unknown_fields = true }) catch return r.internal("the latest release isn't readable", .{});
        break :latest .{ .version = v.version, .url = v.url, .notes = v.notes, .publishedAt = m.Time.parse(v.publishedAt) orelse .{ .us = 0 } };
    } else null;
    return .{ .daily = row.daily, .checked_at = row.checked_at, .latest = latest, .dismissed = row.dismissed };
}

pub fn saveUpdates(c: C, r: R, s: updates.State) E!void {
    const start = "UPDATE updates SET daily = ?1, checked_at = ?2, dismissed = ?4, latest = ";
    const latest: ?[]const u8 = if (s.latest) |l| try rules.json(r.a, l) else null;
    _ = try c.run(r, .{ .sqlite = start ++ "CAST(?3 AS blob)", .postgres = db.post(start ++ "?3::jsonb") }, .{ s.daily, s.checked_at, latest, s.dismissed });
}
