//! Only the child owns the SQLite database. Make one snapshot after a clean
//! stop. Restore that snapshot with all sessions intact on every reset.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const http = @import("http.zig");
const guests = @import("guests.zig");
const A = u.A;
const Str = u.Str;
const fmt = u.fmt;
const z = std.fmt.allocPrintSentinel;
const id = struct { id: Str };
const Board = struct {
    name: Str,
    code: Str,
    color: Str,
    lists: []const struct { name: Str, color: Str, cards: []const struct { title: Str, description: Str = "", checklist: []const struct { text: Str, done: bool = false } = &.{} } },
};
pub const Server = struct {
    dir: [:0]const u8,
    pid: c_int = 0,
    owner: Str = "",
    reader: Str = "",
    everybody: Str = "",
    code: Str = "",
    all: []guests.Guest = &.{},
    pub fn prepare(self: *Server, a: A) !void {
        if (self.dir.len < 2 or self.dir[0] != '/') return error.InvalidDirectory;
        const files = try z(a, "{s}/files", .{self.dir}, 0);
        if (c.mkdir(self.dir.ptr, 0o700) != 0 and c.__errno_location().* != c.EEXIST) return error.Directory;
        if (c.mkdir(files.ptr, 0o700) != 0 and c.__errno_location().* != c.EEXIST) return error.Directory;
        try self.remove(a);
        try self.start(a);
        try self.fill(a);
        try self.stop();
        try self.copy(a, "board", "start");
        try self.reset(a);
    }
    fn remove(self: *Server, a: A) !void {
        for ([_]Str{ "", "-shm", "-wal", "-journal" }) |ext| {
            const path = try z(a, "{s}/board.db{s}", .{ self.dir, ext }, 0);
            if (c.unlink(path.ptr) != 0 and c.__errno_location().* != c.ENOENT) return error.Unlink;
        }
    }
    fn copy(self: *Server, a: A, from: Str, to: Str) !void {
        const src = try z(a, "{s}/{s}.db", .{ self.dir, from }, 0);
        const dst = try z(a, "{s}/{s}.db", .{ self.dir, to }, 0);
        const bytes = try u.read(u.gpa, src) orelse return error.NoSnapshot;
        defer u.gpa.free(bytes);
        try u.write(dst, bytes);
    }
    pub fn reset(self: *Server, a: A) !void {
        self.stop() catch |err| if (err != error.UncleanStop) return err; // its files are replaced anyway
        try self.remove(a);
        try self.copy(a, "start", "board");
        try self.start(a);
    }
    fn start(self: *Server, a: A) !void {
        const exe = u.env("DEMO_BOARDIE", "/usr/local/bin/boardie");
        const argv = [_][*c]const u8{ exe, "serve", null };
        const env = [_][*c]const u8{
            "BOARDIE_LISTEN=" ++ http.inside,                                     "BOARDIE_URL=http://" ++ http.inside,
            "BOARDIE_REQUESTS_PER_MINUTE=1000000",                                "BOARDIE_LINK_TITLES=off",
            try z(a, "BOARDIE_DATABASE_URL=sqlite:{s}/board.db", .{self.dir}, 0), try z(a, "BOARDIE_FILES={s}/files", .{self.dir}, 0),
            try z(a, "TMPDIR={s}", .{self.dir}, 0),                               try z(a, "BOARDIE_ASSETS_URL={s}", .{u.env("DEMO_ASSETS_URL", "")}, 0),
            null,
        };
        const pid = c.fork();
        if (pid < 0) return error.Fork;
        if (pid == 0) {
            _ = c.execve(exe, @ptrCast(&argv), @ptrCast(&env));
            c._exit(127);
        }
        self.pid = pid;
        const until = u.millis() + 20000;
        while (u.millis() < until) : (_ = c.usleep(10000)) {
            if (!self.alive()) return error.ChildStopped;
            const resp = (http.Ask{ .path = "/healthz" }).call(a) catch continue;
            if (resp.status == 200) return;
        }
        return error.NoBoardie;
    }
    pub fn alive(self: *Server) bool {
        if (self.pid == 0) return false;
        if (c.waitpid(self.pid, null, c.WNOHANG) == self.pid) {
            self.pid = 0;
            return false;
        }
        return true;
    }
    pub fn stop(self: *Server) !void {
        if (!self.alive()) return;
        if (c.kill(self.pid, c.SIGTERM) != 0) return error.Signal;
        const until = u.millis() + 15000;
        while (self.alive()) {
            if (u.millis() > until) {
                _ = c.kill(self.pid, c.SIGKILL);
                _ = c.waitpid(self.pid, null, 0);
                self.pid = 0;
                return error.UncleanStop;
            }
            _ = c.usleep(10000);
        }
    }
    fn call(self: *Server, a: A, verb: Str, path: Str, body: anytype) !Str {
        const resp = try ask(a, verb, path, body, self.owner, null);
        if (self.owner.len == 0) self.owner = try cookies(a, resp.headers);
        return resp.body;
    }
    fn ask(a: A, verb: Str, path: Str, body: anytype, auth: Str, person: ?usize) !http.Response {
        const req = http.Ask{ .path = try fmt(a, "/api/v1{s}", .{path}), .verb = verb, .auth = auth, .body = if (@TypeOf(body) == @TypeOf(null)) "" else try u.json(a, body), .person = person };
        const resp = try req.call(a);
        if (resp.status >= 300) {
            std.log.err("Boardie returned {d} for {s} {s}", .{ resp.status, verb, path });
            return error.Api;
        }
        return resp;
    }
    fn cookies(a: A, headers: Str) !Str {
        var out: u.Buffer = .empty;
        var it = std.mem.splitSequence(u8, headers, "\r\n");
        while (it.next()) |line| if (std.ascii.eqlIgnoreCase(u.before(line, ':'), "Set-Cookie")) {
            const pair = u.before(u.trim(u.after(line, ':')), ';');
            try out.print(a, "{s}{s}", .{ if (out.items.len == 0) "Cookie: " else "; ", pair });
        };
        if (out.items.len == 0) return error.MissingSession;
        try out.appendSlice(a, "\r\n");
        return out.items;
    }
    fn me(a: A, auth: Str) !Str {
        const resp = try ask(a, "GET", "/session", null, auth, null);
        const info = try u.parse(a, struct { person: std.json.Value }, resp.body);
        const person = try u.json(a, info.person);
        if (!u.has(resp.body, person)) return error.PersonFormat;
        return person;
    }
    pub fn join(self: *Server, a: A, g: *guests.Guest) !void {
        g.joining.lock();
        defer g.joining.unlock();
        if (g.joined) return;
        _ = try self.call(a, "PUT", try fmt(a, "/boards/{s}/people/{s}", .{ self.code, g.id }), .{ .role = "admin" });
        g.joined = true;
    }
    fn fill(self: *Server, a: A) !void {
        const board = try u.parse(a, Board, @embedFile("board.json"));
        self.code = board.code;
        _ = try self.call(a, "POST", "/setup/skip", null);
        _ = try self.call(a, "PATCH", "/me", .{ .name = "Boardie" });
        const agent = try u.parse(a, struct { key: Str }, try self.call(a, "POST", "/agents", .{ .name = "Reader" }));
        self.reader = try fmt(a, "Authorization: Bearer {s}\r\n", .{agent.key});
        const names = try a.alloc(Str, board.lists.len);
        for (board.lists, names) |list, *name| name.* = list.name;
        _ = try self.call(a, "POST", "/boards", .{ .name = board.name, .code = board.code, .color = board.color, .lists = names });
        const made = try u.parse(a, struct { lists: []id }, try self.call(a, "GET", try fmt(a, "/boards/{s}", .{board.code}), null));
        if (made.lists.len != board.lists.len) return error.MissingList;
        for (made.lists, board.lists) |entry, list| {
            _ = try self.call(a, "PATCH", try fmt(a, "/lists/{s}", .{entry.id}), .{ .color = list.color });
            for (list.cards) |card| {
                const created = try u.parse(a, id, try self.call(a, "POST", try fmt(a, "/lists/{s}/cards", .{entry.id}), .{ .title = card.title, .description = card.description }));
                if (card.checklist.len == 0) continue;
                const checklist = try u.parse(a, id, try self.call(a, "POST", try fmt(a, "/cards/{s}/checklists", .{created.id}), .{ .name = "Checklist" }));
                for (card.checklist) |item| {
                    const added = try u.parse(a, id, try self.call(a, "POST", try fmt(a, "/checklists/{s}/items", .{checklist.id}), .{ .text = item.text }));
                    if (item.done) _ = try self.call(a, "PATCH", try fmt(a, "/items/{s}", .{added.id}), .{ .done = true });
                }
            }
        }
        self.everybody = try me(a, self.reader);
        self.all = try a.alloc(guests.Guest, @min(1000, u.number("DEMO_NAMES", 1000)));
        var moods = std.mem.tokenizeScalar(u8, guests.moods, ' ');
        var n: usize = 0;
        while (moods.next()) |mood| {
            var birds = std.mem.tokenizeScalar(u8, guests.birds, ' ');
            while (birds.next()) |bird| {
                if (n == self.all.len) return;
                var scratch = std.heap.ArenaAllocator.init(u.gpa);
                defer scratch.deinit();
                const temp = scratch.allocator();
                const name = try fmt(a, "{s} {s}", .{ mood, bird });
                const result = try ask(temp, "POST", "/people", .{ .name = name }, "", n);
                const auth = try a.dupe(u8, try cookies(temp, result.headers));
                const info = try a.dupe(u8, try me(temp, auth));
                const visitor = try u.parse(a, struct { id: Str, name: Str }, info);
                if (visitor.id.len == 0 or !u.eq(name, visitor.name)) return error.WrongGuest;
                self.all[n] = .{ .id = visitor.id, .name = name, .auth = auth, .me = info };
                n += 1;
            }
        }
    }
};
