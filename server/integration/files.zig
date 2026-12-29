const std = @import("std");
const h = @import("h.zig");
const c = h.c;
const S = h.S;
const V = h.V;
const Client = h.Client;
const fmt = h.fmt;
const eq = h.eq;
const has = h.has;
const str = h.str;
const rows = h.rows;
const field = h.field;
const expect = h.expect;
const equal = h.equal;
const Buffer = std.ArrayList(u8);
const clients = @import("clients.zig");
fn chunk(b: *Buffer, tag: S, bytes: S) void {
    var n: [4]u8 = undefined;
    std.mem.writeInt(u32, &n, @intCast(bytes.len), .big);
    b.appendSlice(h.a, &n) catch unreachable;
    const offset = b.items.len;
    b.appendSlice(h.a, tag) catch unreachable;
    b.appendSlice(h.a, bytes) catch unreachable;
    std.mem.writeInt(u32, &n, std.hash.Crc32.hash(b.items[offset..]), .big);
    b.appendSlice(h.a, &n) catch unreachable;
}
pub fn picture(w: usize, height: usize) S {
    return png(w, height, false);
}
fn png(w: usize, height: usize, noise: bool) S {
    var b: Buffer = .empty;
    b.appendSlice(h.a, "\x89PNG\r\n\x1a\n") catch unreachable;
    var hdr = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0 };
    std.mem.writeInt(u32, hdr[0..4], @intCast(w), .big);
    std.mem.writeInt(u32, hdr[4..8], @intCast(height), .big);
    chunk(&b, "IHDR", &hdr);
    const raw = h.a.alloc(u8, (w * 4 + 1) * height) catch unreachable;
    for (0..height) |y| {
        const row = raw[(w * 4 + 1) * y ..];
        row[0] = 1;
        for (0..w) |x| row[1 + x * 4 ..][0..4].* = if (x == 0) .{ 0, @truncate(y), 90, 255 } else .{ 1, 0, 0, 0 };
    }
    if (noise) {
        var random = std.Random.DefaultPrng.init(0);
        for (0..height) |i| random.random().bytes(raw[(4 * w + 1) * i + 1 ..][0 .. 4 * w]);
    }
    var size = c.compressBound(raw.len);
    const data = h.a.alloc(u8, size) catch unreachable;
    if (c.compress(data.ptr, &size, raw.ptr, raw.len) != 0) unreachable;
    chunk(&b, "IDAT", data[0..size]);
    chunk(&b, "IEND", "");
    return b.items;
}
pub fn multipart(cl: *Client, method: S, path: S, id: S, name: S, data: S) !h.Response {
    var buf: Buffer = .empty;
    if (id.len > 0) try buf.print(h.a, "--boundary\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n{s}\r\n", .{id});
    try buf.appendSlice(h.a, "--boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"");
    for (name) |ch| {
        if (ch == '"' or ch == '\\') try buf.append(h.a, '\\');
        try buf.append(h.a, ch);
    }
    try buf.print(h.a, "\"\r\nContent-Type: application/octet-stream\r\n\r\n{s}\r\n--boundary--\r\n", .{data});
    return cl.raw(method, path, buf.items, &.{.{ "Content-Type", "multipart/form-data; boundary=boundary" }});
}
pub fn upload(cl: *Client, card: S, id: S, name: S, data: S) !struct { usize, V } {
    const r = try multipart(cl, "POST", fmt("/api/v1/cards/{s}/attachments", .{card}), id, name, data);
    return .{ r.status, if (r.status < 300) h.parse(r.body) else .null };
}
pub fn setPicture(cl: *Client, data: S) !V {
    const r = try multipart(cl, "PUT", "/api/v1/me/picture", "", "me.png", data);
    try expect(r.status == 200);
    const v = h.parse(r.body);
    try expect(str(v, "picture").len > 0);
    return v;
}

const boards = "/api/v1/boards";
const cards = "/api/v1/cards/";
const files = "/api/v1/attachments/";
fn join(a: S, b: S) S {
    return fmt("{s}{s}", .{ a, b });
}
fn itemId(v: V) S {
    return str(v, "id");
}
fn board(cl: *Client, name: S) !V {
    const made = try cl.ok("POST", boards, .{ .name = name });
    return cl.ok("GET", join(boards ++ "/", itemId(made)), null);
}
fn cardPath(b: V) S {
    return fmt("/api/v1/lists/{s}/cards", .{itemId(rows(b, "lists")[0])});
}
fn make(cl: *Client, b: V) !S {
    return itemId(try cl.ok("POST", cardPath(b), .{ .title = "With files" }));
}
fn makeCard(cl: *Client) !S {
    return make(cl, try board(cl, "Files"));
}
fn stored(dir: S) ![]const S {
    const res = try h.run(&.{ "find", dir, "-type", "f" }, &.{}, "");
    try expect(res.code == 0);
    var result: std.ArrayList(S) = .empty;
    var lines = std.mem.tokenizeScalar(u8, res.out, '\n');
    while (lines.next()) |line| try result.append(h.a, line);
    return result.items;
}
fn count(s: *h.Server, kept: usize, trash: usize) !void {
    try std.testing.expectEqual(kept, (try stored(join(s.files, "/attachments"))).len);
    try std.testing.expectEqual(trash, (try stored(join(s.files, "/trash"))).len);
}
fn age(file: S, days: usize) !void {
    const t = c.time(null) - @as(c.time_t, @intCast(days * 86400));
    const times = [2]c.time_t{ t, t };
    try expect(c.utime(h.z(file), @ptrCast(&times)) == 0);
}
fn encoded(data: S) S {
    const enc = std.base64.standard.Encoder;
    return enc.encode(h.a.alloc(u8, enc.calcSize(data.len)) catch unreachable, data);
}
fn remove(cl: *Client, url: S) !void {
    _ = try cl.ok("POST", join(url, "/archive"), null);
    _ = try cl.ok("DELETE", url, null);
}
pub fn TestAttachments() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const key = try makeCard(owner);
    const stream = try owner.follow("");
    const uid = "0198c0de-1111-7000-8000-000000000001";
    const data = picture(900, 600);
    const status, const pic = try upload(owner, key, uid, "C:\\photos\\a \"nice\" dog.png", data);
    try expect(status == 200 and eq(itemId(pic), uid) and eq(str(pic, "name"), "a \"nice\" dog.png") and eq(str(pic, "type"), "image/png") and h.flag(pic, "hasPreview"));
    const e = try stream.next();
    try expect(has(e.data, "attachment.created") and has(e.data, uid));
    try expect((try upload(owner, key, uid, "other.png", "x"))[0] == 409);
    const page = (try upload(owner, key, "", "page.html", "<html><script>alert(1)</script>"))[1];
    try expect(itemId(page).len > 0 and !h.flag(page, "hasPreview"));
    const code, const broken = try upload(owner, key, "", "broken.png", picture(300, 300)[0..200]);
    try expect(code == 200 and !h.flag(broken, "hasPreview"));
    const r = try owner.send("GET", files ++ uid ++ "/file", null);
    try expect(eq(data, r.body) and eq(r.header("Content-Type"), "image/png") and std.mem.startsWith(u8, r.header("Content-Disposition"), "inline"));
    const preview = try owner.send("GET", files ++ uid ++ "/preview", null);
    const dimensions = try h.run(&.{ "identify", "-format", "%m %w %h", "jpeg:-" }, &.{}, preview.body);
    try equal("JPEG 480 320", dimensions.out);
    const html = try owner.send("GET", fmt(files ++ "{s}/file", .{itemId(page)}), null);
    try expect(eq(html.header("Content-Type"), "application/octet-stream") and std.mem.startsWith(u8, html.header("Content-Disposition"), "attachment") and eq(html.header("X-Content-Type-Options"), "nosniff") and has(html.header("Content-Security-Policy"), "sandbox"));
    _ = try s.from(h.outside).fails(401, "GET", files ++ uid ++ "/file", null);
    try expect((try upload(s.from(h.outside), key, "", "x", ""))[0] == 401);
    const huge = try h.a.alloc(u8, 3 << 20);
    @memset(huge, 0);
    try expect((try upload(owner, key, "", "big", huge[0 .. (1 << 20) + 1]))[0] == 413);
    try expect((try upload(owner, key, "", "huge", huge))[0] == 413);
    const m = try clients.mcp((try s.agent(owner, "Claude Code"))[0], "2026-07-28");
    const note = try m.call("attach_file", .{ .cardId = key, .name = "notes.md", .text = "# Héllo" });
    try equal("# Héllo", (try m.invoke("get_attachment", .{ .attachmentId = itemId(note) }))[1]);
    _ = try m.call("attach_file", .{ .cardId = key, .name = "dot.png", .base64 = encoded(picture(20, 20)) });
    const image = rows((try m.invoke("get_attachment", .{ .attachmentId = uid, .small = true }))[0], "content")[0];
    try expect(eq(str(image, "type"), "image") and eq(str(image, "mimeType"), "image/jpeg"));
    const decoder = std.base64.standard.Decoder;
    const bytes = try h.a.alloc(u8, try decoder.calcSizeForSlice(str(image, "data")));
    try decoder.decode(bytes, str(image, "data"));
    try expect(bytes.len >= 1000);
    const listed = try m.call("get_card", .{ .cardId = key });
    const seen = try owner.ok("GET", join(cards, key), null);
    try expect(rows(listed, "attachments").len == 5 and rows(seen, "attachments").len == 5 and h.num(field(seen, "card"), "attachments") == 5 and eq(str(rows(seen, "history")[0], "text"), "attached dot.png"));
    _ = try m.call("delete_attachment", .{ .attachmentId = itemId(note) });
    _ = try owner.ok("DELETE", files ++ uid, null);
    _ = try owner.fails(404, "GET", files ++ uid ++ "/file", null);
    try count(s, 4, 3);
    const kept = join(s.files, "/attachments");
    const first = (try stored(kept))[0];
    const dir = first[0..std.mem.findScalarLast(u8, first, '/').?];
    const other = join(s.files, "/mine.txt");
    for ([_]S{ join(dir, "/lost"), join(dir, "/fresh"), join(kept, "/unknown"), other }, 0..) |f, i| {
        try h.write(f, "x");
        if (i != 1) try age(f, 2);
    }
    try s.inside("sweep=1");
    try count(s, 6, 4);
    _ = try owner.ok("POST", fmt(cards ++ "{s}/archive", .{key}), null);
    try expect((try upload(owner, key, "", "x", "x"))[0] == 409);
    _ = try owner.ok("DELETE", join(cards, key), null);
    try s.inside("sweep=1");
    try count(s, 2, 8);
    for (try stored(join(s.files, "/trash")), 0..) |f, i| try age(f, 29 + 2 * (i % 2));
    try s.inside("sweep=1");
    try count(s, 2, 4);
    try equal("x", try h.read(other));
}
const Shared = struct { owner: *Client, linda: *Client, key: S, person: S };
fn shared() !Shared {
    const s = try h.start(&.{});
    const owner = s.from(h.home);
    _ = try owner.ok("POST", "/api/v1/setup/skip", null);
    _ = try owner.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
    const b = try board(owner, "Private");
    const key = try make(owner, b);
    const linda = s.from("192.168.1.30");
    _ = try linda.ok("POST", "/api/v1/people", .{ .name = "Linda", .color = "rose" });
    const person = itemId(field(try linda.ok("GET", "/api/v1/session", null), "person"));
    return .{ .owner = owner, .linda = linda, .key = key, .person = fmt(boards ++ "/{s}/people/{s}", .{ itemId(field(b, "board")), person }) };
}
fn see(cl: *Client, url: S, status: usize) !void {
    for ([_]S{ "/file", "/preview" }) |what| try expect((try cl.send("GET", join(url, what), null)).status == status);
}
pub fn TestFilesOfOthers() !void {
    const x = try shared();
    const status, const pic = try upload(x.owner, x.key, "", "dog.png", picture(900, 600));
    try expect(status == 200);
    const url = join(files, itemId(pic));
    try see(x.linda, url, 404);
    _ = try x.linda.fails(404, "DELETE", url, null);
    _ = try x.owner.ok("PUT", x.person, .{ .role = "read" });
    try see(x.linda, url, 200);
    _ = try x.linda.fails(403, "DELETE", url, null);
    _ = try x.owner.ok("DELETE", x.person, null);
    try see(x.linda, url, 404);
}
pub fn TestUploadsAreCheckedFirst() !void {
    const x = try shared();
    _ = try x.owner.ok("PUT", x.person, .{ .role = "read" });
    for ([_]*Client{ x.linda, x.owner }, [_]S{ x.key, "0198c0de-3333-7000-8000-000000000001" }, [_]S{ "403", "404" }) |cl, key, want| {
        const fd = c.socket(c.AF_INET, c.SOCK_STREAM, 0);
        defer _ = c.close(fd);
        const port = try std.fmt.parseInt(u16, cl.server.address["127.0.0.1:".len..], 10);
        const addr = c.struct_sockaddr_in{ .sin_family = c.AF_INET, .sin_port = c.htons(port), .sin_addr = .{ .s_addr = c.inet_addr("127.0.0.1") } };
        try expect(c.connect(fd, @ptrCast(&addr), @sizeOf(c.struct_sockaddr_in)) == 0);
        const headers = try std.mem.join(h.a, "\r\n", try cl.headers(&.{}));
        const request = fmt("POST " ++ cards ++ "{s}/attachments HTTP/1.1\r\nHost: {s}\r\n{s}\r\nContent-Type: multipart/form-data; boundary=x\r\nContent-Length: 100000\r\n\r\n--x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\nhalf", .{ key, cl.server.address, headers });
        try expect(c.write(fd, request.ptr, request.len) == request.len);
        var p = c.struct_pollfd{ .fd = fd, .events = c.POLLIN };
        try expect(c.poll(&p, 1, 3000) == 1);
        var response: [12]u8 = undefined;
        try expect(c.recv(fd, &response, response.len, c.MSG_WAITALL) == response.len);
        try equal(want, response[9..]);
    }
}
pub fn TestPagesHaveTheSameLimit() !void {
    const s = try h.start(&.{.{ "BOARDIE_REQUESTS_PER_MINUTE", "30" }});
    const owner = try s.setup();
    _ = try board(owner, "Plans");
    for ([_]*Client{ (try s.agent(owner, "Codex"))[0], owner }) |cl| {
        const page = try cl.send("GET", "/b/PLANS", null);
        try expect(page.status == 200 and has(page.body, "Plans"));
        var last: usize = 0;
        for (0..40) |_| last = (try cl.send("GET", "/", null)).status;
        try expect(last == 429);
    }
}

fn fill(n: usize) !S {
    const data = try h.a.alloc(u8, n);
    @memset(data, 'a');
    return data;
}
pub fn TestOddUploads() !void {
    const tmp = h.tmp();
    const s = try h.start(&.{.{ "TMPDIR", tmp }});
    const owner = try s.setup();
    const key = try makeCard(owner);
    const at = fmt(cards ++ "{s}/attachments", .{key});
    const status, const empty = try upload(owner, key, "", "empty.txt", "");
    try expect(status == 200 and h.num(empty, "size") == 0 and eq(str(empty, "name"), "empty.txt"));
    try expect((try upload(owner, key, try fill(500000), "x.txt", "x"))[0] == 422);
    try expect((try upload(owner, "0198c0de-1111-7000-8000-000000000009", "", "x.txt", "x"))[0] == 404);
    _ = try owner.fails(422, "POST", at, .{ .file = "x" });
    for ([_]S{ "--x\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n\r\n--x--\r\n", "--x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a\"\r\n\r\nabc", "nothing" }) |body| {
        const r = try owner.raw("POST", at, body, &.{.{ "Content-Type", "multipart/form-data; boundary=x" }});
        try expect(r.status == 422 and has(r.body, "the field “file”"));
    }
    for (try stored(tmp)) |file| try expect(!has(file, "/upload-"));
}
pub fn TestDeletedIDsAreNotUsedAgain() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const uid = "0198c0de-2222-7000-8000-000000000001";
    const key = "0198c0de-2222-7000-8000-000000000002";
    const at = cardPath(try board(owner, "Other"));
    _ = try owner.ok("POST", at, .{ .id = key, .title = "Secret" });
    try expect((try upload(owner, key, "", "secret.txt", "secret"))[0] == 200);
    try expect(has(try owner.fails(409, "POST", at, .{ .id = key, .title = "Again" }), "That card already exists."));
    try remove(owner, cards ++ key);
    _ = try owner.fails(409, "POST", at, .{ .id = key, .title = "New" });
    _ = try owner.ok("POST", boards, .{ .id = uid, .name = "Secret plans" });
    try expect(has(try owner.fails(409, "POST", boards, .{ .id = uid, .name = "Again" }), "That board already exists."));
    try remove(owner, boards ++ "/" ++ uid);
    _ = try owner.fails(409, "POST", boards, .{ .id = uid, .name = "New" });
    _ = try owner.ok("POST", boards, .{ .id = "0198c0de-2222-7000-8000-000000000003", .name = "New" });
    _ = try owner.ok("POST", at, .{ .id = "0198c0de-2222-7000-8000-000000000004", .title = "New" });
}
fn sweep(s: *h.Server) !void {
    for (try stored(s.files)) |file| try age(file, 2);
    try s.inside("sweep=1");
}
fn there(cl: *Client, v: V) !void {
    const url = join(files, itemId(v));
    if (h.flag(v, "hasPreview")) return see(cl, url, 200);
    try expect((try cl.send("GET", join(url, "/file"), null)).status == 200);
}
pub fn TestFilesOfAnotherDatabase() !void {
    const first = try h.start(&.{});
    const owner = try first.setup();
    const key = try makeCard(owner);
    const old = (try upload(owner, key, "", "old.png", picture(500, 500)))[1];
    const removed = (try upload(owner, key, "", "removed.txt", "removed"))[1];
    const original = try first.sql(fmt("select file_key from attachments where id='{s}'", .{itemId(removed)}));
    const flat = join("attachments/", original[std.mem.findScalarLast(u8, original, '/').? + 1 ..]);
    _ = try first.sql(fmt("update attachments set file_key='{s}' where id='{s}'", .{ flat, itemId(removed) }));
    const base = join(first.files, "/");
    try expect(c.rename(h.z(join(base, original)), h.z(join(base, flat))) == 0);
    const same = &[_]h.Pair{.{ "BOARDIE_FILES", first.files }};
    const empty = try h.start(same);
    try sweep(empty);
    try there(owner, old);
    try there(owner, removed);
    const stranger = try empty.setup();
    const theirs = (try upload(stranger, try makeCard(stranger), "", "theirs.txt", "theirs"))[1];
    try sweep(first);
    try sweep(empty);
    try there(owner, old);
    try there(stranger, theirs);
    const made = try h.start(same);
    made.stop();
    const copy = try made.command(&.{ "copy", first.database });
    if (copy.code != 0) std.debug.print("{s}", .{copy.err});
    try expect(copy.code == 0);
    try made.restart();
    const moved = made.from(h.outside);
    _ = try moved.ok("POST", "/api/v1/session", .{ .email = h.email, .password = h.password });
    const added = (try upload(moved, key, "", "added.png", picture(500, 500)))[1];
    try sweep(first);
    try sweep(made);
    try there(moved, old);
    try there(moved, added);
    for ([_]V{ old, removed }) |v| _ = try owner.ok("DELETE", join(files, itemId(v)), null);
    try made.inside("sweep=1");
    for ([_]V{ old, removed, added }) |v| try there(moved, v);
}
pub fn TestLargeFilesOverMCP() !void {
    const most = 3 << 20;
    const s = try h.start(&.{.{ "BOARDIE_MAX_UPLOAD_MB", "25" }});
    const owner = try s.setup();
    const key = try makeCard(owner);
    const reader = s.withKey(str(try owner.ok("POST", "/api/v1/agents", .{ .name = "Reader", .readOnly = true }), "key"));
    const data = try h.a.alloc(u8, most + 4);
    for (data, 0..) |*b, i| b.* = @intCast(i % 4);
    const fits = itemId((try upload(owner, key, "", "fits.bin", data[0..most]))[1]);
    const large = itemId((try upload(owner, key, "", "large.bin", data))[1]);
    const photo = png(1100, 1100, true);
    const pic = (try upload(owner, key, "", "large.png", photo))[1];
    try expect(photo.len > most and h.flag(pic, "hasPreview"));
    const blob = encoded(data[0..most]);
    for ([_]S{ "2026-07-28", "2025-11-25" }) |version| {
        const m = try clients.mcp(reader, version);
        const content = rows((try m.invoke("get_attachment", .{ .attachmentId = fits }))[0], "content")[0];
        try expect(eq(str(content, "type"), "resource") and eq(blob, str(field(content, "resource"), "blob")));
        try m.fails(join("boardie file get ", large), "get_attachment", .{ .attachmentId = large });
        try m.fails("small set to true", "get_attachment", .{ .attachmentId = itemId(pic) });
        const result = (try m.invoke("get_attachment", .{ .attachmentId = itemId(pic), .small = true }))[0];
        try expect(!h.flag(result, "isError"));
        const message = (try m.invoke("get_attachment", .{ .attachmentId = large }))[1];
        const offset = std.mem.find(u8, message, s.url) orelse return error.NoAddress;
        var words = std.mem.tokenizeAny(u8, message[offset + s.url.len ..], " \t\r\n");
        const got = try reader.send("GET", words.next().?, null);
        try expect(got.status == 200 and eq(data, got.body));
    }
    const agent = (try s.agent(owner, "Claude Code"))[0];
    const m = try clients.mcp(agent, "2026-07-28");
    _ = try m.call("attach_file", .{ .cardId = key, .name = "fits.bin", .base64 = blob });
    try m.fails("boardie file add", "attach_file", .{ .cardId = key, .name = "large.txt", .text = try fill(most + 1) });
    const call = h.parse("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"list_boards\",\"arguments\":{}}}");
    agent.head = &.{.{ "Accept", "application/json, text/event-stream" }};
    try expect((try agent.send("POST", "/mcp", call)).status == 200);
    _ = try agent.fails(400, "POST", "/mcp", [_]V{ call, call });
}
