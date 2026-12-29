//! Boardie's server in Zig, for the same databases, API, and web app as the Go server. An
//! experiment, see ../../README.md. This is where the program starts, with its commands.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const main_app = @import("main.zig");
const App = main_app.App;
const build = @import("build_options");
const Config = @import("config.zig").Config;
const Request = @import("rules.zig").Request;
const sqlite = @import("sqlite.zig");
const copy = @import("copy.zig");
const beta = @import("beta.zig");
const apart = @import("outside").apart;

pub const panic = std.debug.FullPanic(apart.crash);

pub const std_options: std.Options = .{
    // Otherwise each thread, so each connection, holds 256 KB for showing where a crash was.
    .signal_stack_size = null,
    // Also in a fast build.
    .log_level = .info,
};

const usage =
    \\Usage: boardie [command]
    \\
    \\  serve            run the server (default)
    \\  reset-password [email]
    \\                   print a link to choose a new password, for the owner or whoever has that email
    \\  add-team <name>  print a link for the owner of a new team, with BOARDIE_TEAMS=true
    \\  delete-team <email or ID>
    \\                   see who is on a team, with BOARDIE_TEAMS=true. With --yes, delete it for good,
    \\                   with all of its people, boards, and files
    \\  pause-team <email> [message]
    \\                   keep a team out until it is resumed. The email is of anybody on it, and all
    \\                   of them see the message
    \\  resume-team <email>
    \\                   let a paused team in again
    \\  seats [number]   for a hosted beta with BOARDIE_TEAMS=true: see how many people can be on the
    \\                   server, or change that: 150, +50 for that many more, or none for no limit
    \\  copy <address>   fill an empty database with everything from another one
    \\  backup           write a copy of a SQLite database to standard output
    \\  restore          replace a SQLite database with a copy from standard input
    \\  assets           write the files for BOARDIE_ASSETS_URL to standard output, as a tar
    \\  health           check that a running server answers
    \\  version          print the version
    \\
    \\Settings come from the environment. BOARDIE_URL and BOARDIE_DATABASE_URL are required.
    \\
;

extern "c" fn setlocale(category: c_int, name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn sigwait(set: *const std.posix.sigset_t, signal: *c_int) c_int;

const Program = struct {
    io: Io,
    a: Allocator,
    gpa: Allocator,
    env: *const std.process.Environ.Map,

    fn say(p: Program, comptime format: []const u8, args: anytype) !void {
        try Io.File.stdout().writeStreamingAll(p.io, try std.fmt.allocPrint(p.a, format, args));
    }

    /// Ends a command that can't be done, with why.
    fn fail(comptime format: []const u8, args: anytype) error{Said} {
        std.log.err(format, args);
        return error.Said;
    }

    fn settings(p: Program) !Config {
        return .load(p.a, p.env);
    }

    fn serve(p: Program) !void {
        // Only the main thread hears that it has to stop, so this comes before the others start.
        var signals = std.posix.sigemptyset();
        std.posix.sigaddset(&signals, .TERM);
        std.posix.sigaddset(&signals, .INT);
        std.posix.sigprocmask(std.posix.SIG.BLOCK, &signals, null);

        const config = try p.settings();
        // Longer than a server takes to stop.
        if (!build.testing) if (std.mem.cutPrefix(u8, config.database, "sqlite:")) |path| try sqlite.claim(p.io, p.a, try sqlite.prepare(p.io, p.a, path), .fromSeconds(20));
        const app = try App.init(p.a, p.gpa, p.io, config, p.env);
        var all: Io.Group = .init;
        try app.serve(&all);
        std.log.info("ready at {s}, listening on {s}, version {s}", .{ config.url, config.listen, build.version });
        var signal: c_int = 0;
        _ = sigwait(&signals, &signal);
        app.stop();
    }

    fn resetPassword(p: Program, args: []const [:0]const u8) !void {
        if (args.len > 1) return fail("give one email address, or none for the owner", .{});
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        const who = app.access.whose(&r, if (args.len > 0) args[0] else "") catch |e| return p.told(&r, e);
        const link = app.access.resetLink(&r, app.config.url, who) catch |e| return p.told(&r, e);
        try p.say("Open this link to choose a new password. It works once, for one hour.\n\n{s}\n", .{link});
    }

    fn addTeam(p: Program, args: []const [:0]const u8) !void {
        if (args.len == 0) return fail("give the name of the person who gets the link, such as: boardie add-team Linda", .{});
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        const made = app.access.addTeam(&r, try std.mem.join(p.a, " ", args)) catch |e| return p.told(&r, e);
        try p.say("Send this link to {s}. It works once, for 7 days, and makes them the owner of a new team.\n\n{s}/join/{s}\n", .{ made.person.ref.name, app.config.url, made.code.? });
    }

    fn deleteTeam(p: Program, args: []const [:0]const u8) !void {
        var yes = false;
        var which: ?[]const u8 = null;
        for (args) |x| {
            const again = if (std.mem.eql(u8, x, "--yes")) yes else which != null;
            if (again) which = null;
            if (again) break;
            if (std.mem.eql(u8, x, "--yes")) yes = true else which = x;
        }
        const name = which orelse return fail("give the email address of somebody on the team, or the ID of the team, such as: boardie delete-team linda@example.com", .{});
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        const id, const people = app.access.whoIsOn(&r, name) catch |e| return p.told(&r, e);
        try p.say("Team {s}\n\n", .{id});
        for (people) |x| {
            try p.say("  {s}{s}{s}{s}{s}{s}\n", .{
                try plain(p.a, x.ref.name),
                if (x.email.len > 0) " <" else "",
                try plain(p.a, x.email),
                if (x.email.len > 0) ">" else "",
                if (x.owns()) ", the owner" else "",
                if (x.invited()) ", hasn’t come in yet" else "",
            });
        }
        if (!yes) return p.say("\nNothing was deleted. Add --yes to delete these people and all of their boards and files. There is no way back, except a backup.\n", .{});
        app.access.deleteTeam(&r, id) catch |e| return p.told(&r, e);
        app.attachments.deleteTeam(&r, id) catch std.log.err("deleting the files of a team failed, so they go in the trash first", .{});
        try p.say("\nThe team is deleted, with all of its boards and files.\n", .{});
    }

    /// Leaves out what a terminal acts on instead of showing it, because anybody chooses their own name, and
    /// could hide who else is on the team.
    fn plain(a: Allocator, s: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var it = (std.unicode.Utf8View.init(s) catch return "").iterator();
        while (it.nextCodepointSlice()) |x| switch (std.unicode.utf8Decode(x) catch unreachable) {
            0...0x1f, 0x7f...0x9f, 0x061c, 0x200e, 0x200f, 0x2028...0x202e, 0x2066...0x2069 => {},
            else => try out.appendSlice(a, x),
        };
        return out.items;
    }

    const of_whom = "give the email address of somebody on the team, such as: boardie ";

    fn pauseTeam(p: Program, args: []const [:0]const u8) !void {
        if (args.len == 0) return fail(of_whom ++ "pause-team linda@example.com", .{});
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        const team = app.access.teamOf(&r, args[0]) catch |e| return p.told(&r, e);
        app.access.pauseTeam(&r, team, try std.mem.join(p.a, " ", args[1..])) catch |e| return p.told(&r, e);
        try p.say("The team of {s} is paused. Let them in again with: boardie resume-team {s}\n", .{ args[0], args[0] });
    }

    fn resumeTeam(p: Program, args: []const [:0]const u8) !void {
        if (args.len != 1) return fail(of_whom ++ "resume-team linda@example.com", .{});
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        const team = app.access.teamOf(&r, args[0]) catch |e| return p.told(&r, e);
        app.access.resumeTeam(&r, team) catch |e| return p.told(&r, e);
        try p.say("The team of {s} can use Boardie.\n", .{args[0]});
    }

    fn seats(p: Program, args: []const [:0]const u8) !void {
        if (args.len > 1) return fail(beta.wrong_number, .{});
        const to = if (args.len == 1) beta.Change.parse(args[0]) orelse return fail(beta.wrong_number, .{}) else null;
        const app = try App.init(p.a, p.gpa, p.io, try p.settings(), p.env);
        var r: Request = .{ .io = p.io, .a = p.a };
        if (to) |x| app.beta.setSeats(&r, x) catch |e| return p.told(&r, e);
        const s = app.beta.seats(&r) catch |e| return p.told(&r, e);
        if (s) |x| return p.say("Seats: {d}. In: {d}. Invited: {d}. Left: {d}.\n", .{ x.total, x.in, x.invited, x.left() });
        try p.say("There is no limit on how many people can come in.\n", .{});
    }

    fn told(_: Program, r: *Request, e: anyerror) anyerror {
        // What is wrong with the server or its database was logged already.
        return if (e == error.Known and r.status != 500) fail("{s}", .{r.message}) else e;
    }

    fn copyFrom(p: Program, args: []const [:0]const u8) !void {
        if (args.len != 1) return fail("give the address of the database to copy from, such as postgres://user:password@host/name or sqlite:/path/to/file", .{});
        const config = try p.settings();
        var r: Request = .{ .io = p.io, .a = p.a };
        if (std.mem.cutPrefix(u8, args[0], "sqlite:")) |path| try p.mustExist(path);
        var from = App.openDatabase(&r, p.gpa, args[0]) catch |e| return p.told(&r, e);
        var to = App.openDatabase(&r, p.gpa, config.database) catch |e| return p.told(&r, e);
        const n = copy.run(&r, &from.writer, &to.writer) catch |e| return p.told(&r, e);
        try p.say("Copied everything, {d} rows. The other database is still there.\n", .{n});
    }

    fn mustExist(p: Program, path: []const u8) !void {
        if (!sqlite.exists(p.io, path)) return fail("there is no database at {s}", .{path});
    }

    fn file(p: Program) ![]const u8 {
        return std.mem.cutPrefix(u8, (try p.settings()).database, "sqlite:") orelse
            fail("this is only for SQLite, use pg_dump and pg_restore for PostgreSQL", .{});
    }

    /// The server can keep running, also one of another version, because nothing is brought up to date.
    fn backup(p: Program) !void {
        const given = try p.file();
        try p.mustExist(given);
        const path = try sqlite.prepare(p.io, p.a, given);
        const cwd = Io.Dir.cwd();
        const temporary = try p.beside(path, "backup");
        // SQLite accepts a file that exists as long as it is empty.
        (try cwd.createFile(p.io, temporary, .{ .exclusive = true, .permissions = .fromMode(0o600) })).close(p.io);
        defer cwd.deleteFile(p.io, temporary) catch {};
        var r: Request = .{ .io = p.io, .a = p.a };
        var d: sqlite.Connection = try .open(p.gpa, path, true);
        defer d.close();
        _ = d.texts(&r, "VACUUM INTO ?1", &.{temporary}) catch |e| return p.told(&r, e);
        const f = try cwd.openFile(p.io, temporary, .{});
        defer f.close(p.io);
        try pour(p.io, f, .stdout());
    }

    /// The copy is read and checked completely before anything is replaced.
    fn restore(p: Program) !void {
        const path = try sqlite.prepare(p.io, p.a, try p.file());
        try sqlite.claim(p.io, p.a, path, .zero);
        const cwd = Io.Dir.cwd();
        const temporary = try p.beside(path, "restore");
        defer cwd.deleteFile(p.io, temporary) catch {}; // it has its new name when all went well
        const size = size: {
            const f = try cwd.createFile(p.io, temporary, .{ .exclusive = true, .permissions = .fromMode(0o600) });
            defer f.close(p.io);
            try pour(p.io, .stdin(), f);
            try f.sync(p.io);
            break :size try f.length(p.io);
        };
        try p.check(temporary, size);
        // What these hold belongs to the old file, and would damage the new one.
        for ([_][]const u8{ "-wal", "-shm" }) |end| cwd.deleteFile(p.io, try std.mem.concat(p.a, u8, &.{ path, end })) catch |e| if (e != error.FileNotFound) return e;
        try cwd.rename(temporary, cwd, path, p.io);
    }

    fn check(p: Program, path: [:0]const u8, size: u64) !void {
        const bad = "this isn't a complete backup, so nothing was replaced: {s}";
        var r: Request = .{ .io = p.io, .a = p.a };
        var c = sqlite.Connection.openCopy(p.gpa, path) catch return fail(bad, .{"it can't be opened"});
        defer c.close();
        // When less than a page is missing at the end, SQLite reads zeros there and says nothing.
        const pages = c.texts(&r, "SELECT page_count * page_size FROM pragma_page_count, pragma_page_size", &.{}) catch return fail(bad, .{"it can't be read"});
        if (size < try std.fmt.parseInt(u64, pages[0][0].?, 10)) return fail(bad, .{"the end is missing"});
        const result = c.texts(&r, "PRAGMA quick_check(1)", &.{}) catch return fail(bad, .{"it can't be read"});
        if (!std.mem.eql(u8, result[0][0].?, "ok")) return fail(bad, .{result[0][0].?});
        _ = c.texts(&r, "SELECT count(*) FROM boards", &.{}) catch return fail(bad, .{"it has no boards"});
    }

    /// A new name in the same folder.
    fn beside(p: Program, path: []const u8, what: []const u8) ![:0]const u8 {
        var b: [8]u8 = undefined;
        try p.io.randomSecure(&b);
        return std.fs.path.joinZ(p.a, &.{ std.fs.path.dirname(path) orelse ".", try std.fmt.allocPrint(p.a, "{s}-{x}.tmp", .{ what, b }) });
    }

    fn pour(io: Io, from: Io.File, to: Io.File) !void {
        var in: [64 << 10]u8 = undefined;
        var out: [64 << 10]u8 = undefined;
        var reader = from.readerStreaming(io, &in);
        var writer = to.writerStreaming(io, &out);
        _ = try reader.interface.streamRemaining(&writer.interface);
        try writer.interface.flush();
    }

    fn assets(p: Program) !void {
        var out: [64 << 10]u8 = undefined;
        var writer = Io.File.stdout().writerStreaming(p.io, &out);
        try @import("cdn.zig").write(p.a, &writer.interface);
        try writer.interface.flush();
    }

    fn health(p: Program) !void {
        const listen = p.env.get("BOARDIE_LISTEN") orelse "";
        const at = if (listen.len > 0) listen else ":8080";
        const port = at[(std.mem.findScalarLast(u8, at, ':') orelse return fail("BOARDIE_LISTEN has no port", .{})) + 1 ..];
        var fetch: @import("outside").fetch.Fetch = .init(p.gpa, p.io);
        fetch.here = true;
        var r: Request = .{ .io = p.io, .a = p.a };
        const answer = fetch.get(r.a, .{ .url = try r.print("http://127.0.0.1:{s}/healthz", .{port}), .follow = false, .seconds = 5 }) catch |e| return fail("the server doesn't answer: {t}", .{e});
        if (answer.status != 200) return fail("the server answered {d}", .{answer.status});
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const a = init.arena.allocator();
    // For capitals and small letters outside of ASCII.
    if (setlocale(0, "C.UTF-8") == null) return error.NoUtf8;
    // Every connection has a thread.
    var threaded: Io.Threaded = .init(gpa, .{ .stack_size = 1 << 20 });
    var calls: Io.VTable = undefined;
    const p: Program = .{ .io = @import("old.zig").fit(threaded.io(), &calls), .a = a, .gpa = gpa, .env = init.environ_map };
    const args = try init.minimal.args.toSlice(a);
    if (args.len == 2 and std.mem.eql(u8, args[1], apart.command)) return apart.main(gpa, p.io, a);
    const Command = enum { serve, @"reset-password", @"add-team", @"delete-team", @"pause-team", @"resume-team", seats, copy, backup, restore, assets, health, version };
    const command = if (args.len > 1) std.meta.stringToEnum(Command, args[1]) orelse {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    } else .serve;
    (switch (command) {
        .serve => p.serve(),
        .@"reset-password" => p.resetPassword(args[2..]),
        .@"add-team" => p.addTeam(args[2..]),
        .@"delete-team" => p.deleteTeam(args[2..]),
        .@"pause-team" => p.pauseTeam(args[2..]),
        .@"resume-team" => p.resumeTeam(args[2..]),
        .seats => p.seats(args[2..]),
        .copy => p.copyFrom(args[2..]),
        .backup => p.backup(),
        .restore => p.restore(),
        .assets => p.assets(),
        .health => p.health(),
        .version => p.say("{s}{s}{s}\n", .{ build.version, if (build.commit.len > 0) " (" ++ build.commit[0..@min(7, build.commit.len)] ++ ")" else "", if (std.debug.runtime_safety) "" else ", without safety checks" }),
    }) catch |e| {
        switch (e) {
            // It said why.
            error.Said, error.WrongSetting, error.Closed, error.NoLibrary, error.Known => {},
            else => std.log.err("{t}", .{e}),
        }
        std.process.exit(1);
    };
    std.process.exit(0);
}

test {
    _ = main_app;
}
