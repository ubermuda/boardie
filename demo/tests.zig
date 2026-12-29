const std = @import("std");
const u = @import("common.zig");
const visit = @import("visitors.zig");
const Visitors = visit.Visitors;
const Browser = visit.Browser;
const expect = std.testing.expect;
const equal = std.testing.expectEqualStrings;
const noon = 1799150400;
const firefox = Browser{ .address = "192.0.2.1", .agent = "Firefox", .language = "en", .region = "fra" };
test "Visitors with one address" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = Visitors{ .a = a };
    var chrome = firefox;
    chrome.agent = "Chrome";
    var fr = chrome;
    fr.language = "fr";
    const key = try v.came(firefox, "", noon);
    for ([_]Browser{ chrome, fr, fr }) |b| _ = try v.came(b, "", noon);
    try v.wrote(fr, noon);
    const d = &v.days.items[0];
    try expect(d.Visitors == 3 and d.Visits == 3 and d.Wrote == 1 and d.Online == 4);
    v.left(key, noon);
    _ = try v.came(firefox, "", noon + 3600);
    _ = try v.came(chrome, "", noon + 3600);
    try expect(d.Visitors == 3 and d.Visits == 4);
    for (0..60000) |i| {
        var buf: [40]u8 = undefined;
        _ = try v.came(.{ .address = firefox.address, .agent = try std.fmt.bufPrint(&buf, "Browser {d}", .{i}) }, "", noon);
    }
    _ = try v.came(.{ .address = "192.0.2.2" }, "", noon);
    try expect(d.Visitors == 21 and v.today.count() == 21);
}
test "Visitors of a day" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var v = Visitors{ .a = arena.allocator() };
    const k = try v.came(firefox, "news.example", noon);
    _ = try v.came(.{ .address = "192.0.2.2", .region = "fra" }, "", noon);
    v.left(k, noon + 60);
    v.left(try v.came(firefox, "news.example", noon + 120), noon + 180);
    _ = try v.came(firefox, "", noon + 3600);
    for (0..2) |_| try v.wrote(firefox, noon + 3600);
    try v.wrote(.{ .address = "192.0.2.9" }, noon);
    const d = v.days.items[0];
    try expect(d.Visitors == 2 and d.Visits == 3 and d.Wrote == 1 and d.Online == 2 and d.Regions.map.get("fra") == 3 and d.Sites.map.get("news.example") == 1 and d.Sites.map.get(visit.direct) == 2);
    _ = try v.came(firefox, "", noon + 86400);
    try expect(v.days.items[1].Visitors == 1 and v.days.items[1].Online == 3);
}
test "Visitors are kept without addresses. Damaged counts do not stop the demo" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = "/tmp/demo-visitors-test.json";
    defer _ = u.c.unlink(path);
    defer _ = u.c.unlink(path ++ ".broken");
    try u.write(path, "[{\"Day\":");
    var v = try Visitors.init(a, path, false);
    _ = try v.came(firefox, "news.example", noon);
    try v.save(a);
    try expect((try u.read(a, path ++ ".broken")) != null);
    try expect(!u.has((try u.read(a, path)).?, "192"));
    v = try Visitors.init(a, path, true);
    _ = try v.came(.{ .address = "192.0.2.2" }, "", noon + 60);
    try expect(v.days.items.len == 1 and v.days.items[0].Visitors == 2);
    const shown = try v.show(a);
    try expect(u.has(shown, "2027-01-05   2 ") and u.has(shown, "Frankfurt") and u.has(shown, "news.example"));
}
test "Made up visits stay small" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = Visitors{ .a = a };
    for (0..60000) |i| {
        var buf: [60]u8 = undefined;
        const name = try std.fmt.bufPrint(&buf, "{d:0>50}.example", .{i});
        _ = try v.came(.{ .address = name }, name, noon);
    }
    const d = v.days.items[0];
    try expect(d.Visitors == 50000 and d.Sites.map.count() == 41 and v.today.count() == 50000);
    try expect((try u.json(a, v.days.items)).len < 4096);
}
test "Who counts and which site brought them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var v = Visitors{ .a = arena.allocator() };
    var mine = firefox;
    mine.ours = true;
    try expect(try v.came(mine, "", noon) == null and v.days.items.len == 0);
    for ([_]Str{ "Mozilla/5.0 (X11) Firefox/140.0", "Mozilla/5.0 (Linux; CUBOT NOTE 20) Chrome", "Mozilla/5.0 (compatible; Googlebot/2.1)", "Mozilla/5.0 HeadlessChrome/140.0" }, 0..) |agent, i| {
        try expect((try v.came(.{ .address = firefox.address, .agent = agent }, "", noon) != null) == (i < 2));
    }
    _ = try v.came(firefox, "", noon);
    try v.wrote(mine, noon);
    try expect(v.days.items[0].Visitors == 3 and v.days.items[0].Wrote == 0);
    const direct = visit.direct;
    for ([_][2]Str{ .{ "", direct }, .{ "https://demo.boardie.net/b/DEMO", direct }, .{ "https://News.Ycombinator.com/item?1", "news.ycombinator.com" }, .{ "https://www.reddit.com:443/r/x", "reddit.com" }, .{ "android-app://com.reddit.frontpage/", "com.reddit.frontpage" }, .{ "https://\x1b[31m.example/", direct }, .{ "https://" ++ (@as([90]u8, @splat(97))), direct } }) |pair| {
        var buf: [60]u8 = undefined;
        try equal(pair[1], visit.site(pair[0], "demo.boardie.net", &buf));
    }
}
const Str = u.Str;
test {
    _ = @import("proxy_test.zig");
}
