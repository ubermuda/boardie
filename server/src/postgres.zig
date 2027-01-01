//! PostgreSQL through its own C library, libpq. It is only loaded when a PostgreSQL database is
//! used, so an install with SQLite doesn't need it.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const rules = @import("rules.zig");
const live = @import("live.zig");
const Blob = @import("db.zig").Blob;
const Request = rules.Request;
const Error = Request.Error;

const Conn = opaque {};
const Result = opaque {};
const Notice = extern struct { channel: [*:0]const u8, from: c_int, text: [*:0]const u8 };

/// The functions of the library, by their names.
const Library = struct {
    PQconnectdb: *const fn ([*:0]const u8) callconv(.c) ?*Conn,
    PQstatus: *const fn (*Conn) callconv(.c) c_int,
    PQtransactionStatus: *const fn (*Conn) callconv(.c) c_int,
    PQreset: *const fn (*Conn) callconv(.c) void,
    PQfinish: *const fn (*Conn) callconv(.c) void,
    PQerrorMessage: *const fn (*Conn) callconv(.c) [*:0]const u8,
    PQprepare: *const fn (*Conn, [*:0]const u8, [*:0]const u8, c_int, ?*const anyopaque) callconv(.c) ?*Result,
    PQexecPrepared: *const fn (*Conn, [*:0]const u8, c_int, [*]const ?[*]const u8, [*]const c_int, [*]const c_int, c_int) callconv(.c) ?*Result,
    PQsendQueryPrepared: *const fn (*Conn, [*:0]const u8, c_int, [*]const ?[*]const u8, [*]const c_int, [*]const c_int, c_int) callconv(.c) c_int,
    PQsetSingleRowMode: *const fn (*Conn) callconv(.c) c_int,
    PQgetResult: *const fn (*Conn) callconv(.c) ?*Result,
    PQexecParams: *const fn (*Conn, [*:0]const u8, c_int, ?*const anyopaque, [*]const ?[*:0]const u8, ?*const anyopaque, ?*const anyopaque, c_int) callconv(.c) ?*Result,
    PQnfields: *const fn (*Result) callconv(.c) c_int,
    PQexec: *const fn (*Conn, [*:0]const u8) callconv(.c) ?*Result,
    PQresultStatus: *const fn (?*Result) callconv(.c) c_int,
    PQresultErrorField: *const fn (?*Result, c_int) callconv(.c) ?[*:0]const u8,
    PQntuples: *const fn (*Result) callconv(.c) c_int,
    PQcmdStatus: *const fn (*Result) callconv(.c) [*:0]const u8,
    PQcmdTuples: *const fn (*Result) callconv(.c) [*:0]const u8,
    PQftype: *const fn (*Result, c_int) callconv(.c) c_uint,
    PQgetvalue: *const fn (*Result, c_int, c_int) callconv(.c) [*]const u8,
    PQgetlength: *const fn (*Result, c_int, c_int) callconv(.c) c_int,
    PQgetisnull: *const fn (*Result, c_int, c_int) callconv(.c) c_int,
    PQbackendPID: *const fn (*Conn) callconv(.c) c_int,
    PQsocket: *const fn (*Conn) callconv(.c) c_int,
    PQconsumeInput: *const fn (*Conn) callconv(.c) c_int,
    PQnotifies: *const fn (*Conn) callconv(.c) ?*Notice,
    PQfreemem: *const fn (?*anyopaque) callconv(.c) void,
    PQclear: *const fn (?*Result) callconv(.c) void,
};

var pq: Library = undefined;

/// Gives a database that starts along with the server time to get ready.
pub fn wait(io: std.Io, url: [:0]const u8) error{Closed}!void {
    for (0..60) |i| {
        const conn = pq.PQconnectdb(url) orelse return error.Closed;
        defer pq.PQfinish(conn);
        if (pq.PQstatus(conn) == ok) return;
        const why = std.mem.span(pq.PQerrorMessage(conn));
        // Any other answer, such as a wrong password, is final.
        const answered = std.mem.find(u8, why, "FATAL") != null and std.mem.find(u8, why, "starting up") == null;
        if (answered or i == 59) {
            std.log.err("the database doesn’t answer: {s}", .{why});
            return error.Closed;
        }
        io.sleep(.fromMilliseconds(500), .awake) catch return error.Closed;
    }
}

/// Loads the library. Called once, before the first connection.
pub fn load() error{NoLibrary}!void {
    var lib = for ([_][]const u8{ "libpq.so.5", "libpq.5.dylib", "/opt/homebrew/opt/libpq/lib/libpq.5.dylib" }) |name| {
        break std.DynLib.open(name) catch continue;
    } else {
        std.log.err("PostgreSQL needs the library libpq, version 5. It is the package libpq5 on Debian, and libpq on Alpine.", .{});
        return error.NoLibrary;
    };
    // It stays open.
    const info = @typeInfo(Library).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        @field(pq, name) = lib.lookup(F, name ++ "") orelse {
            std.log.err("the library libpq has no {s}", .{name});
            return error.NoLibrary;
        };
    }
}

const ok = 0;
const idle = 0;
const command_ok = 1;
const tuples_ok = 2;
const one_row = 9;

/// The numbers that PostgreSQL has for types.
const oid = struct {
    const json = 114;
    const uuid = 2950;
    const jsonb = 3802;
};

/// Microseconds from 1970 to 2000, where PostgreSQL starts to count.
const y2k = 946_684_800_000_000;

pub const Connection = struct {
    conn: *Conn,
    gpa: Allocator,
    /// Statements that were prepared, by the address of their SQL, which is part of the program.
    prepared: std.AutoHashMapUnmanaged(usize, void) = .empty,
    /// What PostgreSQL calls this connection. Another thread asks for it, while it may be made again.
    pid: std.atomic.Value(c_int) = .init(0),

    pub fn open(gpa: Allocator, url: [:0]const u8) error{Closed}!Connection {
        const conn = pq.PQconnectdb(url) orelse return error.Closed;
        if (pq.PQstatus(conn) != ok) {
            // What it says has no password in it.
            std.log.err("connecting to PostgreSQL: {s}", .{pq.PQerrorMessage(conn)});
            pq.PQfinish(conn);
            return error.Closed;
        }
        var self: Connection = .{ .conn = conn, .gpa = gpa };
        self.settle();
        return self;
    }

    fn settle(self: *Connection) void {
        self.pid.store(pq.PQbackendPID(self.conn), .release);
        // Compiling a query takes far longer than any of them runs, and search was 10 times slower with it.
        pq.PQclear(pq.PQexec(self.conn, "SET client_encoding TO 'UTF8'; SET client_min_messages TO warning; SET jit TO off"));
    }

    /// Hears what other servers on the same database say, until the connection is lost.
    pub fn listen(self: *Connection, r: *Request, writer: *const Connection, hub: *live.Hub) Error!void {
        try self.script(r, "LISTEN events");
        // Something may have been missed while nobody listened.
        hub.look(r.io);
        while (true) {
            var on = [_]std.posix.pollfd{.{ .fd = pq.PQsocket(self.conn), .events = std.posix.POLL.IN, .revents = 0 }};
            _ = std.posix.poll(&on, -1) catch return self.failed(r);
            if (pq.PQconsumeInput(self.conn) != 1) return self.failed(r);
            while (pq.PQnotifies(self.conn)) |n| {
                defer pq.PQfreemem(n);
                // This server told its own followers already.
                if (n.from == writer.pid.load(.acquire)) continue;
                const owner, const number = std.mem.cutScalar(u8, std.mem.span(n.text), ' ') orelse continue;
                // Without an owner, access may have ended for somebody.
                if (owner.len == 0) {
                    hub.recheck(r.io);
                    continue;
                }
                const seq = std.fmt.parseInt(i64, number, 10) catch continue;
                hub.tell(r.io, try .make(hub.gpa, .{ .owner = owner, .seq = seq }, ""));
            }
        }
    }

    pub fn close(self: *Connection) void {
        pq.PQfinish(self.conn);
    }

    /// Starts a transaction. A connection that was lost in the meantime is made again: nothing
    /// was asked of it yet, so nothing is done twice.
    pub fn begin(self: *Connection, r: *Request, comptime sql: [:0]const u8) Error!void {
        for (0..2) |_| {
            if (pq.PQstatus(self.conn) == ok) {
                if (pq.PQtransactionStatus(self.conn) != idle) pq.PQclear(pq.PQexec(self.conn, "ROLLBACK"));
                const result = pq.PQexec(self.conn, sql);
                defer pq.PQclear(result);
                if (pq.PQresultStatus(result) == command_ok) return;
            }
            self.prepared.clearRetainingCapacity();
            pq.PQreset(self.conn);
            self.settle();
        }
        return self.failed(r);
    }

    pub fn end(self: *Connection, r: *Request, comptime sql: [:0]const u8) Error!void {
        const result = pq.PQexec(self.conn, sql);
        defer pq.PQclear(result);
        if (pq.PQresultStatus(result) != command_ok) return self.failed(r);
        // Committing after a mistake undoes everything, and only says so here.
        if (!std.mem.eql(u8, std.mem.span(pq.PQcmdStatus(result.?)), sql)) return r.internal("PostgreSQL didn't save a change", .{});
    }

    fn failed(self: *Connection, r: *Request) Error {
        return r.internal("{s}", .{pq.PQerrorMessage(self.conn)});
    }

    /// What a mistake means for whoever asked.
    fn wrong(self: *Connection, r: *Request, result: ?*Result, comptime what: []const u8) Error {
        const state = std.mem.span(pq.PQresultErrorField(result, 'C') orelse "");
        if (what.len > 0 and std.mem.eql(u8, state, "23505")) return r.fail(409, "That " ++ what ++ " already exists.", .{});
        // Not an ID where there has to be one.
        if (std.mem.eql(u8, state, "22P02")) return r.fail(422, "That is not a valid ID.", .{});
        return self.failed(r);
    }

    const Value = struct { p: ?[*]const u8, len: c_int = 0, binary: c_int = 0 };

    /// Most values go as text, and PostgreSQL finds out itself what they are.
    fn bind(r: *Request, v: anytype) Error!Value {
        return switch (@TypeOf(v)) {
            i64 => .{ .p = (try std.fmt.allocPrintSentinel(r.a, "{d}", .{v}, 0)).ptr },
            bool => .{ .p = if (v) "t" else "f" },
            model.Time => {
                var b: [27]u8 = undefined;
                return .{ .p = (try r.a.dupeSentinel(u8, v.text(&b), 0)).ptr };
            },
            []const u8 => {
                if (std.mem.findScalar(u8, v, 0) != null) return r.fail(422, "That contains characters that can’t be saved.", .{});
                return .{ .p = (try r.a.dupeSentinel(u8, v, 0)).ptr };
            },
            Blob => .{ .p = if (v.bytes.len > 0) v.bytes.ptr else "", .len = @intCast(v.bytes.len), .binary = 1 },
            model.Raw => try bind(r, v.text),
            ?[]const u8, ?model.Time, ?Blob, ?model.Raw => if (v) |x| try bind(r, x) else .{ .p = null },
            else => |T| @compileError("can't save " ++ @typeName(T)),
        };
    }

    /// A statement with its values.
    fn Asked(comptime n: usize) type {
        return struct { name: [24:0]u8, values: [n + 1]?[*]const u8, lengths: [n + 1]c_int, formats: [n + 1]c_int };
    }

    fn prepare(self: *Connection, r: *Request, comptime sql: [:0]const u8, args: anytype) Error!Asked(args.len) {
        var out: Asked(args.len) = undefined;
        const name = std.fmt.bufPrintSentinel(&out.name, "s{x}", .{@intFromPtr(sql.ptr)}, 0) catch unreachable;
        if (!self.prepared.contains(@intFromPtr(sql.ptr))) {
            // First, because PostgreSQL refuses to prepare the same one again.
            try self.prepared.ensureUnusedCapacity(self.gpa, 1);
            const result = pq.PQprepare(self.conn, name, sql, 0, null);
            defer pq.PQclear(result);
            if (pq.PQresultStatus(result) != command_ok) return self.wrong(r, result, "");
            self.prepared.putAssumeCapacity(@intFromPtr(sql.ptr), {});
        }
        inline for (args, 0..) |v, i| {
            const x = try bind(r, v);
            out.values[i], out.lengths[i], out.formats[i] = .{ x.p, x.len, x.binary };
        }
        return out;
    }

    /// For one row at most.
    fn query(self: *Connection, r: *Request, comptime what: []const u8, comptime sql: [:0]const u8, args: anytype) Error!*Result {
        const x = try self.prepare(r, sql, args);
        // Answers come in binary.
        const result = pq.PQexecPrepared(self.conn, &x.name, args.len, &x.values, &x.lengths, &x.formats, 1);
        errdefer pq.PQclear(result);
        return switch (pq.PQresultStatus(result)) {
            command_ok, tuples_ok => result.?,
            else => self.wrong(r, result, what),
        };
    }

    /// Runs several statements that take nothing and return nothing.
    pub fn script(self: *Connection, r: *Request, sql: [:0]const u8) Error!void {
        const result = pq.PQexec(self.conn, sql);
        defer pq.PQclear(result);
        return switch (pq.PQresultStatus(result)) {
            command_ok, tuples_ok => {},
            else => self.failed(r),
        };
    }

    pub fn run(self: *Connection, r: *Request, comptime sql: [:0]const u8, args: anytype) Error!usize {
        const result = try self.query(r, "", sql, args);
        defer pq.PQclear(result);
        return std.fmt.parseInt(usize, std.mem.span(pq.PQcmdTuples(result)), 10) catch 0;
    }

    /// Runs SQL that isn't part of the program. All values are text, or nothing.
    pub fn texts(self: *Connection, r: *Request, sql: [:0]const u8, args: []const ?[:0]const u8) Error![]const []const ?[:0]const u8 {
        const values = try r.a.alloc(?[*:0]const u8, args.len);
        for (values, args) |*v, x| v.* = if (x) |s| s.ptr else null;
        const result = pq.PQexecParams(self.conn, sql, @intCast(args.len), null, values.ptr, null, null, 0);
        defer pq.PQclear(result);
        switch (pq.PQresultStatus(result)) {
            command_ok, tuples_ok => {},
            else => return self.failed(r),
        }
        const columns: usize = @intCast(pq.PQnfields(result.?));
        const out = try r.a.alloc([]const ?[:0]const u8, @intCast(pq.PQntuples(result.?)));
        for (out, 0..) |*row, i| {
            const cells = try r.a.alloc(?[:0]const u8, columns);
            for (cells, 0..) |*x, j| {
                const at, const col = .{ @as(c_int, @intCast(i)), @as(c_int, @intCast(j)) };
                x.* = if (pq.PQgetisnull(result.?, at, col) != 0) null else try r.a.dupeSentinel(u8, pq.PQgetvalue(result.?, at, col)[0..@intCast(pq.PQgetlength(result.?, at, col))], 0);
            }
            row.* = cells;
        }
        return out;
    }

    pub fn insert(self: *Connection, r: *Request, comptime what: []const u8, comptime sql: [:0]const u8, args: anytype) Error!void {
        pq.PQclear(try self.query(r, what, sql, args));
    }

    /// The rows come one by one. Otherwise the library takes memory for all of them, which nothing counts.
    pub fn all(self: *Connection, r: *Request, comptime T: type, comptime sql: [:0]const u8, args: anytype) Error![]T {
        const x = try self.prepare(r, sql, args);
        if (pq.PQsendQueryPrepared(self.conn, &x.name, args.len, &x.values, &x.lengths, &x.formats, 1) != 1) return self.failed(r);
        // Nothing else can be asked before the end of the answer.
        defer while (pq.PQgetResult(self.conn)) |rest| pq.PQclear(rest);
        if (pq.PQsetSingleRowMode(self.conn) != 1) return self.failed(r);
        var out: std.ArrayList(T) = .empty;
        while (pq.PQgetResult(self.conn)) |result| {
            defer pq.PQclear(result);
            switch (pq.PQresultStatus(result)) {
                one_row => {
                    var row: Row = .{ .result = result, .row = 0 };
                    try out.append(r.a, try row.next(r.a, T));
                },
                // After the last one.
                tuples_ok => {},
                else => return self.wrong(r, result, ""),
            }
        }
        return out.items;
    }

    pub fn maybe(self: *Connection, r: *Request, comptime T: type, comptime sql: [:0]const u8, args: anytype) Error!?T {
        const result = try self.query(r, "", sql, args);
        defer pq.PQclear(result);
        if (pq.PQntuples(result) == 0) return null;
        var row: Row = .{ .result = result, .row = 0 };
        return try row.next(r.a, T);
    }
};

const Row = struct {
    result: *Result,
    row: c_int,
    column: c_int = 0,

    fn bytes(self: *Row) []const u8 {
        defer self.column += 1;
        return pq.PQgetvalue(self.result, self.row, self.column)[0..@intCast(pq.PQgetlength(self.result, self.row, self.column))];
    }

    /// Reads the next column, or the next few for a struct.
    fn next(self: *Row, a: Allocator, comptime T: type) Allocator.Error!T {
        switch (T) {
            i64 => {
                const b = self.bytes();
                return switch (b.len) {
                    2 => std.mem.readInt(i16, b[0..2], .big),
                    4 => std.mem.readInt(i32, b[0..4], .big),
                    8 => std.mem.readInt(i64, b[0..8], .big),
                    else => 0,
                };
            },
            bool => {
                const b = self.bytes();
                return b.len == 1 and b[0] != 0;
            },
            model.Time => return .{ .us = try self.next(a, i64) + y2k },
            model.Raw => return .{ .text = try self.next(a, []const u8) },
            Blob => return .{ .bytes = try self.next(a, []const u8) },
            []const u8 => {
                const kind = pq.PQftype(self.result, self.column);
                const b = self.bytes();
                if (kind == oid.uuid and b.len == 16) return rules.hyphens(a, b[0..16].*);
                // The first byte is the version of the format.
                return a.dupe(u8, if (kind == oid.jsonb and b.len > 0) b[1..] else b);
            },
            // No text and empty text are the same.
            ?[]const u8 => {
                const t = try self.next(a, []const u8);
                return if (t.len > 0) t else null;
            },
            ?model.Time, ?bool, ?model.Raw => {
                if (pq.PQgetisnull(self.result, self.row, self.column) != 0) {
                    self.column += 1;
                    return null;
                }
                return try self.next(a, @typeInfo(T).optional.child);
            },
            ?model.ActorRef => {
                if (pq.PQgetisnull(self.result, self.row, self.column) != 0) {
                    self.column += @typeInfo(model.ActorRef).@"struct".field_names.len;
                    return null;
                }
                return try self.next(a, model.ActorRef);
            },
            else => {
                // What isn't known is the first, which allows the least.
                if (@typeInfo(T) == .@"enum") return std.meta.stringToEnum(T, try self.next(a, []const u8)) orelse @fromBackingInt(0);
                const info = @typeInfo(T).@"struct";
                var out: T = undefined;
                inline for (info.field_names, info.field_types) |name, F| @field(out, name) = try self.next(a, F);
                return out;
            },
        }
    }
};
