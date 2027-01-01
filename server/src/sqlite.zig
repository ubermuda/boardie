//! The few functions of SQLite that the server needs, and how rows become structs.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const rules = @import("rules.zig");
const Request = rules.Request;
const Blob = @import("db.zig").Blob;

const c = struct {
    extern fn sqlite3_open_v2(path: [*:0]const u8, db: *?*Db, flags: c_int, vfs: ?[*:0]const u8) c_int;
    extern fn sqlite3_exec(db: *Db, sql: [*:0]const u8, row: ?*anyopaque, context: ?*anyopaque, message: ?*anyopaque) c_int;
    extern fn sqlite3_prepare_v3(db: *Db, sql: [*]const u8, len: c_int, flags: c_uint, out: *?*Statement, tail: ?*anyopaque) c_int;
    extern fn sqlite3_step(s: *Statement) c_int;
    extern fn sqlite3_finalize(s: *Statement) c_int;
    extern fn sqlite3_close(db: ?*Db) c_int;
    extern fn sqlite3_column_count(s: *Statement) c_int;
    extern fn sqlite3_reset(s: *Statement) c_int;
    extern fn sqlite3_changes(db: *Db) c_int;
    extern fn sqlite3_extended_errcode(db: *Db) c_int;
    extern fn sqlite3_errmsg(db: *Db) [*:0]const u8;
    extern fn sqlite3_bind_null(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_bind_int64(s: *Statement, i: c_int, v: i64) c_int;
    extern fn sqlite3_bind_text(s: *Statement, i: c_int, v: [*]const u8, len: c_int, free: ?*const anyopaque) c_int;
    extern fn sqlite3_bind_blob(s: *Statement, i: c_int, v: [*]const u8, len: c_int, free: ?*const anyopaque) c_int;
    extern fn sqlite3_column_type(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_column_int64(s: *Statement, i: c_int) i64;
    extern fn sqlite3_column_text(s: *Statement, i: c_int) ?[*]const u8;
    extern fn sqlite3_column_bytes(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_create_function_v2(db: *Db, name: [*:0]const u8, args: c_int, flags: c_int, context: ?*anyopaque, f: *const fn (*Context, c_int, [*]*Value) callconv(.c) void, step: ?*anyopaque, final: ?*anyopaque, destroy: ?*anyopaque) c_int;
    extern fn sqlite3_value_type(v: *Value) c_int;
    extern fn sqlite3_hard_heap_limit64(n: i64) i64;
    extern fn sqlite3_memory_used() i64;
    extern fn sqlite3_value_text(v: *Value) ?[*]const u8;
    extern fn sqlite3_value_bytes(v: *Value) c_int;
    extern fn sqlite3_result_text(x: *Context, v: [*]const u8, len: c_int, free: isize) void;
    extern fn sqlite3_result_int(x: *Context, v: c_int) void;
    extern fn sqlite3_result_error_nomem(x: *Context) void;

    const Db = opaque {};
    const Statement = opaque {};
    const Context = opaque {};
    const Value = opaque {};

    const row = 100;
    const done = 101;
    const null_type = 5;
};

pub const Error = Request.Error;

const wrong_address = "the address of a SQLite database is a file, such as sqlite:/data/db/boardie.db";

/// Makes the folder and the file when they aren't there yet, and returns the whole path. Only the
/// user that runs the server may read them. SQLite gives the files beside the database the same
/// permissions.
pub fn prepare(io: Io, a: Allocator, given: []const u8) error{ Closed, OutOfMemory }![:0]const u8 {
    if (given.len == 0 or std.mem.startsWith(u8, given, "//") or std.mem.findScalar(u8, given, '?') != null) {
        std.log.err(wrong_address, .{});
        return error.Closed;
    }
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(given)) |folder| _ = cwd.createDirPathStatus(io, folder, .fromMode(0o700)) catch |e| {
        std.log.err("the folder for the database: {t}", .{e});
        return error.Closed;
    };
    const f = cwd.createFile(io, given, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) }) catch |e| {
        std.log.err("the database: {t}", .{e});
        return error.Closed;
    };
    f.close(io);
    return cwd.realPathFileAlloc(io, given, a) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => {
            std.log.err("the database: {t}", .{e});
            return error.Closed;
        },
    };
}

/// Whether there is a database at a path. Opening it would make one.
pub fn exists(io: Io, path: []const u8) bool {
    const is = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return is.kind == .file and is.size > 0;
}

/// Keeps other servers off the database until this program ends. One that is just stopping gets
/// some time for that.
pub fn claim(io: Io, a: Allocator, path: []const u8, patience: Io.Duration) error{ Closed, OutOfMemory }!void {
    const lock = try std.mem.concat(a, u8, &.{ path, ".lock" });
    // The file stays open, and with it the lock.
    const f = Io.Dir.cwd().createFile(io, lock, .{ .read = true, .truncate = false, .permissions = .fromMode(0o600) }) catch |e| {
        std.log.err("marking the database as in use: {t}", .{e});
        return error.Closed;
    };
    const started: Io.Clock.Timestamp = .now(io, .awake);
    var told = false;
    while (!(f.tryLock(io, .exclusive) catch false)) {
        if (started.untilNow(io).raw.nanoseconds >= patience.nanoseconds) {
            std.log.err("another Boardie server uses this database", .{});
            return error.Closed;
        }
        if (!told) std.log.info("waiting for the other server on this database to stop", .{});
        told = true;
        io.sleep(.fromMilliseconds(100), .awake) catch return error.Closed;
    }
}

pub const Connection = struct {
    db: *c.Db,
    /// Prepared statements by the address of their SQL, which is part of the program.
    statements: std.AutoHashMapUnmanaged(usize, *c.Statement) = .empty,
    gpa: Allocator,

    pub fn open(gpa: Allocator, path: [:0]const u8, write: bool) error{Closed}!Connection {
        var db: ?*c.Db = null;
        // There can be one also when this fails.
        errdefer _ = c.sqlite3_close(db);
        // Reading and writing, creating it, and no locks, as only one thread uses a connection at a time.
        if (c.sqlite3_open_v2(path, &db, 2 | 4 | 0x8000, null) != 0) return error.Closed;
        const settings =
            \\PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;
            \\PRAGMA cache_size=-1000; PRAGMA journal_size_limit=4194304;
        ;
        if (c.sqlite3_exec(db.?, settings, null, null, null) != 0) return error.Closed;
        if (!write and c.sqlite3_exec(db.?, "PRAGMA query_only=ON", null, null, null) != 0) return error.Closed;
        // Text in UTF-8, and the same answer for the same text.
        if (c.sqlite3_create_function_v2(db.?, "fold", 1, 1 | 0x800, null, fold, null, null, null) != 0) return error.Closed;
        if (c.sqlite3_create_function_v2(db.?, "has", 2, 1 | 0x800, null, has, null, null, null) != 0) return error.Closed;
        return .{ .db = db.?, .gpa = gpa };
    }

    /// Opens a file only to look at it, and leaves nothing beside it.
    pub fn openCopy(gpa: Allocator, path: [:0]const u8) error{ Closed, OutOfMemory }!Connection {
        const uri: std.Uri = .{ .scheme = "file", .path = .{ .raw = path }, .query = .{ .raw = "immutable=1" } };
        const at = try std.fmt.allocPrintSentinel(gpa, "{f}", .{uri}, 0);
        defer gpa.free(at);
        var db: ?*c.Db = null;
        errdefer _ = c.sqlite3_close(db);
        // Reading only, and the path is an address.
        if (c.sqlite3_open_v2(at, &db, 1 | 0x40 | 0x8000, null) != 0) return error.Closed;
        return .{ .db = db.?, .gpa = gpa };
    }

    fn failed(self: *Connection, r: *Request) Error {
        return r.internal("{s}", .{c.sqlite3_errmsg(self.db)});
    }

    fn prepare(self: *Connection, r: *Request, comptime sql: [:0]const u8) Error!*c.Statement {
        const slot = try self.statements.getOrPut(self.gpa, @intFromPtr(sql.ptr));
        if (slot.found_existing) return slot.value_ptr.*;
        errdefer _ = self.statements.remove(@intFromPtr(sql.ptr));
        var s: ?*c.Statement = null;
        // Kept for long.
        if (c.sqlite3_prepare_v3(self.db, sql.ptr, sql.len, 1, &s, null) != 0) return self.failed(r);
        slot.value_ptr.* = s.?;
        return s.?;
    }

    /// Text that goes in has to stay until the statement is reset, which it does: it lives as long as the request.
    fn bind(s: *c.Statement, i: c_int, v: anytype) c_int {
        return switch (@TypeOf(v)) {
            i64 => c.sqlite3_bind_int64(s, i, v),
            bool => c.sqlite3_bind_int64(s, i, @intFromBool(v)),
            model.Time => c.sqlite3_bind_int64(s, i, v.us),
            []const u8 => c.sqlite3_bind_text(s, i, v.ptr, @intCast(v.len), null),
            Blob => c.sqlite3_bind_blob(s, i, v.bytes.ptr, @intCast(v.bytes.len), null),
            model.Raw => bind(s, i, v.text),
            ?[]const u8, ?model.Time, ?Blob, ?model.Raw => if (v) |x| bind(s, i, x) else c.sqlite3_bind_null(s, i),
            else => |T| @compileError("can't save " ++ @typeName(T)),
        };
    }

    fn start(self: *Connection, r: *Request, comptime sql: [:0]const u8, args: anytype) Error!*c.Statement {
        const s = try self.prepare(r, sql);
        inline for (args, 1..) |v, i| if (bind(s, i, v) != 0) return self.failed(r);
        return s;
    }

    /// Runs several statements that take nothing and return nothing.
    pub fn script(self: *Connection, r: *Request, sql: [:0]const u8) Error!void {
        if (c.sqlite3_exec(self.db, sql, null, null, null) != 0) return self.failed(r);
    }

    /// Runs a statement and returns how many rows it changed.
    pub fn run(self: *Connection, r: *Request, comptime sql: [:0]const u8, args: anytype) Error!usize {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        if (c.sqlite3_step(s) != c.done) return self.failed(r);
        return @intCast(c.sqlite3_changes(self.db));
    }

    /// Runs SQL that isn't part of the program. All values are text, or nothing.
    pub fn texts(self: *Connection, r: *Request, sql: [:0]const u8, args: []const ?[:0]const u8) Error![]const []const ?[:0]const u8 {
        var made: ?*c.Statement = null;
        if (c.sqlite3_prepare_v3(self.db, sql.ptr, @intCast(sql.len), 0, &made, null) != 0) return self.failed(r);
        const s = made.?;
        defer _ = c.sqlite3_finalize(s);
        for (args, 1..) |x, i| {
            const status = if (x) |v| c.sqlite3_bind_text(s, @intCast(i), v.ptr, @intCast(v.len), null) else c.sqlite3_bind_null(s, @intCast(i));
            if (status != 0) return self.failed(r);
        }
        var out: std.ArrayList([]const ?[:0]const u8) = .empty;
        while (true) switch (c.sqlite3_step(s)) {
            c.row => {
                const cells = try r.a.alloc(?[:0]const u8, @intCast(c.sqlite3_column_count(s)));
                for (cells, 0..) |*x, j| {
                    const col: c_int = @intCast(j);
                    x.* = null;
                    if (c.sqlite3_column_type(s, col) == c.null_type) continue;
                    const text = c.sqlite3_column_text(s, col) orelse return error.OutOfMemory;
                    x.* = try r.a.dupeSentinel(u8, text[0..@intCast(c.sqlite3_column_bytes(s, col))], 0);
                }
                try out.append(r.a, cells);
            },
            c.done => return out.items,
            else => return self.failed(r),
        };
    }

    pub fn close(self: *Connection) void {
        var it = self.statements.valueIterator();
        while (it.next()) |s| _ = c.sqlite3_finalize(s.*);
        self.statements.deinit(self.gpa);
        _ = c.sqlite3_close(self.db);
    }

    /// Adds a row about something that may be there already.
    pub fn insert(self: *Connection, r: *Request, comptime what: []const u8, comptime sql: [:0]const u8, args: anytype) Error!void {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        if (c.sqlite3_step(s) == c.done) return;
        return switch (c.sqlite3_extended_errcode(self.db)) {
            1555, 2067 => r.fail(409, "That " ++ what ++ " already exists.", .{}),
            else => self.failed(r),
        };
    }

    pub fn all(self: *Connection, r: *Request, comptime T: type, comptime sql: [:0]const u8, args: anytype) Error![]T {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        var out: std.ArrayList(T) = .empty;
        while (true) switch (c.sqlite3_step(s)) {
            c.row => {
                var i: c_int = 0;
                try out.append(r.a, try column(r.a, T, s, &i));
            },
            c.done => return out.items,
            else => return self.failed(r),
        };
    }

    pub fn maybe(self: *Connection, r: *Request, comptime T: type, comptime sql: [:0]const u8, args: anytype) Error!?T {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        switch (c.sqlite3_step(s)) {
            c.row => {
                var i: c_int = 0;
                return try column(r.a, T, s, &i);
            },
            c.done => return null,
            else => return self.failed(r),
        }
    }
};

/// Reads the next column, or the next few for a struct.
fn column(a: Allocator, comptime T: type, s: *c.Statement, i: *c_int) Allocator.Error!T {
    switch (T) {
        i64 => {
            defer i.* += 1;
            return c.sqlite3_column_int64(s, i.*);
        },
        bool => return try column(a, i64, s, i) != 0,
        model.Time => return .{ .us = try column(a, i64, s, i) },
        model.Raw => return .{ .text = try column(a, []const u8, s, i) },
        []const u8 => {
            defer i.* += 1;
            // There is also no text when the memory for it runs out. That must not look like an empty one,
            // because it could be saved.
            if (c.sqlite3_column_type(s, i.*) == c.null_type) return "";
            const p = c.sqlite3_column_text(s, i.*) orelse return error.OutOfMemory;
            return a.dupe(u8, p[0..@intCast(c.sqlite3_column_bytes(s, i.*))]);
        },
        Blob => return .{ .bytes = try column(a, []const u8, s, i) },
        // No text and empty text are the same.
        ?[]const u8 => {
            const t = try column(a, []const u8, s, i);
            return if (t.len > 0) t else null;
        },
        ?model.Time, ?bool, ?model.Raw => {
            if (c.sqlite3_column_type(s, i.*) == c.null_type) {
                i.* += 1;
                return null;
            }
            return try column(a, @typeInfo(T).optional.child, s, i);
        },
        ?model.ActorRef => {
            if (c.sqlite3_column_type(s, i.*) == c.null_type) {
                i.* += @typeInfo(model.ActorRef).@"struct".field_names.len;
                return null;
            }
            return try column(a, model.ActorRef, s, i);
        },
        else => {
            // What isn't known is the first, which allows the least.
            if (@typeInfo(T) == .@"enum") return std.meta.stringToEnum(T, try column(a, []const u8, s, i)) orelse @fromBackingInt(0);
            const info = @typeInfo(T).@"struct";
            var out: T = undefined;
            inline for (info.field_names, info.field_types) |name, F| @field(out, name) = try column(a, F, s, i);
            return out;
        },
    }
}

/// Text in small letters, for searching.
fn fold(x: *c.Context, _: c_int, args: [*]*c.Value) callconv(.c) void {
    if (c.sqlite3_value_type(args[0]) == c.null_type) return c.sqlite3_result_text(x, "", 0, 0);
    const p = c.sqlite3_value_text(args[0]) orelse return c.sqlite3_result_error_nomem(x);
    const text = p[0..@intCast(c.sqlite3_value_bytes(args[0]))];
    var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena.deinit();
    const out = rules.lower(arena.allocator(), text) catch return c.sqlite3_result_error_nomem(x);
    // SQLite makes its own copy.
    c.sqlite3_result_text(x, out.ptr, @intCast(out.len), -1);
}

/// Whether a text has a word that is in small letters: instr(fold(text), word) > 0, and many times faster.
fn has(x: *c.Context, _: c_int, args: [*]*c.Value) callconv(.c) void {
    if (c.sqlite3_value_type(args[0]) == c.null_type) return c.sqlite3_result_int(x, 0);
    const p = c.sqlite3_value_text(args[0]) orelse return c.sqlite3_result_error_nomem(x);
    const text = p[0..@intCast(c.sqlite3_value_bytes(args[0]))];
    const q = c.sqlite3_value_text(args[1]) orelse return c.sqlite3_result_error_nomem(x);
    const word = q[0..@intCast(c.sqlite3_value_bytes(args[1]))];
    const yes = rules.has(std.heap.smp_allocator, text, word) catch return c.sqlite3_result_error_nomem(x);
    c.sqlite3_result_int(x, @intFromBool(yes));
}

test "text when there is no memory for it" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var r: Request = .{ .io = t.io, .a = arena.allocator() };
    var db: Connection = try .open(t.allocator, ":memory:", true);
    defer db.close();
    // So that it takes memory to read text.
    try db.script(&r, "PRAGMA encoding = 'UTF-16le'; CREATE TABLE x AS SELECT hex(zeroblob(500000)) AS y");
    try t.expectEqualStrings("", (try db.maybe(&r, []const u8, "SELECT NULL", .{})).?);
    try t.expectEqualStrings("", (try db.maybe(&r, []const u8, "SELECT x''", .{})).?);
    try t.expectEqualStrings("", (try db.maybe(&r, []const u8, "SELECT fold(NULL)", .{})).?);
    try t.expectEqualStrings("a", (try db.maybe(&r, []const u8, "SELECT fold('A')", .{})).?);
    try t.expectEqual(1_000_000, (try db.maybe(&r, []const u8, "SELECT y FROM x", .{})).?.len);
    // Enough to find the row, which is 2 MB.
    _ = c.sqlite3_hard_heap_limit64(c.sqlite3_memory_used() + 3_000_000);
    defer _ = c.sqlite3_hard_heap_limit64(0);
    try t.expectError(error.OutOfMemory, db.maybe(&r, []const u8, "SELECT y FROM x", .{}));
    try t.expectError(error.OutOfMemory, db.all(&r, ?[]const u8, "SELECT y FROM x ", .{}));
}

test "a connection that can't be set up" {
    const t = std.testing;
    const before = c.sqlite3_memory_used();
    for (0..10) |_| {
        try t.expectError(error.Closed, Connection.open(t.allocator, "/", true));
        try t.expectError(error.Closed, Connection.openCopy(t.allocator, "/nothing/here"));
    }
    try t.expectEqual(before, c.sqlite3_memory_used());
}
