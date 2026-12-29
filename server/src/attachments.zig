//! The files that are on cards. An install keeps its own in attachments/<its ID>/<owner>/. Another database,
//! such as an empty or an old one, can be started with the same files. It has another ID, so it leaves
//! alone what it doesn't know. The owner tells whose a file is once its card is gone, and is missing in
//! older keys. Files from before 0.13 have no ID in their key, and nobody knows whose
//! they are, so they only go together with their attachment.
//!
//! Nothing is deleted at once: it waits in trash/<ID of who put it there>/<key>.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const boards = @import("boards.zig");
const lanes = @import("lanes.zig");
const image = @import("pictures");
const storage = @import("storage.zig");
const Files = @import("files.zig").Files;
const Draft = @import("files.zig").Draft;
const Item = @import("files.zig").Item;
const Tx = boards.Tx;
const R = *rules.Request;
const E = rules.Request.Error;
const Id = m.Id;

const under = "attachments/";
const trash = "trash/";
const day = 24 * std.time.ns_per_hour;
/// For a file that nothing uses yet.
const keep_fresh = day;
/// For a file that nothing uses any more.
const keep_trash = 30 * day;
const small_end = ".preview.jpg";
/// What a file and a preview take besides the size of the file. The disk gives out blocks of 4 KB, and most
/// previews are smaller than this.
pub const per_file = 4 << 10;
pub const per_preview = 32 << 10;

/// An attachment, and where its file is.
pub const Kept = struct { about: m.Attachment, key: []const u8 };

pub const Attachments = struct {
    b: *boards.Boards,
    files: Files,
    gpa: Allocator,
    /// What the keys of files from this install start with.
    own: []const u8,
    /// Where they go when nothing uses them any more.
    bin: []const u8,
    most_mb: u32,
    /// For all files of a team, and for what they removed.
    team: storage.Limit,
    removed: storage.Passing,
    /// So that nobody has more than one picture waiting for its turn.
    mine: lanes.Turns,
    /// Only one image is opened at a time.
    turn: Io.Mutex = .init,
    /// Those that take little don't wait for the others.
    quick_turn: Io.Mutex = .init,

    pub fn init(a: Allocator, gpa: Allocator, r: R, b: *boards.Boards, files: Files, most_mb: u32, team_mb: u32) E!Attachments {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const id = try store.installId(c, r);
        return .{
            .b = b,
            .files = files,
            .gpa = gpa,
            .own = try std.fmt.allocPrint(a, under ++ "{s}/", .{id}),
            .bin = try std.fmt.allocPrint(a, trash ++ "{s}/", .{id}),
            .most_mb = most_mb,
            .team = .init(gpa, team_mb, try std.fmt.allocPrint(a, "There is no room for this file. All files together can take {s}. Remove some first.", .{try storage.size(a, team_mb)})),
            .removed = .init(gpa, team_mb),
            .mine = .{ .gpa = gpa, .io = r.io },
        };
    }

    pub fn most(x: *const Attachments) u64 {
        return @as(u64, x.most_mb) << 20;
    }

    pub fn tooLarge(x: *const Attachments, r: R) E {
        return r.fail(413, "That file is over the {d} MB limit.", .{x.most_mb});
    }

    /// Puts a file on a card.
    pub fn add(x: *Attachments, r: R, actor: boards.Actor, client: []const u8, card: []const u8, id: ?[]const u8, name: []const u8, d: *Draft) E!m.Attachment {
        const size = d.file.length(r.io) catch |e| return r.internal("reading a file: {t}", .{e});
        if (size > x.most()) return x.tooLarge(r);
        const on = (try x.b.checkCard(r, actor, card)).id;
        const chosen = try r.orNew(id);
        const key = try r.print("{s}{s}", .{ try x.ofTeam(r, actor.owner), try r.newId() });
        var head: [512]u8 = undefined;
        const n = d.file.readPositionalAll(r.io, &head, 0) catch |e| return r.internal("reading a file: {t}", .{e});
        const kind = sniff(head[0..n]);

        const picture = image.Kind.of(kind);
        const taken = try x.team.take(r, actor.owner, @as(i64, @intCast(size)) + per_file + if (picture != null) @as(i64, per_preview) else 0, x, measure);
        var kept = false;
        defer if (taken) |t| t.done(r.io, kept);
        const small = if (picture) |k| try x.smaller(r.io, actor, k, d.file, size, false) else null;
        defer if (small) |s| x.gpa.free(s);
        errdefer x.undo(r, key);
        try x.files.put(r, key, d, kind);
        if (small) |s| try x.files.write(r, try r.print("{s}" ++ small_end, .{key}), s, "image/jpeg");
        const a: m.Attachment = .{ .id = chosen, .cardId = on, .name = try cleanName(r.a, name), .size = @intCast(size), .type = kind, .hasPreview = small != null, .createdAt = r.now() };
        try x.b.change(r, actor, client, attach, .{ a, @as([]const u8, key) });
        kept = true;
        return a;
    }

    fn smaller(x: *Attachments, io: Io, actor: boards.Actor, kind: image.Kind, file: Io.File, size: u64, square_it: bool) E!?[]u8 {
        // Not read, but looked at where it is.
        const bytes = std.posix.mmap(null, @intCast(size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, file.handle, 0) catch return null;
        defer std.posix.munmap(bytes);
        return x.shrink(io, actor, kind, bytes, square_it);
    }

    fn shrink(x: *Attachments, io: Io, actor: boards.Actor, kind: image.Kind, bytes: []const u8, square_it: bool) E!?[]u8 {
        const mine = try x.mine.wait(lanes.keyOf(actor.person, actor.automated()));
        defer x.mine.done(mine);
        const turn = if (image.quick(kind, bytes)) &x.quick_turn else &x.turn;
        turn.lockUncancelable(io);
        defer turn.unlock(io);
        return image.shrink(std.heap.page_allocator, x.gpa, kind, bytes, square_it);
    }

    /// Makes a small square version of a picture, for somebody's face.
    pub fn square(x: *Attachments, r: R, actor: boards.Actor, d: *const Draft) E![]const u8 {
        const size = d.file.length(r.io) catch |e| return r.internal("reading a file: {t}", .{e});
        var head: [512]u8 = undefined;
        const n = d.file.readPositionalAll(r.io, &head, 0) catch |e| return r.internal("reading a file: {t}", .{e});
        return x.face(r, try x.smaller(r.io, actor, try kindOf(r, head[0..n]), d.file, size, true));
    }

    /// The same, for one that is in memory.
    pub fn squareOf(x: *Attachments, r: R, actor: boards.Actor, bytes: []const u8) E![]const u8 {
        return x.face(r, try x.shrink(r.io, actor, try kindOf(r, bytes[0..@min(bytes.len, 512)]), bytes, true));
    }

    fn kindOf(r: R, head: []const u8) E!image.Kind {
        return image.Kind.of(sniff(head)) orelse r.fail(422, "That isn’t a picture that Boardie can show. Choose a PNG, JPEG, GIF, or WebP file.", .{});
    }

    fn face(x: *Attachments, r: R, small: ?[]u8) E![]const u8 {
        const s = small orelse return r.fail(422, "That picture can’t be opened. Try another one, or a smaller one.", .{});
        defer x.gpa.free(s);
        return r.a.dupe(u8, s);
    }

    /// Deletes the files of an attachment that was never saved.
    fn undo(x: *Attachments, r: R, key: []const u8) void {
        // What went wrong before is what to show.
        const status, const message = .{ r.status, r.message };
        x.files.delete(r, key) catch {};
        if (r.print("{s}" ++ small_end, .{key})) |s| x.files.delete(r, s) catch {} else |_| {}
        r.status, r.message = .{ status, message };
    }

    pub fn delete(x: *Attachments, r: R, actor: boards.Actor, client: []const u8, id: Id) E!void {
        const gone = try x.b.change(r, actor, client, detach, .{id});
        x.remove(r, gone);
    }

    /// Opens a file or its small version. The caller closes it.
    pub fn open(x: *Attachments, r: R, actor: boards.Actor, id: Id, small: bool) E!struct { m.Attachment, Io.File } {
        const a = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found try store.attachment(c, r, actor.person, id);
        };
        if (small and !a.about.hasPreview) return r.fail(404, "That file has no preview.", .{});
        return .{ a.about, try x.files.open(r, if (small) try r.print("{s}" ++ small_end, .{a.key}) else a.key) };
    }

    /// Opens a file without looking at it, or null when it got lost. The caller closes it.
    pub fn find(x: *Attachments, r: R, actor: boards.Actor, id: Id) E!?Io.File {
        const key = key: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :key (try store.attachment(c, r, actor.person, id)).key;
        };
        return x.files.find(r, key);
    }

    /// Deletes all files of a team whose boards are gone, at once and for good. That includes what they removed
    /// before, which would have waited in the trash.
    pub fn deleteTeam(x: *Attachments, r: R, owner: Id) E!void {
        const theirs = try x.ofTeam(r, owner);
        _ = try x.b.write(r, dropLost, .{theirs});
        for ([_][]const u8{ theirs, try r.print("{s}{s}", .{ x.bin, theirs }) }) |start| {
            for (try x.files.list(r, start)) |f| try x.files.delete(r, f.key);
        }
    }

    /// Puts the files in the trash. The attachment is gone already, so what fails is only logged.
    fn remove(x: *Attachments, r: R, a: Kept) void {
        x.toTrash(r, a) catch {};
        const owner = x.teamOf(a.key) orelse return;
        x.removed.added(r, owner, a.about.size + if (a.about.hasPreview) @as(i64, 2 * per_file) else per_file, x, trimTrash) catch {};
    }

    fn ofTeam(x: *const Attachments, r: R, owner: Id) E![]const u8 {
        return r.print("{s}{s}/", .{ x.own, owner });
    }

    /// Whose file it is, or nobody's for one from before that was in the key.
    fn teamOf(x: *const Attachments, key: []const u8) ?Id {
        const rest = std.mem.cutPrefix(u8, key, x.own) orelse return null;
        const end = std.mem.findScalar(u8, rest, '/') orelse return null;
        return if (end == 36) rest[0..36] else null;
    }

    /// What the files of a team take. Those of deleted cards go first, so there is room as soon as somebody
    /// deletes a card.
    fn measure(x: *Attachments, r: R, owner: Id) E!i64 {
        const start = try x.ofTeam(r, owner);
        const lost = lost: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :lost (try store.lostAttachments(c, r, start)).len > 0;
        };
        if (lost) try x.removeLost(r, start);
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.filesSize(c, r, owner, per_file, per_preview);
    }

    fn removeLost(x: *Attachments, r: R, start: []const u8) E!void {
        for (try x.b.write(r, dropLost, .{start})) |a| x.remove(r, a);
    }

    /// Deletes the oldest files that a team removed until half of the most is left, when there are more.
    fn trimTrash(x: *Attachments, r: R, owner: Id, bytes: i64) E!i64 {
        const all = try r.a.dupe(Item, try x.files.list(r, try r.print("{s}{s}", .{ x.bin, try x.ofTeam(r, owner) })));
        var left: i64 = 0;
        for (all) |f| left += @as(i64, @intCast(f.size)) + per_file;
        if (left <= bytes) return left;
        std.mem.sort(Item, all, {}, struct {
            fn before(_: void, a: Item, b: Item) bool {
                return a.changed.nanoseconds < b.changed.nanoseconds;
            }
        }.before);
        for (all) |f| {
            if (left <= @divTrunc(bytes, 2)) break;
            try x.files.delete(r, f.key);
            left -= @as(i64, @intCast(f.size)) + per_file;
        }
        return left;
    }

    fn toTrash(x: *Attachments, r: R, a: Kept) E!void {
        try x.files.move(r, a.key, try r.print("{s}{s}", .{ x.bin, a.key }));
        if (a.about.hasPreview) try x.files.move(r, try r.print("{s}" ++ small_end, .{a.key}), try r.print("{s}{s}" ++ small_end, .{ x.bin, a.key }));
    }

    /// Removes attachments of deleted cards, and files that nothing uses. New files are left alone,
    /// because they may still be on their way to a card. Files in the trash come back when they are
    /// used after all, which happens after a backup of the database is restored.
    pub fn sweep(x: *Attachments, r: R) E!void {
        try x.files.tidy(r);
        try x.removeLost(r, "");
        const now = Io.Clock.real.now(r.io);
        for (try x.used(r, x.own)) |f| {
            if (f.used or f.age(now) < keep_fresh) continue;
            std.log.info("nothing uses a file, so it goes in the trash: {s}", .{f.key});
            try x.files.move(r, f.key, try r.print("{s}{s}", .{ x.bin, f.key }));
        }
        for (try x.used(r, trash)) |f| {
            if (f.used) {
                std.log.info("a file is used again, so it comes back from the trash: {s}", .{f.key});
                try x.files.move(r, f.key, original(f.key));
            } else if (std.mem.startsWith(u8, f.key, x.bin) and f.age(now) >= keep_trash) try x.files.delete(r, f.key);
        }
    }

    const Found = struct {
        key: []const u8,
        changed: Io.Timestamp,
        used: bool,

        fn age(f: Found, now: Io.Timestamp) i96 {
            return now.nanoseconds - f.changed.nanoseconds;
        }
    };

    /// The files below a prefix, and whether an attachment uses each of them.
    fn used(x: *Attachments, r: R, prefix: []const u8) E![]const Found {
        const all = try x.files.list(r, prefix);
        const out = try r.a.alloc(Found, all.len);
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        for (all, out) |f, *o| {
            const key = original(f.key);
            o.* = .{ .key = f.key, .changed = f.changed, .used = try store.usesFile(c, r, std.mem.cutSuffix(u8, key, small_end) orelse key) };
        }
        return out;
    }
};

/// The key that a file had before it went in the trash.
fn original(key: []const u8) []const u8 {
    const in = std.mem.cutPrefix(u8, key, trash) orelse return key;
    return in[(std.mem.findScalar(u8, in, '/') orelse return in) + 1 ..];
}

fn attach(t: *Tx, a: m.Attachment, key: []const u8) E!void {
    try t.file(a.cardId, a.id, a.name, a);
    try store.insertAttachment(t.c, t.r, a, key);
}

fn detach(t: *Tx, id: Id) E!Kept {
    const a = try store.attachment(t.c, t.r, t.actor.person, id);
    try t.file(a.about.cardId, a.about.id, a.about.name, null);
    try store.deleteAttachment(t.c, t.r, a.about.id);
    return a;
}

fn dropLost(t: *Tx, start: []const u8) E![]const Kept {
    const all = try store.lostAttachments(t.c, t.r, start);
    for (all) |a| try store.deleteAttachment(t.c, t.r, a.about.id);
    return all;
}

/// Keeps the last part of a path, without anything that can't be shown.
fn cleanName(a: Allocator, given: []const u8) Allocator.Error![]const u8 {
    const plain = try a.dupe(u8, given);
    std.mem.replaceScalar(u8, plain, '\\', '/');
    var name = std.mem.trimEnd(u8, plain, "/");
    if (std.mem.findScalarLast(u8, name, '/')) |i| name = name[i + 1 ..];
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var gap = false;
    while (i < name.len) {
        if (name[i] < ' ' or name[i] == 0x7f) {
            gap = out.items.len > 0;
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(name[i]) catch 0;
        if (n == 0 or i + n > name.len or !std.unicode.utf8ValidateSlice(name[i..][0..n])) {
            i += 1;
            continue;
        }
        if (gap) try out.append(a, ' ');
        gap = false;
        try out.appendSlice(a, name[i..][0..n]);
        i += n;
    }
    const clean = rules.trim(out.items);
    if (clean.len == 0 or eql(u8, clean, ".")) return "file";
    if ((std.unicode.utf8CountCodepoints(clean) catch 0) <= 200) return clean;
    // The end says what kind of file it is.
    var end = if (std.mem.findScalarLast(u8, clean, '.')) |dot| clean[dot..] else "";
    var length = std.unicode.utf8CountCodepoints(end) catch 0;
    if (length > 20) end, length = .{ "", 0 };
    return std.mem.concat(a, u8, &.{ rules.atMost(clean, 200 - length), end });
}

/// Finds out what kind of file it is, by looking at how it starts. The same as in the Go server, which
/// follows https://mimesniff.spec.whatwg.org.
fn sniff(b: []const u8) []const u8 {
    const text = std.mem.trimStart(u8, b, "\t\n\x0c\r ");
    for ([_][]const u8{ "<!DOCTYPE HTML", "<HTML", "<HEAD", "<SCRIPT", "<IFRAME", "<H1", "<DIV", "<FONT", "<TABLE", "<A", "<STYLE", "<TITLE", "<B", "<BODY", "<BR", "<P", "<!--" }) |tag| {
        if (text.len > tag.len and std.ascii.startsWithIgnoreCase(text, tag) and (text[tag.len] == ' ' or text[tag.len] == '>')) return "text/html; charset=utf-8";
    }
    if (std.mem.startsWith(u8, text, "<?xml")) return "text/xml; charset=utf-8";
    // A question mark is any byte.
    const starts = [_][2][]const u8{
        .{ "%PDF-", "application/pdf" },
        .{ "%!PS-Adobe-", "application/postscript" },
        .{ "\xfe\xff??", "text/plain; charset=utf-16be" },
        .{ "\xff\xfe??", "text/plain; charset=utf-16le" },
        .{ "\xef\xbb\xbf?", "text/plain; charset=utf-8" },
        .{ "\x00\x00\x01\x00", "image/x-icon" },
        .{ "\x00\x00\x02\x00", "image/x-icon" },
        .{ "BM", "image/bmp" },
        .{ "GIF87a", "image/gif" },
        .{ "GIF89a", "image/gif" },
        .{ "RIFF????WEBPVP", "image/webp" },
        .{ "\x89PNG\r\n\x1a\n", "image/png" },
        .{ "\xff\xd8\xff", "image/jpeg" },
        .{ "FORM????AIFF", "audio/aiff" },
        .{ "ID3", "audio/mpeg" },
        .{ "OggS\x00", "application/ogg" },
        .{ "MThd\x00\x00\x00\x06", "audio/midi" },
        .{ "RIFF????AVI ", "video/avi" },
        .{ "RIFF????WAVE", "audio/wave" },
        .{ "mp4", "video/mp4" }, // looked at in another way
        .{ "\x1a\x45\xdf\xa3", "video/webm" },
        .{ "??????????????????????????????????LP", "application/vnd.ms-fontobject" },
        .{ "\x00\x01\x00\x00", "font/ttf" },
        .{ "OTTO", "font/otf" },
        .{ "ttcf", "font/collection" },
        .{ "wOFF", "font/woff" },
        .{ "wOF2", "font/woff2" },
        .{ "\x1f\x8b\x08", "application/x-gzip" },
        .{ "PK\x03\x04", "application/zip" },
        .{ "Rar!\x1a\x07\x00", "application/x-rar-compressed" },
        .{ "Rar!\x1a\x07\x01\x00", "application/x-rar-compressed" },
        .{ "\x00asm", "application/wasm" },
    };
    for (starts) |s| {
        if (if (eql(u8, s[0], "mp4")) isMp4(b) else fits(b, s[0])) return s[1];
    }
    for (text) |x| switch (x) {
        0...8, 0x0b, 0x0e...0x1a, 0x1c...0x1f => return "application/octet-stream",
        else => {},
    };
    return "text/plain; charset=utf-8";
}

fn fits(b: []const u8, start: []const u8) bool {
    if (b.len < start.len) return false;
    for (b[0..start.len], start) |x, want| if (want != '?' and x != want) return false;
    return true;
}

fn isMp4(b: []const u8) bool {
    if (b.len < 12 or !eql(u8, b[4..8], "ftyp")) return false;
    const box = std.mem.readInt(u32, b[0..4], .big);
    if (b.len < box or box % 4 != 0) return false;
    var i: usize = 8;
    // The second one is the version of the first.
    while (i < box) : (i += 4) if (i != 12 and eql(u8, b[i..][0..3], "mp4")) return true;
    return false;
}

/// The header that says what a file is called, and whether to show it.
pub fn disposition(a: Allocator, how: []const u8, name: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s}; filename", .{how});
    var ascii = true;
    var token = name.len > 0;
    for (name) |c| {
        if ((c < ' ' or c > '~') and c != '\t') ascii = false;
        if (c <= ' ' or c > '~' or std.mem.findScalar(u8, "()<>@,;:\\\"/[]?=", c) != null) token = false;
    }
    if (!ascii) {
        try out.appendSlice(a, "*=utf-8''");
        for (name) |c| {
            const plain = c > ' ' and c <= '~' and std.mem.findScalar(u8, "()<>@,;:\\\"/[]?=*'%", c) == null;
            if (plain) try out.append(a, c) else try out.print(a, "%{X:0>2}", .{c});
        }
    } else if (token) {
        try out.print(a, "={s}", .{name});
    } else {
        try out.appendSlice(a, "=\"");
        for (name) |c| {
            if (c == '"' or c == '\\') try out.append(a, '\\');
            try out.append(a, c);
        }
        try out.append(a, '"');
    }
    return out.items;
}

fn long(comptime n: usize) []const u8 {
    var out: []const u8 = "";
    for (0..n) |_| out = out ++ "ä";
    return out;
}

test "names of files" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{
        .{ "C:\\photos\\a \"nice\" dog.png", "a \"nice\" dog.png" }, .{ "../../etc/passwd", "passwd" }, .{ "", "file" },                                                   .{ "/", "file" }, .{ ".", "file" },
        .{ "a\nb\x00\x01c", "a b c" },
        .{ "\xff\xfeö", "ö" },
        .{ "  x  ", "x" },                                           .{ "folder/", "folder" },          .{ comptime long(250) ++ ".jpeg", comptime long(195) ++ ".jpeg" },
    }) |x| try t.expectEqualStrings(x[1], try cleanName(a, x[0]));
    try t.expectEqualStrings("inline; filename=dog.png", try disposition(a, "inline", "dog.png"));
    try t.expectEqualStrings("inline; filename=\"a \\\"nice\\\" dog.png\"", try disposition(a, "inline", "a \"nice\" dog.png"));
    try t.expectEqualStrings("attachment; filename*=utf-8''%C3%B6%20%2A.txt", try disposition(a, "attachment", "ö *.txt"));
}

test sniff {
    const t = std.testing;
    try t.expectEqualStrings("text/html; charset=utf-8", sniff("  <html><script>"));
    try t.expectEqualStrings("text/plain; charset=utf-8", sniff("<htmlx>"));
    try t.expectEqualStrings("text/plain; charset=utf-8", sniff(""));
    try t.expectEqualStrings("application/octet-stream", sniff("a\x00b"));
    try t.expectEqualStrings("video/mp4", sniff("\x00\x00\x00\x14ftypisom\x00\x00\x02\x00mp41...."));
    try t.expectEqualStrings("image/webp", sniff("RIFF1234WEBPVP8 "));
}
