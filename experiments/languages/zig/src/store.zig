//! All SQL, on the tables that the Go server made. The columns of a query are in the order of the
//! fields of what it returns.
const std = @import("std");
const Io = std.Io;
const m = @import("model.zig");
const rules = @import("rules.zig");
const sqlite = @import("sqlite.zig");

pub const Connection = sqlite.Connection;
const R = *rules.Request;
const C = *Connection;
const E = sqlite.Error;
const Id = m.Id;

pub const Db = struct {
    const readers = 4;

    path: [:0]const u8,
    gpa: std.mem.Allocator,
    writer: Connection,
    writing: Io.Mutex = .init,

    pool: [readers]Connection = undefined,
    idle: [readers]*Connection = undefined,
    idle_len: usize = 0,
    made: usize = 0,
    lock: Io.Mutex = .init,
    free: Io.Condition = .init,

    pub fn open(gpa: std.mem.Allocator, path: [:0]const u8) !Db {
        return .{ .path = path, .gpa = gpa, .writer = try .open(gpa, path, true) };
    }

    /// Starts reads that all see the same moment.
    pub fn read(db: *Db, r: R) E!C {
        const c = take: {
            db.lock.lockUncancelable(r.io);
            defer db.lock.unlock(r.io);
            while (true) {
                if (db.idle_len > 0) {
                    db.idle_len -= 1;
                    break :take db.idle[db.idle_len];
                }
                if (db.made < readers) {
                    const c = &db.pool[db.made];
                    c.* = Connection.open(db.gpa, db.path, false) catch return r.internal("opening the database", .{});
                    db.made += 1;
                    break :take c;
                }
                db.free.waitUncancelable(r.io, &db.lock);
            }
        };
        errdefer db.give(r, c);
        _ = try c.run(r, "BEGIN", .{});
        return c;
    }

    pub fn done(db: *Db, r: R, c: C) void {
        _ = c.run(r, "COMMIT", .{}) catch {};
        db.give(r, c);
    }

    fn give(db: *Db, r: R, c: C) void {
        db.lock.lockUncancelable(r.io);
        db.idle[db.idle_len] = c;
        db.idle_len += 1;
        db.lock.unlock(r.io);
        db.free.signal(r.io);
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
    _ = try c.run(r, "INSERT INTO events (owner_id, seq, payload, created_at, seen) VALUES (?1, ?2, ?3, ?4, ?5)", .{ owner, seq, payload, at, is_seen });
}

pub const Saved = struct { seq: i64, payload: []const u8 };

pub fn eventsSince(c: C, r: R, owner: Id, seq: i64, limit: i64) E![]Saved {
    return c.all(r, Saved, "SELECT seq, payload FROM events WHERE owner_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3", .{ owner, seq, limit });
}

pub fn eventsTold(c: C, r: R, owner: Id, on: Id, after: i64, before: i64, limit: i64) E![][]const u8 {
    return c.all(r, []const u8,
        \\SELECT json_remove(payload, '$.changes') FROM events
        \\WHERE owner_id = ?1 AND seq > ?2 AND seq < ?3 AND payload ->> 'boardId' = ?4 AND payload ->> 'did' IS NOT NULL ORDER BY seq DESC LIMIT ?5
    , .{ owner, after, before, on, limit });
}

pub fn eventsUnseen(c: C, r: R, owner: Id, on: Id, limit: i64) E![][]const u8 {
    return c.all(r, []const u8, "SELECT json_remove(payload, '$.changes') FROM events WHERE owner_id = ?1 AND NOT seen AND payload ->> 'boardId' = ?2 ORDER BY seq DESC LIMIT ?3", .{ owner, on, limit });
}

pub fn seeEvents(c: C, r: R, owner: Id, on: Id, s: m.Seen) E!usize {
    return c.run(r, "UPDATE events SET seen = 1 WHERE owner_id = ?1 AND NOT seen AND seq > ?2 AND seq <= ?3 AND payload ->> 'boardId' = ?4", .{ owner, s.after, s.through, on });
}

// Boards

pub fn boards(c: C, r: R, owner: Id) E![]m.BoardSummary {
    return c.all(r, m.BoardSummary,
        \\SELECT b.id, b.code, b.name, b.color, b.created_at,
        \\       (SELECT json_group_array(n.cards) FROM (
        \\           SELECT (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
        \\           FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL ORDER BY l.position) n)
        \\FROM boards b WHERE b.owner_id = ?1 AND b.archived_at IS NULL ORDER BY b.created_at, b.id
    , .{owner});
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
    return c.all(r, m.FoundCard, "SELECT " ++ card_columns ++
        \\, l.name, b.name FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
        \\WHERE b.owner_id = ?1 AND (?2 IS NULL OR c.board_id = ?2) AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
        \\  AND NOT EXISTS (SELECT 1 FROM json_each(?3) w
        \\    WHERE instr(fold(c.title), w.value) = 0 AND instr(fold(c.description), w.value) = 0
        \\      AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND instr(fold(m.text), w.value) > 0)
        \\      AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND instr(fold(i.text), w.value) > 0))
        \\ORDER BY EXISTS (SELECT 1 FROM json_each(?3) w WHERE instr(fold(c.title), w.value) = 0), c.created_at DESC, c.id LIMIT ?4
    , .{ owner, on, words, limit });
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
    return c.all(r, m.HistoryEntry,
        \\SELECT id, card_id, actor_name, actor_automated, NULL, NULL, NULL, text, at, iif(previous_description IS NULL, NULL, 1) FROM card_history
        \\WHERE card_id = ?1 AND (?2 IS NULL OR id < ?2) ORDER BY id DESC LIMIT 50
    , .{ of, before });
}

pub fn insertHistory(c: C, r: R, h: m.HistoryEntry, previous: ?[]const u8) E!void {
    _ = try c.run(r, "INSERT INTO card_history (id, card_id, actor_name, actor_automated, text, at, previous_description) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)", .{ h.id, h.cardId, h.actor.name, h.actor.automated, h.text, h.at, previous });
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

// Who a request comes from

pub const Agent = struct { owner: Id, id: Id, name: []const u8, color: ?[]const u8, icon: ?[]const u8, last_active: ?m.Time, read_only: bool, paused: bool };

pub fn agentByKey(c: C, r: R, hash: []const u8) E!?Agent {
    return c.maybe(r, Agent, "SELECT owner_id, id, name, color, icon, last_active_at, read_only, paused FROM agents WHERE key_hash = ?1", .{sqlite.Blob{ .bytes = hash }});
}

pub fn touchAgent(c: C, r: R, id: Id, now: m.Time) E!void {
    _ = try c.run(r, "UPDATE agents SET last_active_at = ?2 WHERE id = ?1", .{ id, now });
}

pub fn hasSession(c: C, r: R, token: []const u8) E!bool {
    // The data is read too, as in the other servers.
    return try c.maybe(r, []const u8, "SELECT data FROM sessions WHERE token = ?1 AND expires > ?2", .{ token, r.now() }) != null;
}

pub const Account = struct { owner: Id, has_password: bool };

/// The one person of this install.
pub fn account(c: C, r: R) E!?Account {
    return c.maybe(r, Account, "SELECT owner_id, password_hash <> '' FROM account", .{});
}
