// Keep the original 1,000-card workload and budgets. Run on an idle host.
const std = @import("std");
const h = @import("h.zig");
const fmt = h.fmt;
const str = h.str;
const rows = h.rows;
const S = h.S;
const V = h.V;
const boards = "/api/v1/boards";
const cards = "/api/v1/cards";
fn tick() i64 {
    var t: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &t);
    return t.sec * 1_000_000_000 + t.nsec;
}
fn report(name: S, all: *[200]i64) !void {
    std.mem.sort(i64, all, {}, std.sort.asc(i64));
    std.debug.print("{s}: median {d} us, p95 {d} us\n", .{ name, @divTrunc(all[100], 1000), @divTrunc(all[190], 1000) });
    if (all[100] > 50_000_000) return error.Slow;
}
fn postPath(list: S) S {
    return fmt("/api/v1/lists/{s}/cards", .{list});
}
const Agent = struct {
    client: h.Client,
    path: S,
    times: []i64,
    success: bool = false,
    fn add(self: *Agent) void {
        for (self.times) |*value| {
            const at = tick();
            _ = self.client.ok("POST", self.path, .{ .title = "At the same time" }) catch return;
            value.* = tick() - at;
        }
        self.success = true;
    }
};
pub fn TestSpeedAndMemory() !void {
    const s = try h.start(&.{ .{ "BOARDIE_REQUESTS_PER_MINUTE", "1000000" }, .{ "BOARDIE_TEAM_FILES_MB", "1000" }, .{ "BOARDIE_TEAM_TEXT_MB", "1000" } });
    const cl = try s.setup();
    const made = try cl.ok("POST", boards, .{ .name = "Large", .lists = [_]S{ "1", "2", "3", "4", "5" } });
    const url = fmt(boards ++ "/{s}", .{str(made, "id")});
    const code = str(made, "code");
    const lists = rows(try cl.ok("GET", url, null), "lists");
    // About 1 KB, so that a search has something to read.
    const sentence = "What has to happen before this card is finished, and who knows more. ";
    const long: S = @ptrCast(&@as([15][sentence.len]u8, @splat(sentence.*)));
    for (0..1000) |i| _ = try cl.ok("POST", postPath(str(lists[i % 5], "id")), .{ .title = fmt("Card {d} with a title of a normal length", .{i}), .description = long });
    const all = rows(try cl.ok("GET", url, null), "cards");
    try h.expect(all.len == 1000);
    var times: [200]i64 = undefined;
    const Action = enum { board, by_code, page, index, card, card_code, move, add, batch, find, assigned };
    for ([_]Action{ .board, .by_code, .page, .index, .card, .card_code, .move, .add, .batch, .find, .assigned }) |action| {
        if (action == .assigned) {
            var agents: [8]Agent = undefined;
            var threads: [8]std.Thread = undefined;
            var started: usize = 0;
            {
                defer for (threads[0..started]) |t| t.join();
                for (&agents, 0..) |*agent, i| {
                    agent.* = .{ .client = cl.*, .path = postPath(str(lists[i % 5], "id")), .times = times[i * 25 ..][0..25] };
                    agent.client.cookies = try cl.cookies.clone(h.a);
                    threads[i] = try std.Thread.spawn(.{}, Agent.add, .{agent});
                    started += 1;
                }
            }
            for (agents) |ag| try h.expect(ag.success);
            try report("8 writers", &times);
            const final = rows(try cl.ok("GET", url, null), "cards");
            try h.expect(final.len == 1400);
            var codes: std.array_hash_map.String(void) = .empty;
            for (final) |v| try codes.put(h.a, str(v, "code"), {});
            for (1..final.len + 1) |n| try h.expect(codes.contains(fmt("{s}-{d}", .{ code, n })));
            for (0..5) |i| {
                var changes: [100]V = undefined;
                for (&changes, 0..) |*v, j| v.* = h.parse(h.json(.{ .cardId = str(final[i * 100 + j], "id"), .assignee = "me", .comment = "A comment of a normal length, on each of them." }));
                _ = try cl.ok("PATCH", cards, .{ .cards = &changes });
            }
        }
        for (&times, 0..) |*elapsed, i| {
            const previous = h.a;
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            h.a = arena.allocator();
            defer h.a = previous;
            var client = cl.*;
            client.cookies = try cl.cookies.clone(h.a);
            const at = tick();
            const list = str(lists[i % 5], "id");
            const response = try switch (action) {
                .board => client.send("GET", url, null),
                .by_code => client.send("GET", fmt(boards ++ "/{s}", .{code}), null),
                .page => client.send("GET", fmt("/b/{s}", .{code}), null),
                .index => client.send("GET", boards, null),
                .card, .card_code => client.send("GET", fmt(cards ++ "/{s}", .{str(all[i], if (action == .card) "id" else "code")}), null),
                .move => client.send("POST", fmt(cards ++ "/{s}/move", .{str(all[i * 3], "id")}), .{ .listId = list, .first = true }),
                .add => client.send("POST", postPath(list), .{ .title = "One more" }),
                .batch => blk: {
                    var batch: [10]struct { cardId: S, listId: S } = undefined;
                    for (&batch, 0..) |*v, j| v.* = .{ .cardId = str(all[(i * 10 + j) % 1000], "id"), .listId = list };
                    break :blk client.send("PATCH", cards, .{ .cards = &batch });
                },
                .find => client.send("GET", fmt(cards ++ "?text=normal+{d}", .{i}), null),
                .assigned => client.send("GET", cards ++ "/assigned", null),
            };
            elapsed.* = tick() - at;
            try h.expect(response.status < 300);
        }
        try report(@tagName(action), &times);
    }
    h.sleep(1000);
    const status = try h.read(fmt("/proc/{d}/status", .{s.child.?.pid}));
    const off = std.mem.find(u8, status, "VmRSS:") orelse return error.NoMemoryReading;
    var tokens = std.mem.tokenizeAny(u8, status[off + 6 ..], " \t\n");
    const rss = try std.fmt.parseInt(usize, tokens.next().?, 10);
    std.debug.print("RSS {d} KB\n", .{rss});
    try h.expect(rss <= 100 << 10);
}
