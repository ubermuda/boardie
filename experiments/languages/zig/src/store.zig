//! All SQL, on the tables that the Go server made. The columns of a query are in the order of the
//! fields of what it returns.
const std = @import("std");
const Io = std.Io;
const m = @import("model.zig");
const rules = @import("rules.zig");
const db = @import("db.zig");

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

pub fn insertEvent(c: C, r: R, owner: Id, seq: i64, payload: []const u8, at: m.Time, is_seen: bool) E!void {
    const sql = "INSERT INTO events (owner_id, seq, payload, created_at, seen) VALUES (?1, ?2, ?3, ?4, ?5)";
    // Other servers on the same database hear of it when it is saved.
    _ = try c.run(r, .{ .sqlite = sql, .postgres = db.post(sql ++ " RETURNING pg_notify('events', owner_id::text || ' ' || seq)") }, .{ owner, seq, payload, at, is_seen });
}

/// Tells other servers that access may have ended for somebody.
pub fn askToCheck(c: C, r: R) E!void {
    if (c.* == .postgres) _ = try c.run(r, .{ .sqlite = "", .postgres = "SELECT pg_notify('events', ' 0')" }, .{});
}

pub const Saved = struct { seq: i64, payload: []const u8 };

pub fn eventsSince(c: C, r: R, owner: Id, seq: i64, limit: i64) E![]Saved {
    const all = try c.all(r, Saved, "SELECT seq, payload FROM events WHERE owner_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3", .{ owner, seq, limit });
    for (all) |*e| e.payload = try inOrder(c, r, e.payload);
    return all;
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
fn without_changes(comptime rest: [:0]const u8) struct { sqlite: [:0]const u8, postgres: [:0]const u8 } {
    return comptime .{ .sqlite = "SELECT json_remove(payload, '$.changes')" ++ rest, .postgres = db.post("SELECT payload - 'changes'" ++ rest) };
}

pub fn eventsTold(c: C, r: R, owner: Id, on: Id, after: i64, before: i64, limit: i64) E![][]const u8 {
    const rest = " FROM events WHERE owner_id = ?1 AND seq > ?2 AND seq < ?3 AND payload ->> 'boardId' = ?4 AND payload ->> 'did' IS NOT NULL ORDER BY seq DESC LIMIT ?5";
    return allInOrder(c, r, try c.all(r, []const u8, without_changes(rest), .{ owner, after, before, on, limit }));
}

pub fn eventsUnseen(c: C, r: R, owner: Id, on: Id, limit: i64) E![][]const u8 {
    return allInOrder(c, r, try c.all(r, []const u8, without_changes(" FROM events WHERE owner_id = ?1 AND NOT seen AND payload ->> 'boardId' = ?2 ORDER BY seq DESC LIMIT ?3"), .{ owner, on, limit }));
}

pub fn seeEvents(c: C, r: R, owner: Id, on: Id, s: m.Seen) E!usize {
    return c.run(r, "UPDATE events SET seen = true WHERE owner_id = ?1 AND NOT seen AND seq > ?2 AND seq <= ?3 AND payload ->> 'boardId' = ?4", .{ owner, s.after, s.through, on });
}

// Boards

pub fn boards(c: C, r: R, owner: Id) E![]m.BoardSummary {
    return c.all(r, m.BoardSummary, .{ .sqlite =
        \\SELECT b.id, b.code, b.name, b.color, b.created_at,
        \\       (SELECT json_group_array(n.cards) FROM (
        \\           SELECT (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
        \\           FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL ORDER BY l.position) n)
        \\FROM boards b WHERE b.owner_id = ?1 AND b.archived_at IS NULL ORDER BY b.created_at, b.id
    , .postgres =
        \\SELECT b.id, b.code, b.name, b.color, b.created_at,
        \\       (SELECT coalesce(json_agg(n.cards ORDER BY n.position), '[]') FROM (
        \\           SELECT l.position, (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
        \\           FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL) n)
        \\FROM boards b WHERE b.owner_id = $1 AND b.archived_at IS NULL ORDER BY b.created_at, b.id
    }, .{owner});
}

pub fn board(c: C, r: R, owner: Id, id: Id) E!m.Board {
    return c.one(r, "board", m.Board, "SELECT id, code, name, color, created_at, archived_at FROM boards WHERE owner_id = ?1 AND id = ?2", .{ owner, id });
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

pub fn deleteBoard(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM boards WHERE id = ?1", .{id});
}

pub fn updateBoard(c: C, r: R, b: m.Board) E!void {
    _ = try c.run(r, "UPDATE boards SET code = ?2, name = ?3, color = ?4, archived_at = ?5 WHERE id = ?1", .{ b.id, b.code, b.name, b.color, b.archivedAt });
}

// Lists

pub fn lists(c: C, r: R, on: Id) E![]m.List {
    return c.all(r, m.List, "SELECT id, board_id, name, color, card_limit, collapsed, position, archived_at FROM lists WHERE board_id = ?1 AND archived_at IS NULL ORDER BY position, id", .{on});
}

pub fn list(c: C, r: R, owner: Id, id: Id) E!m.List {
    return c.one(r, "list", m.List, "SELECT l.id, l.board_id, l.name, l.color, l.card_limit, l.collapsed, l.position, l.archived_at FROM lists l JOIN boards b ON b.id = l.board_id WHERE b.owner_id = ?1 AND l.id = ?2", .{ owner, id });
}

pub fn insertList(c: C, r: R, l: m.List) E!void {
    return c.insert(r, "list", "INSERT INTO lists (id, board_id, name, color, card_limit, collapsed, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)", .{ l.id, l.boardId, l.name, l.color, l.cardLimit, l.collapsed, l.position });
}

pub fn updateList(c: C, r: R, l: m.List) E!void {
    _ = try c.run(r, "UPDATE lists SET name = ?2, color = ?3, card_limit = ?4, collapsed = ?5, position = ?6, archived_at = ?7 WHERE id = ?1", .{ l.id, l.name, l.color, l.cardLimit, l.collapsed, l.position, l.archivedAt });
}

// Cards

const card_columns = "c.id, b.code || '-' || c.number, c.board_id, c.list_id, c.title, c.position, c.description <> '', c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.archived_at";

pub fn cards(c: C, r: R, on: Id) E![]m.Card {
    return c.all(r, m.Card, "SELECT " ++ card_columns ++
        \\ FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
        \\WHERE c.board_id = ?1 AND c.archived_at IS NULL AND l.archived_at IS NULL ORDER BY c.position, c.id
    , .{on});
}

pub fn card(c: C, r: R, owner: Id, id: Id) E!m.Card {
    return c.one(r, "card", m.Card, "SELECT " ++ card_columns ++ " FROM cards c JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND c.id = ?2", .{ owner, id });
}

pub fn cardByCode(c: C, r: R, owner: Id, code: []const u8, number: i64) E!Id {
    return c.one(r, "card", Id, "SELECT c.id FROM board_codes k JOIN cards c ON c.board_id = k.board_id WHERE k.owner_id = ?1 AND k.code = ?2 AND c.number = ?3", .{ owner, code, number });
}

/// Gives the card the next number of its board, and returns its code.
pub fn deleteCard(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM cards WHERE id = ?1", .{id});
}

pub fn deleteList(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM lists WHERE id = ?1", .{id});
}

pub fn insertCard(c: C, r: R, x: m.Card, text: []const u8) E![]const u8 {
    const Next = struct { code: []const u8, number: i64 };
    const n = try c.one(r, "board", Next, "UPDATE boards SET last_card = last_card + 1 WHERE id = ?1 RETURNING code, last_card", .{x.boardId});
    try c.insert(r, "card", "INSERT INTO cards (id, board_id, list_id, title, description, position, created_at, number) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ x.id, x.boardId, x.listId, x.title, text, x.position, x.createdAt, n.number });
    return r.print("{s}-{d}", .{ n.code, n.number });
}

pub fn updateCard(c: C, r: R, x: m.Card) E!void {
    _ = try c.run(r, "UPDATE cards SET list_id = ?2, title = ?3, position = ?4, items_done = ?5, items_total = ?6, comment_count = ?7, attachment_count = ?8, archived_at = ?9 WHERE id = ?1", .{ x.id, x.listId, x.title, x.position, x.itemsDone, x.itemsTotal, x.comments, x.attachments, x.archivedAt });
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

pub fn findCards(c: C, r: R, owner: Id, on: ?Id, words: []const u8, limit: i64) E![]m.FoundCard {
    return c.all(r, m.FoundCard, .{ .sqlite = "SELECT " ++ card_columns ++
        \\, l.name, b.name FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
        \\WHERE b.owner_id = ?1 AND (?2 IS NULL OR c.board_id = ?2) AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
        \\  AND NOT EXISTS (SELECT 1 FROM json_each(?3) w
        \\    WHERE instr(fold(c.title), w.value) = 0 AND instr(fold(c.description), w.value) = 0
        \\      AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND instr(fold(m.text), w.value) > 0)
        \\      AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND instr(fold(i.text), w.value) > 0))
        \\ORDER BY EXISTS (SELECT 1 FROM json_each(?3) w WHERE instr(fold(c.title), w.value) = 0), c.created_at DESC, c.id LIMIT ?4
    , .postgres = "SELECT " ++ card_columns ++
        \\, l.name, b.name FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
        \\WHERE b.owner_id = $1 AND ($2::uuid IS NULL OR c.board_id = $2) AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
        \\  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text($3::jsonb) AS w(word)
        \\    WHERE strpos(lower(c.title), w.word) = 0 AND strpos(lower(c.description), w.word) = 0
        \\      AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND strpos(lower(m.text), w.word) > 0)
        \\      AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND strpos(lower(i.text), w.word) > 0))
        \\ORDER BY EXISTS (SELECT 1 FROM jsonb_array_elements_text($3::jsonb) AS w(word) WHERE strpos(lower(c.title), w.word) = 0), c.created_at DESC, c.id LIMIT $4
    }, .{ owner, on, words, limit });
}

// What is on a card

pub fn checklists(c: C, r: R, on: Id) E![]m.Checklist {
    return c.all(r, m.Checklist, "SELECT id, card_id, name, position FROM checklists WHERE card_id = ?1 ORDER BY position, id", .{on});
}

pub fn checklist(c: C, r: R, owner: Id, id: Id) E!m.Checklist {
    return c.one(r, "checklist", m.Checklist, "SELECT k.id, k.card_id, k.name, k.position FROM checklists k JOIN cards c ON c.id = k.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND k.id = ?2", .{ owner, id });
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

pub fn item(c: C, r: R, owner: Id, id: Id) E!m.Item {
    return c.one(r, "checklist item", m.Item, "SELECT i.id, i.checklist_id, i.card_id, i.text, i.done, i.position FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND i.id = ?2", .{ owner, id });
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

const comment_columns = "m.id, m.card_id, m.author_name, m.author_automated, m.author_agent, m.author_color, m.author_icon, m.text, m.created_at, m.edited_at";

pub fn comments(c: C, r: R, on: Id) E![]m.Comment {
    return c.all(r, m.Comment, "SELECT " ++ comment_columns ++ " FROM comments m WHERE card_id = ?1 ORDER BY created_at, id", .{on});
}

pub fn listComments(c: C, r: R, in: Id) E![]m.Comment {
    return c.all(r, m.Comment, "SELECT " ++ comment_columns ++ " FROM comments m JOIN cards c ON c.id = m.card_id WHERE c.list_id = ?1 AND c.archived_at IS NULL ORDER BY m.created_at, m.id", .{in});
}

pub fn comment(c: C, r: R, owner: Id, id: Id) E!m.Comment {
    return c.one(r, "comment", m.Comment, "SELECT " ++ comment_columns ++ " FROM comments m JOIN cards c ON c.id = m.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1 AND m.id = ?2", .{ owner, id });
}

pub fn insertComment(c: C, r: R, x: m.Comment) E!void {
    const by = x.author;
    return c.insert(r, "comment", "INSERT INTO comments (id, card_id, author_name, author_automated, author_agent, author_color, author_icon, text, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)", .{ x.id, x.cardId, by.name, by.automated, by.agentId, @as([]const u8, by.color orelse ""), @as([]const u8, by.icon orelse ""), x.text, x.createdAt });
}

pub fn updateComment(c: C, r: R, x: m.Comment) E!void {
    _ = try c.run(r, "UPDATE comments SET text = ?2, edited_at = ?3 WHERE id = ?1", .{ x.id, x.text, x.editedAt });
}

pub fn deleteComment(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM comments WHERE id = ?1", .{id});
}

pub fn history(c: C, r: R, of: Id, before: ?Id) E![]m.HistoryEntry {
    const columns = "SELECT id, card_id, actor_name, actor_automated, NULL, NULL, NULL, text, at, CASE WHEN previous_description IS NOT NULL THEN true END FROM card_history ";
    return c.all(r, m.HistoryEntry, .{
        .sqlite = columns ++ "WHERE card_id = ?1 AND (?2 IS NULL OR id < ?2) ORDER BY id DESC LIMIT 50",
        .postgres = columns ++ "WHERE card_id = $1 AND ($2::uuid IS NULL OR id < $2) ORDER BY id DESC LIMIT 50",
    }, .{ of, before });
}

pub fn insertHistory(c: C, r: R, h: m.HistoryEntry, previous: ?[]const u8) E!void {
    _ = try c.run(r, "INSERT INTO card_history (id, card_id, actor_name, actor_automated, text, at, previous_description) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)", .{ h.id, h.cardId, h.actor.name, h.actor.automated, h.text, h.at, previous });
}

pub fn previousDescription(c: C, r: R, owner: Id, entry: Id) E!m.Description {
    return c.one(r, "earlier description", m.Description,
        \\SELECT h.card_id, h.previous_description
        \\FROM card_history h JOIN cards c ON c.id = h.card_id JOIN boards b ON b.id = c.board_id
        \\WHERE b.owner_id = ?1 AND h.id = ?2 AND h.previous_description IS NOT NULL
    , .{ owner, entry });
}

/// The latest things in the archive, of all kinds or one.
pub fn archived(c: C, r: R, owner: Id, kind: []const u8, before: m.Time, limit: i64) E![]m.Archived {
    const start =
        \\SELECT kind, id, code, name, board_id, board_name, list_name, count, earlier, earlier_names, archived_at FROM (
        \\    SELECT 'card' AS kind, c.id, b.code || '-' || c.number AS code, c.title AS name, b.id AS board_id, b.name AS board_name, l.name AS list_name,
        \\        0 AS count, 0 AS earlier, NULL AS earlier_names, c.archived_at
        \\    FROM cards c JOIN boards b ON b.id = c.board_id JOIN lists l ON l.id = c.list_id
        \\    WHERE b.owner_id = ?1 AND c.archived_at IS NOT NULL
        \\    UNION ALL
        \\    SELECT 'list', l.id, '', l.name, b.id, b.name, '',
        \\        (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL),
        \\        (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL),
        \\        (SELECT
    ;
    const end =
        \\ FROM (SELECT c.title, c.archived_at, c.id FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL ORDER BY c.archived_at DESC, c.id LIMIT 3) n), l.archived_at
        \\    FROM lists l JOIN boards b ON b.id = l.board_id
        \\    WHERE b.owner_id = ?1 AND l.archived_at IS NOT NULL
        \\    UNION ALL
        \\    SELECT 'board', b.id, b.code, b.name, b.id, b.name, '',
        \\        (SELECT count(*) FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL), 0, NULL, b.archived_at
        \\    FROM boards b
        \\    WHERE b.owner_id = ?1 AND b.archived_at IS NOT NULL
        \\) a WHERE (?2 = '' OR kind = ?2) AND archived_at < ?3 ORDER BY archived_at DESC LIMIT ?4
    ;
    return c.all(r, m.Archived, comptime .{
        .sqlite = start ++ " CASE WHEN count(*) > 0 THEN json_group_array(n.title) END" ++ end,
        .postgres = db.post(start ++ " json_agg(n.title ORDER BY n.archived_at DESC, n.id)" ++ end),
    }, .{ owner, kind, before, limit });
}

const kept_columns = "a.id, a.card_id, a.name, a.size, a.type, a.has_preview, a.created_at, a.file_key FROM attachments a";
const Kept = @import("attachments.zig").Kept;

pub fn attachment(c: C, r: R, owner: Id, id: Id) E!Kept {
    return c.one(r, "attachment", Kept, "SELECT " ++ kept_columns ++ " JOIN cards c ON c.id = a.card_id JOIN boards b ON b.id = c.board_id WHERE a.id = ?1 AND b.owner_id = ?2", .{ id, owner });
}

pub fn insertAttachment(c: C, r: R, a: m.Attachment, key: []const u8) E!void {
    try c.insert(r, "attachment", "INSERT INTO attachments (id, card_id, name, size, type, has_preview, file_key, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ a.id, a.cardId, a.name, a.size, a.type, a.hasPreview, key, a.createdAt });
}

pub fn deleteAttachment(c: C, r: R, id: Id) E!void {
    _ = try c.run(r, "DELETE FROM attachments WHERE id = ?1", .{id});
}

/// Attachments whose card was deleted.
pub fn lostAttachments(c: C, r: R) E![]Kept {
    return c.all(r, Kept, "SELECT " ++ kept_columns ++ " WHERE NOT EXISTS (SELECT 1 FROM cards c WHERE c.id = a.card_id)", .{});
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

pub const Account = struct {
    owner: Id,
    email: []const u8 = "",
    password_hash: []const u8 = "",
    /// unset, ask, or skip
    local_sign_in: []const u8,
    hidden_is_local: bool = false,
    oidc_issuer: []const u8 = "",
    oidc_subject: []const u8 = "",

    pub fn canSignIn(a: Account) bool {
        return a.password_hash.len > 0 or a.oidc_subject.len > 0;
    }
    pub fn skips(a: Account) bool {
        return std.mem.eql(u8, a.local_sign_in, "skip");
    }
};

/// The one person of this install.
pub fn account(c: C, r: R) E!?Account {
    return c.maybe(r, Account, "SELECT owner_id, email, password_hash, local_sign_in, hidden_is_local, oidc_issuer, oidc_subject FROM account", .{});
}

pub fn insertAccount(c: C, r: R, a: Account) E!void {
    return c.insert(r, "account", "INSERT INTO account (owner_id, email, password_hash, local_sign_in, hidden_is_local, oidc_issuer, oidc_subject, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)", .{ a.owner, a.email, a.password_hash, a.local_sign_in, a.hidden_is_local, a.oidc_issuer, a.oidc_subject, r.now() });
}

pub fn updateAccount(c: C, r: R, a: Account) E!void {
    _ = try c.run(r, "UPDATE account SET email = ?1, password_hash = ?2, local_sign_in = ?3, hidden_is_local = ?4, oidc_issuer = ?5, oidc_subject = ?6", .{ a.email, a.password_hash, a.local_sign_in, a.hidden_is_local, a.oidc_issuer, a.oidc_subject });
}

/// Also removes the ones that are too old.
pub fn addResetLink(c: C, r: R, hash: []const u8, until: m.Time, now: m.Time) E!void {
    _ = try c.run(r, "DELETE FROM reset_links WHERE until <= ?1", .{now});
    _ = try c.run(r, "INSERT INTO reset_links (hash, until) VALUES (?1, ?2)", .{ Blob{ .bytes = hash }, until });
}

pub fn hasResetLink(c: C, r: R, hash: []const u8, now: m.Time) E!bool {
    return (try c.maybe(r, bool, "SELECT EXISTS (SELECT 1 FROM reset_links WHERE hash = ?1 AND until > ?2)", .{ Blob{ .bytes = hash }, now })).?;
}

pub fn deleteResetLinks(c: C, r: R) E!void {
    _ = try c.run(r, "DELETE FROM reset_links", .{});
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

pub fn endSessions(c: C, r: R) E!void {
    _ = try c.run(r, "DELETE FROM sessions", .{});
}

// Agents and scripts

const agent_columns = "id, name, color, icon, kind, key_ending, created_at, last_active_at, read_only, paused";
pub const Known = struct { owner: Id, agent: m.Agent };

pub fn agents(c: C, r: R, owner: Id) E![]m.Agent {
    return c.all(r, m.Agent, "SELECT " ++ agent_columns ++ " FROM agents WHERE owner_id = ?1 ORDER BY created_at, id", .{owner});
}

pub fn agent(c: C, r: R, id: Id) E!?Known {
    return c.maybe(r, Known, "SELECT owner_id, " ++ agent_columns ++ " FROM agents WHERE id = ?1", .{id});
}

pub fn agentByKey(c: C, r: R, hash: []const u8) E!?Known {
    return c.maybe(r, Known, "SELECT owner_id, " ++ agent_columns ++ " FROM agents WHERE key_hash = ?1", .{Blob{ .bytes = hash }});
}

pub fn insertAgent(c: C, r: R, owner: Id, g: m.Agent, key_hash: ?[]const u8) E!void {
    return c.insert(r, "agent or script", "INSERT INTO agents (id, owner_id, name, color, icon, kind, key_hash, key_ending, created_at, read_only) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)", .{ g.id, owner, g.name, g.color, @as([]const u8, g.icon orelse ""), g.kind, if (key_hash) |h| Blob{ .bytes = h } else @as(?Blob, null), @as([]const u8, g.keyEnding orelse ""), g.createdAt, g.readOnly });
}

pub fn updateAgent(c: C, r: R, g: m.Agent) E!void {
    _ = try c.run(r, "UPDATE agents SET name = ?2, icon = ?3, read_only = ?4, paused = ?5 WHERE id = ?1", .{ g.id, g.name, @as([]const u8, g.icon orelse ""), g.readOnly, g.paused });
}

pub fn setCommentIcons(c: C, r: R, id: Id, icon: []const u8) E!void {
    _ = try c.run(r, "UPDATE comments SET author_icon = ?2 WHERE author_agent = ?1", .{ id, icon });
}

pub fn deleteAgent(c: C, r: R, owner: Id, id: Id) E!usize {
    return c.run(r, "DELETE FROM agents WHERE owner_id = ?1 AND id = ?2", .{ owner, id });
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
        \\    OR id NOT IN (SELECT c.id FROM oauth_clients c WHERE NOT c.approved ORDER BY c.created_at DESC LIMIT 1000))
    , .{old});
}

pub fn document(c: C, r: R, id: []const u8, now: m.Time) E!?[]const u8 {
    return c.maybe(r, []const u8, "SELECT record FROM oauth_documents WHERE id = ?1 AND expires_at > ?2", .{ id, now });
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
    _ = try c.run(r, "DELETE FROM oauth_requests WHERE expires_at < ?1 OR id NOT IN (SELECT r.id FROM oauth_requests r ORDER BY r.expires_at DESC LIMIT 1000)", .{now});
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
    _ = try c.run(r, "DELETE FROM oauth_requests WHERE expires_at < ?1 OR id NOT IN (SELECT r.id FROM oauth_requests r ORDER BY r.expires_at DESC LIMIT 1000)", .{now});
    _ = try c.run(r, "DELETE FROM oauth_challenges WHERE expires_at < ?1", .{now});
    // Anyone can register, so those never approved don't stay forever.
    _ = try c.run(r,
        \\DELETE FROM oauth_clients WHERE NOT approved AND (created_at < ?1
        \\OR id NOT IN (SELECT c.id FROM oauth_clients c WHERE NOT c.approved ORDER BY c.created_at DESC LIMIT 1000))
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
