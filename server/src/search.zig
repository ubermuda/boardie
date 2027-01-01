//! Finding cards by their text. What looks for them is a backend, which only says which cards it found.
//! Everybody else asks find below, and never a backend. See ADR-030.
const std = @import("std");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;
const Id = m.Id;

/// The most that one answer has.
pub const most = 25;

pub const Query = struct {
    person: Id,
    /// In small letters.
    words: []const []const u8,
    /// Only this board.
    on: ?Id = null,
    /// The cards of this board come first.
    first: ?Id = null,
    /// Only what is in the archive, and otherwise only the rest.
    archived: bool = false,
    limit: i64 = most + 1,
};

/// A card, and the text that says why it was found. Left out when its title does.
pub const Match = struct { id: Id, found: ?m.FoundText = null };

/// What a backend can do besides finding cards. The answer leaves out what it can't, and apps only offer
/// what an answer has.
pub const Features = struct {
    /// It can look in the archive.
    archive: bool,
};

/// To add one, write a struct with these functions and name it here.
pub const Backend = union(enum) {
    scan: Scan,

    pub fn features(b: Backend) Features {
        return switch (b) {
            inline else => |x| x.features(),
        };
    }

    /// The best first. It may be wrong about who sees what, or know cards that are gone.
    fn matches(b: Backend, c: C, r: R, q: Query) E![]const Match {
        return switch (b) {
            inline else => |x| x.matches(c, r, q),
        };
    }

    fn count(b: Backend, c: C, r: R, q: Query) E!i64 {
        return switch (b) {
            inline else => |x| x.count(c, r, q),
        };
    }

    /// The cards with all the words. Whatever the backend says, only those that the person sees are in the answer.
    pub fn find(b: Backend, c: C, r: R, q: Query) E!m.Found {
        const can = b.features();
        if (q.archived and !can.archive) return r.fail(422, "Search doesn’t look in the archive here.", .{});
        const all = try b.matches(c, r, q);
        const part = all[0..@min(all.len, most)];
        const ids = try r.a.alloc(Id, part.len);
        for (part, ids) |x, *id| id.* = x.id;
        const known = if (part.len > 0) try store.foundCards(c, r, q.person, try rules.json(r.a, ids), q.archived) else &.{};
        var cards: std.ArrayList(m.FoundCard) = try .initCapacity(r.a, known.len);
        for (part) |x| for (known) |card| if (std.mem.eql(u8, card.id, x.id)) {
            cards.appendAssumeCapacity(card);
            cards.items[cards.items.len - 1].found = x.found;
            break;
        };
        var out: m.Found = .{ .cards = cards.items, .more = all.len > most };
        if (can.archive and !q.archived) {
            var archive = q;
            archive.archived = true;
            const n = try b.count(c, r, archive);
            if (n > 0) out.archived = n;
        }
        return out;
    }
};

/// Reads all texts on the boards that somebody sees, without an index. It finds parts of words, and the
/// database is always right about what there is.
pub const Scan = struct {
    fn features(_: Scan) Features {
        return .{ .archive = true };
    }

    fn matches(_: Scan, c: C, r: R, q: Query) E![]const Match {
        const words = try rules.json(r.a, q.words);
        const rows = try store.scanCards(c, r, q, words);
        const out = try r.a.alloc(Match, rows.len);
        var unclear: std.ArrayList(Id) = .empty;
        for (rows, out) |x, *o| {
            o.* = .{ .id = x.id };
            if ((try missing(r.a, x.title, q.words)).len > 0) try unclear.append(r.a, x.id);
        }
        if (unclear.items.len == 0) return out;
        for (try store.scanTexts(c, r, try rules.json(r.a, unclear.items), words)) |t| for (rows, out) |x, *o| {
            if (!std.mem.eql(u8, x.id, t.id)) continue;
            const gone = try missing(r.a, x.title, q.words);
            if (t.description_at > 0) {
                o.found = .{ .in = .description, .text = try around(r, t.description, t.description_at, gone), .author = null };
            } else if (t.item_at > 0) {
                o.found = .{ .in = .item, .text = try around(r, t.item, t.item_at, gone), .author = null };
            } else if (t.comment_at > 0) {
                o.found = .{ .in = .comment, .text = try around(r, t.comment, t.comment_at, gone), .author = t.author };
            }
        };
        return out;
    }

    fn count(_: Scan, c: C, r: R, q: Query) E!i64 {
        return store.scanCount(c, r, q, try rules.json(r.a, q.words));
    }

    fn missing(a: std.mem.Allocator, title: []const u8, words: []const []const u8) ![]const []const u8 {
        const small = try rules.lower(a, title);
        var out: std.ArrayList([]const u8) = .empty;
        for (words) |w| if (std.mem.find(u8, small, w) == null) try out.append(a, w);
        return out.items;
    }

    /// What comes from the database starts a bit before the word, unless the text does.
    fn around(r: R, text: []const u8, at: i64, words: []const []const u8) ![]const u8 {
        return rules.partWith(r.a, text, words, at > store.TextsOf.before + 1);
    }
};
