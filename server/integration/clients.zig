//! Exercise Boardie's public API, MCP clients, OAuth approvals and CLI against a running server.
const std = @import("std");
const h = @import("h.zig");
const c = h.c;
const S = h.S;
const V = h.V;
const Client = h.Client;
const Pair = h.Pair;
const fmt = h.fmt;
const eq = h.eq;
const has = h.has;
const expect = h.expect;
const equal = h.equal;
const field = h.field;
const str = h.str;
const num = h.num;
const flag = h.flag;
const rows = h.rows;
const list = h.list;
const json = h.json;
const parse = h.parse;
const boards = "/api/v1/boards";
const agents = "/api/v1/agents";
const cards = "/api/v1/cards/";
const lists = "/api/v1/lists/";
const versions = [_]S{ "2026-07-28", "2025-11-25" };
const empty = V{ .object = .empty };

fn repeat(s: S, n: usize) S {
    const data = h.a.alloc(u8, s.len * n) catch unreachable;
    for (0..n) |i| @memcpy(data[i * s.len ..][0..s.len], s);
    return data;
}
fn cat(a: S, b: S) S {
    return fmt("{s}{s}", .{ a, b });
}
fn path(a: S, b: S, d: S) S {
    return fmt("{s}{s}{s}", .{ a, b, d });
}
fn begins(a: S, b: S) bool {
    return std.mem.startsWith(u8, a, b);
}
fn ends(a: S, b: S) bool {
    return std.mem.endsWith(u8, a, b);
}
fn id(v: V) S {
    return str(v, "id");
}
fn get(cl: *Client, url: S) !V {
    return cl.ok("GET", url, null);
}
fn board(cl: *Client, name: S) !V {
    const b = try cl.ok("POST", boards, .{ .name = name });
    return get(cl, cat(boards ++ "/", id(b)));
}
fn bid(b: V) S {
    return id(field(b, "board"));
}
fn lid(b: V, i: usize) S {
    return id(rows(b, "lists")[i]);
}
fn add(cl: *Client, li: S, title: S) !S {
    return id(try cl.ok("POST", path(lists, li, "/cards"), .{ .title = title }));
}
fn now() i64 {
    var t: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &t);
    return t.sec * 1000 + @divTrunc(t.nsec, 1_000_000);
}

const accept = Pair{ "Accept", "application/json, text/event-stream" };

pub const Mcp = struct {
    cl: *Client,
    version: S,
    app: S,

    fn request(m: Mcp, method: S, name: S, params: V) !V {
        var data = params;
        const newer = eq(m.version, versions[0]);
        if (newer) try data.object.put(h.a, "_meta", parse(json(.{
            .@"io.modelcontextprotocol/protocolVersion" = m.version,
            .@"io.modelcontextprotocol/clientInfo" = .{ .name = m.app, .version = "1" },
        })));
        const headers = [_]Pair{ accept, .{ "Mcp-Protocol-Version", m.version }, .{ "Mcp-Method", method }, .{ "Mcp-Name", name } };
        var cl = m.cl.*;
        cl.head = headers[0..if (!newer) @as(usize, 2) else if (name.len == 0) @as(usize, 3) else @as(usize, 4)];
        const answer = try cl.ok("POST", "/mcp", .{ .jsonrpc = "2.0", .id = 1, .method = method, .params = data });
        try equal("2.0", str(answer, "jsonrpc"));
        try expect(num(answer, "id") == 1 and field(answer, "error") == .null);
        const result = field(answer, "result");
        if (newer) try equal("complete", str(result, "resultType"));
        return result;
    }

    pub fn tools(m: Mcp) ![]const V {
        return rows(try m.request("tools/list", "", empty), "tools");
    }

    pub fn invoke(m: Mcp, name: S, args: anytype) !struct { V, S } {
        const result = try m.request("tools/call", name, parse(json(.{ .name = name, .arguments = args })));
        var text: S = "";
        for (rows(result, "content")) |item| {
            if (eq(str(item, "type"), "text")) text = cat(text, str(item, "text"));
        }
        return .{ result, text };
    }

    pub fn call(m: Mcp, name: S, args: anytype) !V {
        const result, const text = try m.invoke(name, args);
        if (flag(result, "isError")) {
            std.debug.print("{s}: {s}\n", .{ name, text });
            return error.ToolFailed;
        }
        return field(result, "structuredContent");
    }

    pub fn fails(m: Mcp, want: S, name: S, args: anytype) !void {
        const result, const text = try m.invoke(name, args);
        if (!flag(result, "isError") or !has(text, want)) {
            std.debug.print("{s}: got {s}, expected error containing {s}\n", .{ name, text, want });
            return error.WrongToolError;
        }
    }
};

pub fn mcp(cl: *Client, version: S) !Mcp {
    return mcpAs(cl, "test", version);
}

fn mcpAs(cl: *Client, app: S, version: S) !Mcp {
    const m = Mcp{ .cl = cl, .version = version, .app = app };
    const newer = eq(version, versions[0]);
    const info = if (newer) try m.request("server/discover", "", empty) else try m.request("initialize", "", parse(json(.{
        .protocolVersion = version,
        .clientInfo = .{ .name = app, .version = "1" },
        .capabilities = empty,
    })));
    const instructions = str(info, "instructions");
    try expect(has(instructions, cat(cl.server.url, "/agents.md")));
    try expect(has(instructions, cat(cl.server.url, "/b/HOME-42 ")) and !has(instructions, "%!"));
    if (newer) {
        try equal(version, h.string(rows(info, "supportedVersions")[0]));
    } else {
        try equal(version, str(info, "protocolVersion"));
        var copy = cl.*;
        copy.head = &.{ accept, .{ "Mcp-Protocol-Version", version } };
        try expect((try copy.send("POST", "/mcp", .{ .jsonrpc = "2.0", .method = "notifications/initialized" })).status == 202);
    }
    return m;
}

pub fn TestMCP() !void {
    for (versions) |version| {
        const s = try h.start(&.{});
        const owner = try s.setup();
        const agent, _ = try s.agent(owner, "Claude Code");
        const m = try mcp(agent, version);
        const b = try m.call("create_board", .{ .name = "Launch", .color = "forest" });
        try expect(id(b).len != 0 and begins(str(b, "url"), cat(s.url, "/b/")));
        const li = id(try m.call("create_list", .{ .boardId = id(b), .name = "Ideas", .first = true }));
        _ = try m.call("update_list", .{ .listId = li, .cardLimit = 2 });
        const first = id(try m.call("create_card", .{ .listId = li, .title = "One", .description = "**First**" }));
        const second = id(try m.call("create_card", .{ .listId = li, .title = "Two" }));
        const third = id(try m.call("create_card", .{ .listId = li, .title = "Three", .after = first }));
        _ = try m.call("move_card", .{ .cardId = second, .listId = li, .first = true });
        const ideas = rows(try m.call("get_board", .{ .boardId = id(b) }), "lists")[0];
        try equal("Ideas", str(ideas, "name"));
        try expect(num(ideas, "cardLimit") == 2);
        for (rows(ideas, "cards"), [_]S{ "Two", "One", "Three" }) |card, title| try equal(title, str(card, "title"));
        _ = try m.call("update_list", .{ .listId = li, .showLast = 1 });
        const recent = rows(try m.call("get_board", .{ .boardId = id(b) }), "lists")[0];
        try expect(num(recent, "showLast") == 1 and num(recent, "olderCards") == 2 and rows(recent, "cards").len == 1);
        try equal("Three", str(rows(recent, "cards")[0], "title"));
        const all = rows(try m.call("get_board", .{ .boardId = id(b), .lists = &[_]S{"Ideas"} }), "lists")[0];
        try expect(num(all, "olderCards") == 0 and rows(all, "cards").len == 3);
        _ = try m.call("update_list", .{ .listId = li, .showLast = 0 });

        try m.fails("Item 2", "create_checklist", .{ .cardId = first, .name = "Half", .items = &[_]S{ "one", " " } });
        const checklist = try m.call("create_checklist", .{ .cardId = first, .name = "Steps" });
        const item = try m.call("add_checklist_item", .{ .checklistId = id(checklist), .text = "Write" });
        _ = try m.call("update_checklist_item", .{ .itemId = id(item), .done = true });
        _ = try m.call("add_comment", .{ .cardId = first, .text = "Done soon" });
        const url = "https://example.com/pull/1";
        const to = try m.call("add_link", .{ .cardId = first, .url = url, .name = "Pull request" });
        const wrong = try m.call("add_link", .{ .cardId = first, .url = "https://example.com/wrong", .name = "Wrong" });
        try m.fails("already on this card", "add_link", .{ .cardId = first, .url = url });
        try m.fails("https://", "add_link", .{ .cardId = first, .url = "javascript:alert(1)" });
        _ = try m.call("delete_link", .{ .linkId = id(wrong) });
        _ = try m.call("update_card", .{ .cardId = first, .description = "Second" });
        const card = try m.call("get_card", .{ .cardId = first });
        const history = rows(try m.call("get_card_history", .{ .cardId = first }), "history")[0];
        try equal("Second", str(card, "description"));
        try equal("Ideas", str(card, "list"));
        try expect(flag(rows(rows(card, "checklists")[0], "items")[0], "done"));
        try equal("Claude Code", str(rows(card, "comments")[0], "author"));
        try equal("Claude Code", str(history, "who"));
        const links = rows(card, "links");
        try expect(links.len == 1);
        try equal(id(to), id(links[0]));
        try equal(url, str(links[0], "url"));
        try equal("Pull request", str(links[0], "name"));
        try equal("**First**", str(try m.call("get_earlier_description", .{ .historyId = id(history) }), "text"));

        const target = .{ .type = "card", .id = first };
        try m.fails("archive", "delete", target);
        _ = try m.call("archive", target);
        const old = rows(try m.call("list_archive", empty), "items");
        try expect(old.len == 1 and eq(str(old[0], "name"), "One"));
        for ([_]S{ "restore", "archive", "delete" }) |action| _ = try m.call(action, target);
        try m.fails("doesn’t exist", "get_card", .{ .cardId = first });
        try equal("\"first\" is not a valid ID or code.", (try m.invoke("get_card", .{ .cardId = "first" }))[1]);

        const garden = try m.call("create_board", .{ .name = "Garden", .code = "grdn" });
        try equal(cat(s.url, "/b/GRDN"), str(garden, "url"));
        const yard = try m.call("update_board", .{ .boardId = "GRDN", .code = "YARD" });
        try equal("YARD", str(yard, "code"));
        try equal(cat(s.url, "/b/YARD"), str(yard, "url"));
        const y = try m.call("get_board", .{ .boardId = "grdn" });
        try equal("YARD", str(y, "code"));
        const water = try m.call("create_card", .{ .listId = lid(y, 0), .title = "Water it" });
        try equal("YARD-1", str(water, "code"));
        try equal(cat(s.url, "/b/YARD-1"), str(water, "url"));
        const found = rows(try m.call("find_cards", .{ .text = "water" }), "cards");
        try expect(found.len == 1 and eq(str(found[0], "url"), str(water, "url")));
        _ = try m.call("add_comment", .{ .cardId = "yard-1", .text = "Done" });
        _ = try m.call("archive", .{ .type = "card", .id = "GRDN-1" });
        try m.fails("has the code YARD", "create_board", .{ .name = "Other", .code = "YARD" });
        try m.fails("still leads there", "create_board", .{ .name = "Other", .code = "GRDN" });
        try m.fails("not both", "create_list", .{ .boardId = id(b), .name = "Both", .first = true, .after = li });
        try m.fails("not both", "move_card", .{ .cardId = second, .listId = li, .first = true, .after = third });
        try m.fails("a name", "attach_file", .{ .cardId = second, .name = " ", .text = "hello" });
        try expect(!has(try owner.fails(422, "GET", cards ++ "first", null), "encode"));
        const seen = try get(owner, cat(cards, second));
        try equal("Claude Code", str(field(rows(seen, "history")[0], "actor"), "name"));
    }
}

pub fn TestMCPNeedsAnAgent() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    _ = try owner.ok("PATCH", "/api/v1/settings/sign-in", .{ .localSignIn = "skip" });
    const agent, const key = try s.agent(owner, "Claude Code");
    const ping = .{ .jsonrpc = "2.0", .id = 1, .method = "tools/call", .params = .{ .name = "list_boards", .arguments = empty } };
    agent.head = &.{ accept, .{ "Mcp-Protocol-Version", versions[1] } };
    _ = try agent.ok("POST", "/mcp", ping);
    for ([_]*Client{ s.from(h.outside), s.from(h.home), owner, s.withKey("kb_nope"), s.withKey("nope") }) |cl| {
        cl.head = agent.head;
        const res = try cl.send("POST", "/mcp", ping);
        try expect(res.status == 401 and has(res.header("WWW-Authenticate"), cat(s.url, "/.well-known/oauth-protected-resource/mcp")));
    }
    owner.head = &.{};
    _ = try owner.ok("DELETE", cat(agents ++ "/", key), null);
    _ = try agent.fails(401, "POST", "/mcp", ping);
}

fn icon(owner: *Client, key: S, want: S) !void {
    for (list(try get(owner, agents))) |agent| if (eq(id(agent), key)) return equal(want, str(agent, "icon"));
    return error.NoSuchAgent;
}

pub fn TestAgentIcons() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const card = try add(owner, lid(try board(owner, "Icons"), 0), "x");
    const comments = path(cards, card, "/comments");
    for (versions) |version| {
        const agent, const key = try s.agent(owner, cat("Helper ", version));
        _ = try agent.ok("POST", comments, .{ .text = "Before" });
        try icon(owner, key, "");
        _ = try (try mcpAs(agent, "something", version)).call("list_boards", empty);
        try icon(owner, key, "");
        const stream = try owner.follow("");
        defer stream.close();
        _ = try (try mcpAs(agent, "claude-code", version)).call("list_boards", empty);
        try icon(owner, key, "claude");
        try expect(has((try stream.next()).data, "\"icon\":\"claude\""));
        for (rows(try get(owner, cat(cards, card)), "comments")) |note| try equal("claude", str(field(note, "author"), "icon"));
        _ = try (try mcpAs(agent, "codex-mcp-client", version)).call("list_boards", empty);
        try icon(owner, key, "claude");
    }
    const agent, const key = try s.agent(owner, "Codex");
    const url = cat(agents ++ "/", key);
    try icon(owner, key, "codex");
    _ = try owner.ok("PATCH", url, .{ .icon = "letter" });
    _ = try (try mcpAs(agent, "codex-mcp-client", versions[0])).call("list_boards", empty);
    try icon(owner, key, "letter");
    _ = try owner.ok("PATCH", url, .{ .name = "Nightly", .icon = "clock" });
    const said = try agent.ok("POST", comments, .{ .text = "Hi" });
    try icon(owner, key, "clock");
    try equal("clock", str(field(said, "author"), "icon"));
    _ = try owner.fails(422, "PATCH", url, .{ .icon = "https://example.com/x.png" });
    _ = try agent.fails(403, "PATCH", url, .{ .icon = "bug" });
}

fn openSchema(v: V) !void {
    switch (v) {
        .array => for (list(v)) |item| try openSchema(item),
        .object => |obj| {
            try expect(!obj.contains("properties") or !obj.contains("additionalProperties"));
            try expect(field(v, "required") != .array);
            for (obj.values()) |item| try openSchema(item);
        },
        else => {},
    }
}

pub fn TestAnswersCanGrow() !void {
    const s = try h.start(&.{});
    const agent, _ = try s.agent(try s.setup(), "Helper");
    var described: usize = 0;
    for (try (try mcp(agent, versions[0])).tools()) |tool| {
        const schema = field(tool, "outputSchema");
        if (schema == .null) continue;
        described += 1;
        try openSchema(schema);
    }
    try expect(described >= 20);
}

const local = "http://localhost/callback";
const callback = "http://localhost:4567/callback";
const approvals = "/api/v1/approvals/";
const token = "/oauth/token";

var serial: usize = 0;
pub fn fresh() S {
    serial += 1;
    return challenge(fmt("{d}-{d}-{d}", .{ c.getpid(), now(), serial }));
}
pub fn challenge(v: S) S {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(v, &digest, .{});
    return std.base64.url_safe_no_pad.Encoder.encode(h.a.alloc(u8, 43) catch unreachable, &digest);
}

fn encoded(fields: []const Pair) S {
    var out: S = "";
    for (fields, 0..) |pair, i| {
        for (fields[i + 1 ..]) |other| {
            if (eq(pair[0], other[0])) break;
        } else {
            if (pair[1].len > 0) out = fmt("{s}{s}{s}={s}", .{ out, if (out.len > 0) @as(S, "&") else "", h.escape(pair[0]), h.escape(pair[1]) });
        }
    }
    return out;
}
fn query(url: S) !V {
    var v = empty;
    var iter = std.mem.splitScalar(u8, url[(std.mem.findScalar(u8, url, '?') orelse return v) + 1 ..], '&');
    while (iter.next()) |pair| {
        const at = std.mem.findScalar(u8, pair, '=') orelse continue;
        const raw = try h.a.dupe(u8, pair[at + 1 ..]);
        std.mem.replaceScalar(u8, raw, '+', ' ');
        try v.object.put(h.a, pair[0..at], .{ .string = std.Uri.percentDecodeInPlace(raw) });
    }
    return v;
}
pub fn form(cl: *Client, url: S, fields: []const Pair) !struct { usize, V } {
    const r = try cl.raw("POST", url, encoded(fields), &.{.{ "Content-Type", "application/x-www-form-urlencoded" }});
    return .{ r.status, if (begins(r.body, "{")) parse(r.body) else .null };
}
pub fn register(cl: *Client, redirects: []const S) !S {
    return str(try cl.ok("POST", "/oauth/register", .{ .client_name = "Claude Code", .redirect_uris = redirects, .grant_types = &[_]S{"authorization_code"}, .token_endpoint_auth_method = "client_secret_post" }), "client_id");
}
pub fn ask(s: *h.Server, key: S, change: []const Pair) S {
    const fields = [_]Pair{ .{ "response_type", "code" }, .{ "client_id", key }, .{ "redirect_uri", callback }, .{ "state", "xyz" }, .{ "code_challenge", challenge(fresh()) }, .{ "code_challenge_method", "S256" }, .{ "resource", cat(s.url, "/mcp") } };
    return cat("/oauth/authorize?", encoded(std.mem.concat(h.a, Pair, &.{ &fields, change }) catch unreachable));
}
fn location(cl: *Client, url: S) !S {
    const r = try cl.send("GET", url, null);
    try expect(r.status == 303);
    return r.header("Location");
}
fn requestPath(cl: *Client, at: S) !S {
    const to = try location(cl, at);
    try expect(begins(to, "/approve?request="));
    return cat(approvals, str(try query(to), "request"));
}
pub fn approve(cl: *Client, at: S, name: S, taken: []const S) !V {
    const url = try requestPath(cl, at);
    const v = try get(cl, url);
    try equal("Claude Code", str(v, "name"));
    try equal("an app on this computer", str(v, "site"));
    for (taken) |used| try expect(has(try cl.fails(409, "POST", url, .{ .approve = true, .name = used }), "name is taken"));
    const back = str(try cl.ok("POST", url, .{ .approve = name.len > 0, .name = name }), "url");
    try expect(begins(back, callback ++ "?"));
    const q = try query(back);
    try equal("xyz", str(q, "state"));
    _ = try cl.fails(404, "POST", url, .{ .approve = name.len > 0, .name = "Again" });
    return q;
}
fn exchange(agent: *Client, key: S, code: S, verifier: S) !struct { usize, V } {
    return form(agent, token, &.{ .{ "grant_type", "authorization_code" }, .{ "code", code }, .{ "client_id", key }, .{ "code_verifier", verifier }, .{ "redirect_uri", callback }, .{ "resource", cat(agent.server.url, "/mcp") } });
}
fn refresh(agent: *Client, key: S, t: V) !struct { usize, V } {
    return form(agent, token, &.{ .{ "grant_type", "refresh_token" }, .{ "refresh_token", str(t, "refresh_token") }, .{ "client_id", key } });
}
fn again(owner: *Client, key: S, verifier: S, n: usize) !S {
    const at = ask(owner.server, key, &.{.{ "code_challenge", challenge(verifier) }});
    return str(try approve(owner, at, fmt("Claude Code {d}", .{n}), &.{ "Claude Code", " claude  code" }), "code");
}

pub fn TestApprovingAnAgent() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent = s.from(h.outside);
    const about = try get(agent, "/.well-known/oauth-protected-resource/mcp");
    const server = try get(agent, "/.well-known/oauth-authorization-server");
    try equal(cat(s.url, "/mcp"), str(about, "resource"));
    try equal(s.url, h.string(rows(about, "authorization_servers")[0]));
    try equal(s.url, str(server, "issuer"));
    try equal("S256", h.string(rows(server, "code_challenge_methods_supported")[0]));

    const key = try register(agent, &.{local});
    const no = try approve(owner, ask(s, key, &.{}), "", &.{});
    try equal("access_denied", str(no, "error"));
    try equal("", str(no, "code"));
    const q = try approve(owner, ask(s, key, &.{ .{ "scope", "whatever" }, .{ "code_challenge", challenge(fresh()) } }), "Claude Code", &.{});
    try equal(s.url, str(q, "iss"));
    const bad, const wrong = try exchange(agent, key, str(q, "code"), repeat("wrong", 12));
    try expect(bad == 400 and str(wrong, "access_token").len == 0);
    var verifier = fresh();
    const ok, const first = try exchange(agent, key, try again(owner, key, verifier, 2), verifier);
    try expect(ok == 200 and str(first, "access_token").len > 0 and str(first, "refresh_token").len > 0 and num(first, "expires_in") >= 3500);
    const use = s.withKey(str(first, "access_token"));
    _ = try (try mcp(use, versions[1])).call("create_board", .{ .name = "Approved" });
    _ = try use.fails(401, "GET", boards, null);
    _ = try s.withKey(str(first, "refresh_token")).fails(401, "POST", "/mcp", empty);
    const all = list(try get(owner, agents));
    try expect(all.len == 2 and eq(str(all[1], "name"), "Claude Code 2") and eq(str(all[1], "kind"), "approved"));

    const status, const second = try refresh(agent, key, first);
    try expect(status == 200 and str(second, "refresh_token").len > 0 and !eq(str(first, "refresh_token"), str(second, "refresh_token")));
    _ = try use.fails(401, "POST", "/mcp", empty);
    const renewed = s.withKey(str(second, "access_token"));
    _ = try (try mcp(renewed, versions[1])).call("list_boards", empty);
    // Replaying an old token ends access for both.
    try expect((try refresh(agent, key, first))[0] == 400);
    _ = try renewed.fails(401, "POST", "/mcp", empty);

    verifier = fresh();
    const code = try again(owner, key, verifier, 3);
    const issued, const third = try exchange(agent, key, code, verifier);
    try expect(issued == 200);
    const refused_code, const replay = try exchange(agent, key, code, verifier);
    try expect(refused_code == 400 and eq(str(replay, "error"), "invalid_grant"));
    _ = try s.withKey(str(third, "access_token")).fails(401, "POST", "/mcp", empty);
    try expect((try refresh(agent, key, third))[0] == 400);

    verifier = fresh();
    const last = (try exchange(agent, key, try again(owner, key, verifier, 4), verifier))[1];
    const disconnected = s.withKey(str(last, "access_token"));
    _ = try (try mcp(disconnected, versions[0])).call("list_boards", empty);
    const current = list(try get(owner, agents));
    _ = try owner.ok("DELETE", cat(agents ++ "/", id(current[current.len - 1])), null);
    _ = try disconnected.fails(401, "POST", "/mcp", empty);
    try expect((try refresh(agent, key, last))[0] == 400);
}

pub fn TestRequestsThatCantBeApproved() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent = s.from(h.outside);
    for ([_]S{ "javascript://x/%0aalert(1)", "data:text/html,x", "http://evil.example/callback", "file:///etc/passwd", "ms-msdt:///id", "search-ms://query=x", "/callback" }) |to| {
        _ = try agent.fails(400, "POST", "/oauth/register", .{ .client_name = "x", .redirect_uris = &[_]S{to} });
    }
    _ = try register(agent, &.{"cursor://anysphere.cursor-mcp/oauth/callback"});
    const key = try register(agent, &.{local});
    for ([_]Pair{ .{ "redirect_uri", "https://evil.example/callback" }, .{ "redirect_uri", "http://localhost:4567/other" }, .{ "client_id", "app_nope" } }) |change| {
        _ = try owner.fails(404, "GET", try requestPath(owner, ask(s, key, &.{change})), null);
    }
    for ([_]Pair{ .{ "resource", "https://other.example/mcp" }, .{ "response_type", "token" } }) |change| {
        const to = try location(owner, ask(s, key, &.{change}));
        try expect(begins(to, callback) and has(to, "error="));
    }
    const yes = .{ .approve = true, .name = "x" };
    for ([_][]const Pair{ &.{ .{ "code_challenge", "" }, .{ "code_challenge_method", "" } }, &.{.{ "code_challenge_method", "plain" }} }) |change| {
        const to = try location(owner, ask(s, key, change));
        const q = try query(to);
        if (begins(to, "/approve?")) {
            _ = try owner.fails(422, "POST", cat(approvals, str(q, "request")), yes);
        } else try expect(str(q, "error").len > 0);
    }
    _ = try owner.ok("PATCH", "/api/v1/settings/sign-in", .{ .localSignIn = "skip" });
    const url = try requestPath(owner, ask(s, key, &.{}));
    const other, _ = try s.agent(owner, "Other");
    _ = try s.from(h.home).fails(401, "POST", url, yes);
    _ = try other.fails(403, "POST", url, yes);
    try expect(list(try get(owner, agents)).len == 1);
}

pub fn TestWhatIsKeptOfARequest() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const key = try register(owner, &.{local});
    const first = try requestPath(owner, ask(s, key, &.{ .{ "note", "Not used" }, .{ "scope", "read" }, .{ "response_mode", "query" } }));
    const kept = try s.sql(fmt("SELECT query FROM oauth_requests WHERE id='{s}'", .{first[approvals.len..]}));
    try expect(kept.len > 0 and !has(kept, "note"));
    try expect(flag(try get(owner, first), "readOnly"));
    _ = try get(owner, try requestPath(owner, ask(s, key, &.{.{ "state", repeat("x", 7000) }})));
    _ = try owner.fails(404, "GET", try requestPath(owner, ask(s, key, &.{.{ "state", repeat("x", 9000) }})), null);
    // Seed the waiting queues just below capacity. Register and authorize over
    // HTTP so the actual server prunes both tables and keeps approved clients.
    _ = try approve(owner, ask(s, key, &.{}), "Claude Code", &.{});
    const early = try register(owner, &.{local});
    const names = "WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<4998) ";
    const tomorrow = if (h.postgres) @as(S, "now()+interval '1 day'") else "((unixepoch()+86400)*1000000)";
    _ = try s.sql(fmt("UPDATE oauth_requests SET expires_at={s}; UPDATE oauth_clients SET created_at={s};", .{
        if (h.postgres) @as(S, "now()+interval '1 minute'") else "((unixepoch()+60)*1000000)",
        if (h.postgres) @as(S, "now()-interval '1 day'") else "((unixepoch()-86400)*1000000)",
    }));
    _ = try s.sql(cat(names ++ "INSERT INTO oauth_requests(id,query,expires_at) SELECT 'request '||i,'x=1',", cat(tomorrow, " FROM n")));
    _ = try s.sql(cat(names ++ "INSERT INTO oauth_clients(id,metadata,created_at) SELECT 'client '||i,'{}',", cat(tomorrow, " FROM n")));
    const last = try register(owner, &.{local});
    const latest = try requestPath(owner, ask(s, key, &.{}));
    for ([_]S{ first[approvals.len..], "request 0", "request 4998", latest[approvals.len..] }, [_]S{ "0", "1", "1", "1" }) |name, want| try equal(want, try s.sql(fmt("SELECT count(*) FROM oauth_requests WHERE id='{s}'", .{name})));
    for ([_]S{ key, early, "client 0", "client 4998", last }, [_]S{ "1", "0", "1", "1", "1" }) |name, want| try equal(want, try s.sql(fmt("SELECT count(*) FROM oauth_clients WHERE id='{s}'", .{name})));
}

pub fn TestAgentsKnownByAnAddress() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const key = "https://agent.example/client.json";
    const record = json(.{ .client_name = "Claude Code", .redirect_uris = &[_]S{local} });
    _ = try s.sql(fmt("INSERT INTO oauth_documents(id,domain,record,expires_at) VALUES ('{s}','agent.example','{s}',{s})", .{ key, record, if (h.postgres) @as(S, "now()+interval '1 hour'") else "((unixepoch()+3600)*1000000)" }));
    try equal("access_denied", str(try approve(owner, ask(s, key, &.{}), "", &.{}), "error"));
    try expect(str(try approve(owner, ask(s, key, &.{}), "Claude Code", &.{}), "code").len > 0);
    for ([_]Pair{ .{ "resource", cat(s.url, "/COMM") }, .{ "resource", "https://other.example/mcp" }, .{ "response_type", "token" } }, [_]S{ "/approve?wrong=address", "/approve?wrong=address", "/approve?request=" }) |change, start| {
        try expect(begins(try location(s.from(h.outside), ask(s, key, &.{change})), start));
    }
}

pub fn TestLiveUpdates() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent, _ = try s.agent(owner, "Claude Code");
    const b = try board(owner, "Plans");
    const other = try board(owner, "Other");
    const after = fmt("?after={d}", .{num(b, "seq")});
    const stream = try owner.follow(path(after, "&board=", bid(b)));
    const before = now();
    const created = try agent.send("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Now" });
    try expect(created.status < 300);
    const e = try stream.next();
    try expect(now() - before <= 200);
    try equal("change", e.event);
    try equal(created.header("Boardie-Seq"), e.id);
    try expect(e.id.len != 0);
    const card = id(parse(created.body));
    const event = parse(e.data);
    try equal("card.created", str(event, "type"));
    try equal(card, str(event, "cardId"));
    try equal("Claude Code", str(field(event, "actor"), "name"));
    agent.head = &.{.{ "Boardie-Client", "mine" }};
    const renamed = try agent.send("PATCH", cat(cards, card), .{ .title = "Later" });
    try expect(renamed.status < 300);
    _ = try stream.next();
    const activity = path(boards ++ "/", bid(b), "/activity");
    const a = try get(owner, cat(activity, after));
    const events = rows(a, "events");
    const seq = renamed.header("Boardie-Seq");
    try equal(seq, fmt("{d}", .{num(a, "seq")}));
    try expect(events.len == 2);
    try equal("", str(events[0], "client"));
    try equal("mine", str(events[1], "client"));
    try equal("Later", str(events[1], "title"));
    try equal("renamed this card from “Now”", h.string(rows(events[1], "did")[0]));
    _ = try owner.ok("PATCH", cat(boards ++ "/", bid(other)), .{ .name = "Elsewhere" });
    _ = try owner.ok("POST", path(cards, card, "/archive"), null);
    const got = try stream.next();
    try expect(got.data.len > 0 and !eq(got.id, seq));
    const replay = try owner.follow(cat("?after=", seq));
    for (0..2) |_| _ = try replay.next();

    const unseen = cat(activity, "?unseen=true");
    const unread = try get(owner, unseen);
    try expect(rows(unread, "events").len == 2);
    for ([_]S{ "&after=1", "&before=1" }) |suffix| _ = try owner.fails(422, "GET", cat(unseen, suffix), null);
    const seen = cat(activity, "/seen");
    const mark = .{ .after = 0, .through = num(unread, "seq") };
    _ = try agent.fails(403, "POST", seen, mark);
    const since = fmt("?after={d}", .{mark.through});
    const device = try owner.follow(since);
    const script = try agent.follow(since);
    _ = try owner.ok("POST", seen, mark);
    _ = try owner.ok("PATCH", cat(boards ++ "/", bid(b)), .{ .name = "Next" });
    try expect(has((try device.next()).data, "\"type\":\"activity.seen\""));
    try expect(has((try script.next()).data, "\"type\":\"board.updated\""));
    try expect(rows(try get(owner, unseen), "events").len == 0);
    try equal("reset", (try (try owner.follow("?after=999999")).next()).event);
}

pub fn TestLiveUpdatesSayTheVersion() !void {
    const s = try h.start(&.{});
    const stream = try (try s.setup()).followRaw("?after=0");
    const e = try stream.next();
    try equal("ping", e.event);
    try expect(begins(e.data, "{\"seq\":") and ends(e.data, ",\"version\":\"test\"}"));
}

pub fn TestBoardsOverTheAPI() !void {
    const s = try h.start(&.{});
    const cl = try s.setup();
    const b = try board(cl, "Plans");
    const todo = lid(b, 0);
    const doing = lid(b, 1);
    const key = "0198c0de-0000-7000-8000-000000000001";
    const url = path(lists, todo, "/cards");
    const at = cards ++ key;
    _ = try cl.ok("POST", url, .{ .id = key, .title = "First", .description = "one" });
    _ = try cl.fails(409, "POST", url, .{ .id = key, .title = "Again" });
    _ = try cl.fails(422, "POST", url, .{ .title = "" });
    _ = try cl.fails(422, "GET", cards ++ "not-an-id", null);
    _ = try cl.fails(404, "GET", cat(cards, todo), null);
    _ = try cl.ok("POST", at ++ "/move", .{ .listId = doing, .first = true });
    _ = try cl.ok("PATCH", at, .{ .description = "two" });
    _ = try cl.ok("POST", at ++ "/comments", .{ .text = "Looks good" });
    const checklist = try cl.ok("POST", at ++ "/checklists", .{ .name = "Steps" });
    const item = try cl.ok("POST", path("/api/v1/checklists/", id(checklist), "/items"), .{ .text = "One" });
    _ = try cl.ok("PATCH", cat("/api/v1/items/", id(item)), .{ .done = true });
    const v = try get(cl, at);
    const card = field(v, "card");
    try equal(doing, str(card, "listId"));
    try expect(num(card, "itemsDone") == 1 and num(card, "comments") == 1);
    try equal("two", str(v, "description"));
    for (rows(v, "history")) |entry| if (flag(entry, "hasPrevious")) {
        const url2 = cat("/api/v1/history/", id(entry));
        try equal("one", str(try get(cl, cat(url2, "/description")), "text"));
        _ = try cl.ok("POST", cat(url2, "/restore"), null);
    };
    try equal("one", str(try get(cl, at), "description"));
    _ = try cl.fails(409, "DELETE", at, null);
    _ = try cl.ok("POST", at ++ "/archive", null);
    const archived = list(try get(cl, "/api/v1/archive?type=card"));
    try expect(archived.len == 1 and eq(id(archived[0]), key));
    _ = try cl.ok("DELETE", at, null);
    _ = try cl.fails(404, "GET", at, null);
}

pub fn TestQuietBoardWhileOthersAreBusy() !void {
    const s = try h.start(&.{});
    try s.inside("heartbeat=200");
    const owner = try s.setup();
    const quiet = try owner.ok("POST", boards, .{ .name = "Quiet" });
    const busy = try owner.ok("POST", boards, .{ .name = "Busy" });
    const stream = try owner.followRaw(cat("?board=", id(quiet)));
    const start = now();
    var i: usize = 0;
    while (now() - start < 1500) : (i += 1) {
        _ = try owner.ok("PATCH", cat(boards ++ "/", id(busy)), .{ .name = fmt("Busy {d}", .{i}) });
        h.sleep(20);
    }
    var n: usize = 0;
    while (n <= 20) {
        const e = stream.nextMs(5) catch |err| switch (err) {
            error.Timeout => break,
            else => return err,
        };
        if (eq(e.event, "ping")) n += 1;
    }
    try expect(n >= 4 and n <= 20);
}

pub fn TestPages() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const b = try board(owner, "Secret </script> plans");
    _ = try add(owner, lid(b, 0), "Hidden & card");
    const v = try get(owner, cat(boards ++ "/", bid(b)));
    const card = rows(v, "cards")[0];
    const code = str(card, "code");
    const boardPage = cat("/b/", str(field(v, "board"), "code"));
    const cardPage = cat("/b/", code);
    const unknown = "/b/NOPE";
    const page = try owner.send("GET", boardPage, null);
    try expect(page.status == 200 and has(page.body, "<title>Secret &lt;/script&gt; plans · Boardie</title>") and has(page.body, "Hidden \\u0026 card"));
    try expect(std.mem.count(u8, page.body, "</script>") == std.mem.count(u8, page.body, "<script"));
    try expect(has(page.header("Content-Security-Policy"), "script-src 'self' 'sha256-"));
    try equal("no-store", page.header("Cache-Control"));
    const detail = try owner.send("GET", cardPage, null);
    try expect(detail.status == 200 and has(detail.body, "<title>Hidden &amp; card · Boardie</title>"));
    _ = try owner.ok("PATCH", "/api/v1/me", .{ .name = "Owner", .color = "blue" });
    _ = try owner.ok("PATCH", "/api/v1/settings/sign-in", .{ .localSignIn = "ask" });
    for ([_]S{ cardPage, "/archive", "/for-you", "/settings", "/reset" }, [_]S{ "rest", "rest", "rest", "pages", "pages" }) |at, part| {
        const r = try owner.send("GET", at, null);
        try expect(has(r.body, path("<link rel=\"modulepreload\" crossorigin href=\"/assets/", part, "-")));
    }
    for ([_]S{ unknown, cat(cardPage, "9"), "/b/not-a-code", cat("/b/", bid(b)), cat("/b/", id(card)), cat("/c/", code), cat("/c/", id(card)) }) |at| try expect(!has(try owner.fails(404, "GET", at, null), "Hidden"));
    const stranger = s.from(h.outside);
    for ([_]S{ "/icon.svg", "/favicon.png", "/icon-192.png", "/icon-512.png", "/icon-maskable-512.png", "/apple-touch-icon.png", "/manifest.json" }) |at| {
        const r = try stranger.send("GET", at, null);
        try expect(r.status == 200 and (r.header("Cache-Control").len == 0) == eq(at, "/manifest.json"));
    }
    stranger.head = &.{.{ "Accept-Encoding", "br" }};
    const assets = try h.run(&.{ "sh", "-ec", "cd internal/web/dist/assets; for f in *.svg; do if test -f \"$f\"; then echo \"$f\"; fi; done" }, &.{}, "");
    try expect(assets.code == 0);
    var files = std.mem.tokenizeScalar(u8, assets.out, '\n');
    while (files.next()) |file| {
        const r = try stranger.send("GET", cat("/assets/", file), null);
        try equal("image/svg+xml", r.header("Content-Type"));
    }
    stranger.head = &.{};
    const plain = try stranger.send("GET", unknown, null);
    try expect(has(plain.body, path("<meta property=\"og:image\" content=\"", s.url, "/icon-maskable-512.png\">")));
    for ([_]S{ boardPage, cardPage }) |at| {
        const r = try stranger.send("GET", at, null);
        try expect(r.status == 200 and !has(r.body, "Secret"));
        try equal(plain.body, r.body);
    }
}

pub fn TestStrictTransport() !void {
    for ([_]S{ "https://boards.example.com", "https://nas.example.com:8443", "http://nas.example.com" }, [_]bool{ true, false, false }) |address, want| {
        const s = try h.start(&.{.{ "BOARDIE_URL", address }});
        const cl = s.from(h.outside);
        cl.host = address[std.mem.find(u8, address, "://").? + 3 ..];
        try expect(((try cl.send("GET", "/", null)).header("Strict-Transport-Security").len != 0) == want);
        try equal("", (try s.from(h.outside).send("GET", "/", null)).header("Strict-Transport-Security"));
    }
}

const Env = []const Pair;
fn cliEnv(url: S, key: S) []Pair {
    const dir = h.tmp();
    return h.a.dupe(Pair, &.{ .{ "XDG_CONFIG_HOME", dir }, .{ "BOARDIE_URL", url }, .{ "BOARDIE_KEY", key }, .{ "BOARDIE_BOARD", "" } }) catch unreachable;
}
pub fn cliHome(s: *h.Server, key: S) Env {
    return cliEnv(s.url, key);
}
fn argv(args: []const S) []const S {
    return std.mem.concat(h.a, S, &.{ &.{h.env("BOARDIE_TEST_CLI")}, args }) catch unreachable;
}
fn worked(env: Env, input: S, args: []const S) !S {
    const o = try h.run(argv(args), env, input);
    if (o.code != 0) {
        std.debug.print("boardie {s}: {d} {s}\n", .{ json(args), o.code, o.err });
        return error.CommandFailed;
    }
    return o.out;
}
fn refused(env: Env, code: u8, says: S, args: []const S) !void {
    const o = try h.run(argv(args), env, "");
    if (o.code != code or !has(o.err, says)) {
        std.debug.print("boardie {s}: {d} {s}, wanted {d} {s}\n", .{ json(args), o.code, o.err, code, says });
        return error.WrongRefusal;
    }
}
fn made(env: Env, args: []const S) !S {
    const key = id(parse(try worked(env, "", try std.mem.concat(h.a, S, &.{ args, &.{"--json"} }))));
    try expect(key.len != 0);
    return key;
}

pub fn TestCommandLine() !void {
    const s = try h.start(&.{});
    const you = try s.setup();
    const script, _ = try s.agent(you, "Script");
    const env = cliEnv("", "");
    try refused(env, 4, "Sign in first", &.{ "board", "list" });
    env[1][1] = s.url;
    try refused(env, 4, "not signed in", &.{ "board", "list" });
    env[2][1] = script.key;

    _ = try worked(env, "", &.{ "board", "add", "Website", "--list", "To do", "--list", "Doing", "--list", "Done" });
    _ = try worked(env, "", &.{ "board", "add", "House", "--list", "Doing", "--list", "Paint" });
    try refused(env, 3, "More than one list", &.{ "card", "add", "Fix login", "--list", "Doing" });
    try refused(env, 3, "There is no list", &.{ "card", "add", "Fix login", "--list", "Nope" });
    const card = try made(env, &.{ "card", "add", "Fix login", "--list", "doing", "--board", "website" });
    _ = try worked(env, "one\ntwo\n", &.{ "card", "add", "Second", "-l", "Doing", "-b", "Website", "-d", "-" });
    // Cards are found on any board, and what follows is looked up on the same one.
    _ = try worked(env, "", &.{ "card", "move", "Second", "--first" });
    _ = try worked(env, "", &.{ "card", "move", "fix login", "--list", "Done" });
    _ = try worked(env, "", &.{ "card", "edit", "Fix login", "--title", "Fix \x1b[31mlogin", "--description", "First" });
    _ = try worked(env, "", &.{ "card", "edit", card, "--description", "Later" });
    _ = try worked(env, "", &.{ "checklist", "add", card, "Steps", "--item", "Reproduce", "--item", "Fix" });
    try refused(env, 1, "https://", &.{ "link", "add", card, "javascript:alert(1)" });
    const link = try made(env, &.{ "link", "add", card, "https://example.com/pull/1", "--name", "Pull request" });
    try expect(has(try worked(env, "", &.{ "card", "show", card }), path("Links:\n  ", link, "  Pull request  https://example.com/pull/1\n")));
    _ = try worked(env, "", &.{ "link", "delete", link, "--yes" });
    const comment = try made(env, &.{ "comment", "add", card, "Only on Safari" });

    const pic = cat(h.tmp(), "/notes.txt");
    try h.write(pic, "hello");
    const file = try made(env, &.{ "file", "add", card, pic });
    {
        const cwd = c.open(".", c.O_DIRECTORY | c.O_CLOEXEC);
        try expect(cwd >= 0);
        defer _ = c.close(cwd);
        try expect(c.chdir(h.z(h.tmp()).ptr) == 0);
        defer _ = c.fchdir(cwd);
        _ = try worked(env, "", &.{ "file", "get", file });
        try equal("hello", try h.read("notes.txt"));
        try refused(env, 1, "already exists", &.{ "file", "get", file });
    }
    const v = parse(try worked(env, "", &.{ "card", "show", card, "--json" }));
    const item = id(rows(v, "items")[0]);
    _ = try worked(env, "", &.{ "item", "check", item });
    var seen = try worked(env, "", &.{ "card", "show", card });
    for ([_]S{ "In Done on Website", "Later", cat("[x] ", item), "Only on Safari", "notes.txt (text/plain", "Script" }) |want| try expect(has(seen, want));
    try expect(!has(seen, "\x1b"));
    for (rows(v, "history")) |entry| if (flag(entry, "hasPrevious")) {
        _ = try worked(env, "", &.{ "history", "restore", id(entry) });
        break;
    };
    seen = try worked(env, "", &.{ "card", "show", card });
    try expect(has(seen, "First"));

    // Deleting needs a yes, and an archived card.
    try refused(env, 2, "--yes", &.{ "comment", "delete", comment });
    _ = try worked(env, "", &.{ "comment", "delete", comment, "--yes" });
    try refused(env, 3, "no archived card", &.{ "card", "delete", "Second", "--yes" });
    _ = try worked(env, "", &.{ "card", "archive", "Second" });
    seen = try worked(env, "", &.{"archive"});
    try expect(has(seen, "Second"));
    try refused(env, 2, "card Second for good", &.{ "card", "delete", "Second" });
    _ = try worked(env, "", &.{ "card", "restore", "Second" });
    _ = try worked(env, "", &.{ "card", "archive", "Second" });
    _ = try worked(env, "", &.{ "card", "delete", "Second", "-y" });
    try refused(env, 2, "--limit takes a number", &.{ "list", "edit", "Paint", "--limit", "many" });
    _ = try worked(env, "", &.{ "list", "edit", "Paint", "--limit", "3" });
    seen = try worked(env, "", &.{ "board", "show", "House" });
    try expect(has(seen, "Paint (0 cards, limit 3)"));

    // A list that shows only its last cards.
    try refused(env, 2, "--show-last takes a number", &.{ "list", "edit", "Paint", "--show-last", "week" });
    _ = try worked(env, "", &.{ "card", "add", "Red wall", "-l", "Paint" });
    _ = try worked(env, "", &.{ "card", "add", "Blue wall", "-l", "Paint" });
    _ = try worked(env, "", &.{ "list", "edit", "Paint", "--show-last", "1" });
    seen = try worked(env, "", &.{ "board", "show", "House" });
    try expect(!has(seen, "Red wall") and has(seen, "Blue wall") and has(seen, "and 1 older card, see them with --list \"Paint\"") and has(seen, "Paint (2 cards"));
    seen = try worked(env, "", &.{ "board", "show", "House", "--list", "Paint" });
    try expect(has(seen, "Red wall") and !has(seen, "older"));
    _ = try worked(env, "", &.{ "list", "edit", "Paint", "--show-last", "7d" });
    seen = try worked(env, "", &.{ "board", "show", "House" });
    try expect(has(seen, "Red wall"));

    // What is assigned, and lists where the cards are done.
    _ = try worked(env, "", &.{ "card", "edit", "Red wall", "--assign", "me" });
    seen = try worked(env, "", &.{ "card", "assigned" });
    try expect(has(seen, "Red wall  in Paint on House") and !has(seen, "Blue wall"));
    _ = try worked(env, "", &.{ "card", "edit", "Blue wall", "--due", "2027-01-15" });
    seen = try worked(env, "", &.{ "card", "show", "Blue wall" });
    try expect(has(seen, "Due 2027-01-15"));
    seen = try worked(env, "", &.{ "board", "show", "House" });
    try expect(has(seen, "due 2027-01-15"));
    _ = try worked(env, "", &.{ "card", "edit", "Blue wall", "--due", "" });
    _ = try worked(env, "", &.{ "card", "edit", "Blue wall", "--add-label", "room:hall", "--add-label", "big" });
    seen = try worked(env, "", &.{ "card", "show", "Blue wall" });
    try expect(has(seen, "Labels: big, room:hall"));
    try refused(env, 2, "flag", &.{ "view", "add", "Hall", "--board", "House" });
    _ = try worked(env, "", &.{ "view", "add", "Hall work", "--label", "room:hall", "--label", "big", "--all-labels", "--board", "House" });
    _ = try worked(env, "", &.{ "view", "add", "Mine", "--person", "me", "--due", "soon", "--board", "House" });
    _ = try worked(env, "", &.{ "view", "edit", "mine", "--first", "--name", "My week", "--board", "House" });
    seen = try worked(env, "", &.{ "view", "list", "House" });
    try expect(std.mem.find(u8, seen, "My week").? < std.mem.find(u8, seen, "Hall work").? and has(seen, "1 card ") and has(seen, "/hall-work"));
    for ([_]S{ "hall work", "Hall-Work" }) |view| {
        seen = try worked(env, "", &.{ "board", "show", "House", "--view", view });
        try expect(has(seen, "Blue wall") and !has(seen, "Red wall"));
    }
    try refused(env, 3, "no view", &.{ "board", "show", "House", "--view", "nope" });
    _ = try worked(env, "", &.{ "view", "edit", "Hall work", "--label", "big", "--board", "House" });
    _ = try worked(env, "", &.{ "view", "delete", "my week", "--yes", "--board", "House" });
    seen = try worked(env, "", &.{ "view", "list", "House", "--json" });
    try expect(!has(seen, "My week") and has(seen, "\"big\"") and !has(seen, "room:hall"));
    _ = try worked(env, "", &.{ "label", "edit", "room:hall", "--name", "kitchen", "--color", "red", "--board", "House" });
    _ = try worked(env, "", &.{ "label", "edit", "big", "--name", "huge", "--board", "House" });
    seen = try worked(env, "", &.{ "label", "list", "House" });
    try expect(has(seen, "huge") and has(seen, "red") and has(seen, "1 card") and has(seen, "kitchen") and !has(seen, "hall"));
    _ = try worked(env, "", &.{ "card", "edit", "Blue wall", "--remove-label", "room", "--remove-label", "huge" });
    seen = try worked(env, "", &.{ "label", "list", "House" });
    try expect(has(seen, "No card on this board has a label."));
    _ = try worked(env, "", &.{ "list", "edit", "Paint", "--done" });
    seen = try worked(env, "", &.{ "card", "assigned" });
    try expect(has(seen, "No card is waiting.") and has(seen, "and 1 in Paint on House"));
    seen = try worked(env, "", &.{ "board", "show", "House" });
    try expect(has(seen, "limit 3, done)"));
    _ = try worked(env, "", &.{ "list", "edit", "Paint", "--done=false" });
    seen = try worked(env, "", &.{ "card", "assigned" });
    try expect(has(seen, "Red wall"));

    // Codes, former codes and short links.
    _ = try worked(env, "", &.{ "board", "add", "Garden", "--code", "grdn", "--list", "Beds" });
    seen = try worked(env, "", &.{ "card", "add", "Water it", "-l", "Beds", "-b", "GRDN" });
    try expect(has(seen, path("GRDN-1  ", s.url, "/b/GRDN-1")));
    _ = try worked(env, "", &.{ "card", "add", "COVID-19", "-l", "Beds", "-b", "garden" });
    _ = try worked(env, "", &.{ "board", "edit", "GRDN", "--code", "YARD" });
    for ([_]S{ "yard-1", "GRDN-1", "Water it", cat(s.url, "/b/YARD-1"), cat(s.url, "/b/grdn-1/") }) |ref| {
        seen = try worked(env, "", &.{ "card", "show", ref });
        try expect(has(seen, "YARD-1  ") and has(seen, "In Beds on Garden"));
    }
    _ = try worked(env, "", &.{ "card", "show", "COVID-19" });
    // The same code can be on another Boardie.
    for ([_][]const S{
        &.{ "card", "edit", "https://other.example.com/b/YARD-1", "--title", "Wrong" },
        &.{ "card", "delete", "https://other.example.com/b/YARD-1", "--yes" },
        &.{ "board", "show", "http://127.0.0.1:1/b/YARD" },
    }) |args| try refused(env, 2, cat("this command works on ", s.url), args);
    _ = try worked(env, "", &.{ "card", "add", "https://other.example.com/article", "-l", "Beds", "-b", "GRDN" });
    _ = try worked(env, "", &.{ "card", "show", "https://other.example.com/article" }); // only a title
    try refused(env, 3, "no board called", &.{ "board", "show", cat(s.url, "/b/YARD-1") });
    try refused(env, 3, "no card called", &.{ "card", "show", cat(s.url, "/b/YARD") });
    _ = try worked(env, "", &.{ "card", "move", "YARD-2", "--first" });
    _ = try worked(env, "", &.{ "card", "move", "YARD-2", "--after", "YARD-1" });
    for ([_]S{ "YARD", "grdn", cat(s.url, "/b/YARD") }) |ref| {
        seen = try worked(env, "", &.{ "board", "show", ref });
        try expect(has(seen, "  YARD-1  Water it"));
    }
    _ = try worked(env, "", &.{ "board", "add", "Yard", "--code", "OTHER" });
    try refused(env, 3, "OTHER  Yard", &.{ "board", "show", "yard" }); // one's code, the other's name
    _ = try worked(env, "", &.{ "card", "archive", "YARD-1" });
    _ = try worked(env, "", &.{ "card", "restore", "yard-1" });

    env[2][1] = "kb_wrong";
    try refused(env, 4, "Sign in with: boardie login", &.{ "board", "list" });
}

fn login(owner: *Client, env: Env, read_only: bool) !void {
    const url = owner.server.url;
    const args: []const S = if (read_only) &.{ "login", url, "--read-only" } else &.{ "login", url, "--name", "Shell" };
    const p = try h.spawn(argv(args), env, "");
    var running = true;
    defer if (running) p.stop();
    var at: S = "";
    for (0..100) |_| {
        var words = std.mem.tokenizeAny(u8, try h.read(p.err), " \r\n\t");
        while (words.next()) |word| if (begins(word, cat(url, "/oauth/authorize?"))) {
            at = word[url.len..];
            break;
        };
        if (at.len > 0) break;
        h.sleep(50);
    }
    try expect(at.len != 0);
    const page = try requestPath(owner, at);
    if (read_only) try expect(flag(try get(owner, page), "readOnly"));
    const answer = if (read_only) try owner.ok("POST", page, .{ .approve = true, .name = "Shell", .readOnly = true }) else try owner.ok("POST", page, .{ .approve = true, .name = "Shell" });
    const back = str(answer, "url");
    try expect(begins(back, "http://127.0.0.1:") or begins(back, "http://localhost:"));
    const res = try h.run(&.{ "curl", "-sSL", "-m", "5", "-o", "/dev/null", "-w", "%{http_code} %{url_effective}", back }, &.{}, "");
    try equal(path("200 ", url, "/sign-in?cli=connected"), res.out);
    const result = try p.wait();
    running = false;
    try expect(result.code == 0);
    if (read_only) try expect(has(result.out, "with read-only access"));
}

pub fn TestCommandLineSignIn() !void {
    const s = try h.start(&.{});
    const you = try s.setup();
    const env = cliEnv("", "");
    const file = cat(env[0][1], "/boardie/login.json");
    try login(you, env, false);
    _ = try worked(env, "", &.{ "board", "add", "Mine" });
    try equal("600\n", (try h.run(&.{ "stat", "-c", "%a", file }, &.{}, "")).out);

    // All eight commands share the same expired token and must renew it once.
    var v = parse(try h.read(file));
    const t = v.object.getPtr("token").?;
    try t.object.put(h.a, "expiry", .{ .string = "2000-01-01T00:00:00Z" });
    try h.write(file, json(v));
    var children: [8]h.Process = undefined;
    var count: usize = 0;
    defer for (children[0..count]) |p| p.stop();
    for (&children) |*child| {
        child.* = try h.spawn(argv(&.{ "board", "list" }), env, "");
        count += 1;
    }
    for (&children) |*child| {
        const result = try child.wait();
        child.pid = 0;
        try expect(result.code == 0);
    }
    const person = field(try get(you, "/api/v1/session"), "person");
    try expect(has(try worked(env, "", &.{ "status", "--json" }), path("\"person\": \"", str(person, "name"), "\"")));
    env[1][1] = "http://127.0.0.1:1";
    try refused(env, 4, "not signed in to http://127.0.0.1:1", &.{ "board", "list" });
    env[1][1] = "";
    const renewed = try h.read(file);
    _ = try worked(env, "", &.{"logout"});
    try refused(env, 4, "Sign in first", &.{"status"});
    try h.write(file, renewed);
    try refused(env, 4, "Sign in with: boardie login", &.{"status"});
}

const noChanges = "You have read-only access";
pub fn TestCommandLineReadOnly() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    _ = try add(owner, lid(try board(owner, "Plans"), 0), "Write it down");
    const env = cliEnv("", "");
    try refused(env, 2, "read-only", &.{ "login", s.url, "--read-only", "--with-key" });
    try login(owner, env, true);
    try expect(has(try worked(env, "", &.{"status"}), "read-only access to 1 board."));
    try expect(has(try worked(env, "", &.{ "status", "--json" }), "\"readOnly\": true"));
    _ = try worked(env, "", &.{ "board", "show", "Plans" });
    try refused(env, 1, noChanges, &.{ "card", "add", "Nope", "--list", "To do", "--board", "Plans" });
    try refused(env, 1, noChanges, &.{ "card", "archive", "Write it down", "--board", "Plans" });
}

fn valid(args: []const S) !bool {
    const cmd = try std.mem.concat(h.a, S, &.{ &.{"--validate"}, args });
    return (try h.run(argv(cmd), &.{}, "")).code == 0;
}
fn checkCommand(line: S) !void {
    // What the shell does with a file or another program isn't part of the command.
    const end = @min(std.mem.find(u8, line, " < ") orelse line.len, std.mem.find(u8, line, " | ") orelse line.len);
    var rest = line["boardie ".len..end];
    var args: std.ArrayList(S) = .empty;
    while (rest.len > 0) {
        rest = std.mem.trimStart(u8, rest, " \t\r\n");
        if (rest.len == 0) break;
        const n = if (rest[0] == '"') (std.mem.findScalarPos(u8, rest, 1, '"') orelse return error.UnclosedQuote) + 1 else std.mem.findAny(u8, rest, " \t\r\n") orelse rest.len;
        try args.append(h.a, std.mem.trim(u8, rest[0..n], "\""));
        rest = rest[n..];
    }
    if (try valid(args.items)) return;
    if (args.items.len == 2) {
        try args.append(h.a, "x");
        if (try valid(args.items)) return;
    }
    std.debug.print("invalid command: {s}\n", .{line});
    return error.BadExample;
}

pub fn TestCommandsInGuides() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    _ = try owner.ok("POST", boards, .{ .name = "Secret plans" });
    const guide = try s.from("").send("GET", "/agents.md", null);
    try expect(guide.status == 200 and begins(guide.header("Content-Type"), "text/markdown"));
    const text = guide.body;
    try expect(has(text, s.url) and has(text, "/skills/boardie/SKILL.md\n") and !has(text, "{{") and !has(text, "Secret") and !has(text, h.email));
    for ([_]S{ try worked(&.{}, "", &.{"--examples"}), text, try h.read("skills/boardie/SKILL.md"), try h.read("docs/cli.md"), try h.read("docs/agents.md") }, 0..) |doc, i| {
        var n: usize = 0;
        var lines = std.mem.splitScalar(u8, doc, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r\t");
            if (!begins(line, "boardie ")) continue;
            try checkCommand(line);
            n += 1;
        }
        const flat = try h.a.dupe(u8, doc);
        std.mem.replaceScalar(u8, flat, '\n', ' ');
        var start: usize = 0;
        while (std.mem.findPos(u8, flat, start, "\x60boardie ")) |pos| {
            const end = std.mem.findScalarPos(u8, flat, pos + 1, '\x60') orelse break;
            try checkCommand(flat[pos + 1 .. end]);
            start = end + 1;
            n += 1;
        }
        try expect(n > 0 or i == 4);
    }
    try expect(!try valid(&.{ "card", "add", "x", "--lisst", "y" }));
    try expect(!try valid(&.{ "card", "create", "x" }));
}

pub const Watch = struct {
    p: h.Process,
    pub fn stop(w: *Watch) void {
        w.p.stop();
        w.p.pid = 0;
    }
    pub fn until(w: *Watch, stderr: bool, want: S) !void {
        for (0..200) |_| {
            if (has(try h.read(if (stderr) w.p.err else w.p.out), want)) return;
            h.sleep(50);
        }
        std.debug.print("never saw {s}\n{s}\n{s}\n", .{ want, try h.read(w.p.out), try h.read(w.p.err) });
        return error.Timeout;
    }
    fn ready(w: *Watch) !void {
        try w.until(true, "Watching for changes after ");
    }
    fn finish(w: *Watch, code: u8) !S {
        defer w.stop();
        for (0..200) |_| {
            var status: c_int = 0;
            if (c.waitpid(w.p.pid, &status, c.WNOHANG) == w.p.pid) {
                w.p.pid = 0;
                if (status != @as(c_int, code) << 8) {
                    std.debug.print("watch status {d}, expected exit {d}: {s}\n", .{ status, code, try h.read(w.p.err) });
                    return error.BadExit;
                }
                return h.read(w.p.out);
            }
            h.sleep(50);
        }
        return error.Timeout;
    }
    fn result(w: *Watch, want: S) !V {
        const r = parse(try w.finish(0));
        var told: S = "";
        for (rows(r, "events")) |e| told = describe(told, e);
        try equal(want, told);
        return r;
    }
};
fn describe(prev: S, e: V) S {
    return fmt("{s}{s}{s} {s}", .{ prev, if (prev.len == 0) @as(S, "") else ", ", str(e, "type"), str(e, "code") });
}
pub fn watch(env: Env, args: []const S) !*Watch {
    const w = try h.a.create(Watch);
    w.* = .{ .p = try h.spawn(argv(try std.mem.concat(h.a, S, &.{ &.{"watch"}, args })), env, "") };
    return w;
}

// A loopback relay lets us cut active event streams while the owner keeps
// writing to the server. During the outage new connections get a 502.
const Relay = struct {
    listener: c_int,
    target: c.struct_sockaddr_in,
    url: S,
    thread: std.Thread = undefined,
    down: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    fn start(server: *h.Server) !*Relay {
        const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = c.close(fd);
        var addr = std.mem.zeroes(c.struct_sockaddr_in);
        addr.sin_family = c.AF_INET;
        addr.sin_addr.s_addr = c.htonl(0x7f000001);
        var len: c.socklen_t = @sizeOf(c.struct_sockaddr_in);
        if (c.bind(fd, @ptrCast(&addr), len) != 0 or c.listen(fd, 20) != 0 or c.getsockname(fd, @ptrCast(&addr), &len) != 0) return error.Bind;
        const url = fmt("http://127.0.0.1:{d}", .{c.ntohs(addr.sin_port)});
        addr.sin_port = c.htons(try std.fmt.parseInt(u16, server.address[std.mem.findScalar(u8, server.address, ':').? + 1 ..], 10));
        const r = try h.a.create(Relay);
        r.* = .{ .listener = fd, .target = addr, .url = url };
        r.thread = try std.Thread.spawn(.{}, serve, .{r});
        return r;
    }
    fn stop(r: *Relay) void {
        r.done.store(true, .release);
        r.thread.join();
        _ = c.close(r.listener);
    }
    fn serve(r: *Relay) void {
        var fds: [65]c.pollfd = undefined;
        for (&fds) |*fd| fd.* = .{ .fd = -1, .events = c.POLLIN, .revents = 0 };
        fds[0].fd = r.listener;
        defer for (fds[1..]) |fd| {
            if (fd.fd >= 0) _ = c.close(fd.fd);
        };
        while (!r.done.load(.acquire)) {
            if (c.poll(&fds, fds.len, 20) < 0) return;
            const down = r.down.load(.acquire);
            for (0..32) |i| {
                const front = &fds[1 + 2 * i];
                const back = &fds[2 + 2 * i];
                if (front.fd < 0) continue;
                if (down or !relay(front.*, back.fd) or !relay(back.*, front.fd)) {
                    _ = c.close(front.fd);
                    _ = c.close(back.fd);
                    front.fd = -1;
                    back.fd = -1;
                }
            }
            if (fds[0].revents == 0) continue;
            const fd = c.accept4(r.listener, null, null, c.SOCK_CLOEXEC);
            if (fd < 0) continue;
            if (down) {
                const reply = "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                _ = c.send(fd, reply.ptr, reply.len, c.MSG_NOSIGNAL);
                _ = c.close(fd);
                continue;
            }
            const back = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
            if (back < 0 or c.connect(back, @ptrCast(&r.target), @sizeOf(c.struct_sockaddr_in)) != 0) {
                _ = c.close(fd);
                _ = c.close(back);
                continue;
            }
            for (0..32) |i| {
                if (fds[1 + 2 * i].fd >= 0) continue;
                fds[1 + 2 * i].fd = fd;
                fds[2 + 2 * i].fd = back;
                break;
            } else {
                _ = c.close(fd);
                _ = c.close(back);
            }
        }
    }
    fn relay(from: c.pollfd, to: c_int) bool {
        if (from.revents == 0) return true;
        var buf: [16384]u8 = undefined;
        const n = c.read(from.fd, &buf, buf.len);
        return n > 0 and c.send(to, &buf, @intCast(n), c.MSG_NOSIGNAL) == n;
    }
};

fn say(cl: *Client, card: S, text: S) !void {
    _ = try cl.ok("POST", path(cards, card, "/comments"), .{ .text = text });
}
fn watchSince(env: Env, seq: i64) !S {
    const w = try watch(env, &.{ "WEB", "--only", "comments", "--by", "people", "--once", "--json", "--since", fmt("{d}", .{seq}) });
    return w.finish(0);
}

pub fn TestWatch() !void {
    const s = try h.start(&.{});
    const you = try s.setup();
    const script, const key = try s.agent(you, "Script");
    const relay = try Relay.start(s);
    defer relay.stop();
    const env = cliEnv(relay.url, script.key);
    _ = try worked(env, "", &.{ "board", "add", "Website", "--code", "WEB", "--list", "Doing" });
    _ = try worked(env, "", &.{ "board", "add", "House", "--code", "HOUSE", "--list", "Paint" });
    const card = try made(env, &.{ "card", "add", "Fix login", "-l", "Doing" });
    const other = try made(env, &.{ "card", "add", "Hallway", "-l", "Paint" });
    try refused(env, 2, "--only takes", &.{ "watch", "WEB", "--only", "comment" });
    try refused(env, 2, "--by takes", &.{ "watch", "WEB", "--by", "me" });
    try refused(env, 2, "--since takes", &.{ "watch", "WEB", "--since", "-5" });
    try refused(env, 3, "no board called", &.{ "watch", "Nope" });
    const all = try watch(env, &.{});
    defer all.stop();
    const web = try watch(env, &.{ "web", "--only", "comments,files", "--by", "people", "--json" });
    defer web.stop();
    const bots = try watch(env, &.{ "WEB", "--by", "agents" });
    defer bots.stop();
    for ([_]*Watch{ all, web, bots }) |w| try w.ready();
    _ = try worked(env, "", &.{ "comment", "add", card, "By a script" });
    try say(you, other, "Which color?");
    try say(you, card, "One \x1b[31m**red**");
    _ = try worked(env, "", &.{ "list", "add", "Done", "-b", "WEB" });
    try all.until(false, "WEB-1 Fix login  Owner commented: One [31mred\n");
    try all.until(false, "HOUSE-1 Hallway  Owner commented: Which color?\n");
    try all.until(false, "Website  Script added the list");
    try bots.until(false, "Script added the list");
    const output = try h.read(bots.p.out);
    try expect(has(output, "Script commented: By a script") and !has(output, "Owner"));

    relay.down.store(true, .release);
    try say(you, card, "While away");
    try web.until(true, "Trying again until it works.");
    relay.down.store(false, .release);
    try web.until(true, "Connected again.");
    try web.until(false, "While away");
    var lines = std.mem.tokenizeScalar(u8, try h.read(web.p.out), '\n');
    const one = lines.next().?;
    const two = lines.next().?;
    try expect(lines.next() == null);
    const first = parse(one);
    try equal("comment.created", str(first, "type"));
    try equal(cat(one, "\n"), try watchSince(env, num(first, "seq") - 1));
    try equal(cat(two, "\n"), try watchSince(env, num(first, "seq")));
    const reset = try watchSince(env, 999999);
    try expect(begins(reset, "{\"seq\":") and ends(reset, "\"type\":\"reset\"}\n"));
    const house = try watch(env, &.{ "HOUSE", "--by", "people" });
    defer house.stop();
    try house.ready();
    _ = try worked(env, "", &.{ "board", "archive", "HOUSE" });
    _ = try worked(env, "", &.{ "board", "delete", "HOUSE", "--yes" });
    try equal("", try house.finish(3));
    try expect(has(try h.read(house.p.err), "was deleted"));
    _ = try you.ok("DELETE", cat(agents ++ "/", key), null);
    _ = try web.finish(4);
}

const Flow = struct {
    you: *Client,
    script: *Client,
    env: Env,
    b: V,
    fn start() !Flow {
        const s = try h.start(&.{});
        const you = try s.setup();
        const script, _ = try s.agent(you, "Script");
        const env = cliHome(s, script.key);
        _ = try worked(env, "", &.{ "board", "add", "Website", "--code", "WEB", "--list", "Ideas", "--list", "To do", "--list", "Doing", "--list", "Waiting" });
        return .{ .env = env, .you = you, .script = script, .b = try get(you, boards ++ "/WEB") };
    }
    fn seq(f: Flow) !S {
        return fmt("{d}", .{num(try get(f.you, boards ++ "/WEB"), "seq")});
    }
    fn li(f: Flow, name: S) S {
        for (rows(f.b, "lists")) |v| if (eq(str(v, "name"), name)) return id(v);
        unreachable;
    }
    fn create(f: Flow, name: S, title: S) !void {
        _ = try add(f.you, f.li(name), title);
    }
    fn move(f: Flow, by: *Client, card: S, name: S) !void {
        _ = try by.ok("POST", path(cards, card, "/move"), .{ .listId = f.li(name) });
    }
};

pub fn TestWatchLists() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    try f.create("Waiting", "Two");
    try refused(f.env, 3, "no list called", &.{ "watch", "WEB", "--into", "Nope" });
    try refused(f.env, 3, "no list called", &.{ "watch", "WEB", "--into", "01890a5d-ac96-774b-bcce-b302099a8057" });
    try refused(f.env, 2, "--only takes", &.{ "watch", "WEB", "--only", "comment.made" });
    try refused(f.env, 2, "--quiet takes", &.{ "watch", "WEB", "--quiet", "0" });
    const selected = try watch(f.env, &.{ "WEB", "--into", "to do", "--out-of", f.li("Waiting"), "--only", "comment.created", "--json" });
    defer selected.stop();
    const people = try watch(f.env, &.{ "--into", "To do", "--by", "people" });
    defer people.stop();
    try selected.ready();
    try people.ready();
    try f.move(f.you, "WEB-1", "Doing");
    try f.move(f.you, "WEB-1", "To do");
    try f.move(f.you, "WEB-1", "To do");
    try f.move(f.script, "WEB-2", "To do");
    try f.move(f.you, "WEB-2", "Waiting");
    _ = try f.you.ok("POST", cards ++ "WEB-2/archive", null);
    try f.create("To do", "Three");
    const comment = try f.you.ok("POST", cards ++ "WEB-3/comments", .{ .text = "Hello" });
    _ = try f.you.ok("PATCH", cat("/api/v1/comments/", id(comment)), .{ .text = "Hello again" });
    try f.create("To do", "Four");
    try selected.until(false, "WEB-4");
    try people.until(false, "WEB-4");
    var lines = std.mem.tokenizeScalar(u8, try h.read(selected.p.out), '\n');
    var got: S = "";
    while (lines.next()) |line| {
        const e = parse(line);
        got = describe(got, e);
        if (field(e, "from") != .null) got = path(got, " from ", str(field(e, "from"), "name"));
    }
    try equal("card.moved WEB-1 from Doing, card.moved WEB-2 from Waiting, card.archived WEB-2, card.created WEB-3, comment.created WEB-3, card.created WEB-4", got);
    const out = try h.read(people.p.out);
    try expect(has(out, "WEB-1 One  Owner moved this card to To do, from Doing\n") and !has(out, "WEB-2"));
    const todo = cat(lists, f.li("To do"));
    _ = try f.you.ok("POST", cat(todo, "/archive"), null);
    _ = try f.you.ok("DELETE", todo, null);
    _ = try selected.finish(3);
}

pub fn TestWatchQuiet() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    try f.create("Ideas", "Two");
    try f.create("Waiting", "Three");
    try f.create("To do", "Four");
    const args = [_]S{ "WEB", "--into", "To do", "--out-of", "Waiting", "--only", "comment.created", "--by", "people", "--once", "--json", "--quiet", "2" };
    const w = try watch(f.env, &args);
    defer w.stop();
    try w.ready();
    try f.move(f.you, "WEB-4", "Doing");
    try f.move(f.you, "WEB-4", "To do");
    try f.move(f.you, "WEB-3", "Doing");
    try f.move(f.you, "WEB-3", "Waiting");
    try f.move(f.you, "WEB-1", "To do");
    try f.move(f.you, "WEB-2", "To do");
    try f.move(f.script, "WEB-2", "Doing");
    h.sleep(1200);
    _ = try f.you.ok("PATCH", cards ++ "WEB-1", .{ .description = "Still writing" });
    h.sleep(1200);
    try equal("", try h.read(w.p.out));
    try say(f.you, "WEB-1", "Done");
    const r = try w.result("card.moved WEB-1, comment.created WEB-1");
    try equal("changes", str(r, "type"));
    try expect(num(r, "seq") == num(rows(r, "events")[1], "seq"));

    const after = fmt("{d}", .{num(r, "seq")});
    try f.move(f.you, "WEB-3", "Doing");
    try f.create("To do", "Five");
    h.sleep(2500);
    try f.create("To do", "Six");
    try f.move(f.script, "WEB-6", "Doing");
    _ = try (try watch(f.env, &(args ++ [_]S{ "--since", after }))).result("card.moved WEB-3, card.created WEB-5");
    const later = try f.seq();
    try f.move(f.you, "WEB-1", "Doing");
    h.sleep(2500);
    try f.move(f.you, "WEB-1", "To do");
    _ = try (try watch(f.env, &(args ++ [_]S{ "--since", later }))).result("card.moved WEB-1");
}

pub fn TestWatchRemembers() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    const file = cat(h.tmp(), "/seq");
    const args = [_]S{ "WEB", "--only", "comment.created", "--once", "--remember", file };
    try refused(f.env, 2, "since remember", &.{ "watch", "WEB", "--since", "1", "--remember", file });
    try say(f.you, "WEB-1", "Before");
    const w = try watch(f.env, &args);
    defer w.stop();
    try w.ready();
    try say(f.you, "WEB-1", "First");
    try expect(has(try w.finish(0), ": First\n"));
    try say(f.you, "WEB-1", "Second");
    try say(f.you, "WEB-1", "Third");
    for ([_]S{ "Second", "Third" }) |want| {
        const out = try (try watch(f.env, &args)).finish(0);
        try expect(has(out, path(": ", want, "\n")) and std.mem.count(u8, out, "\n") == 1);
    }
    const waiting = try watch(f.env, &args);
    defer waiting.stop();
    try waiting.ready();
    try h.write(file, "notes");
    try refused(f.env, 2, "something else in it", &([_]S{"watch"} ++ args));
}

pub fn TestWatchWithoutSignIn() !void {
    const s = try h.start(&.{.{ "BOARDIE_TRUSTED_PROXIES", "" }});
    const near = s.from("");
    _ = try near.ok("POST", "/api/v1/setup/skip", null);
    _ = try near.ok("POST", boards, .{ .name = "Website", .code = "WEB" });
    try refused(cliHome(s, ""), 4, "not signed in", &.{ "watch", "WEB" });
    try refused(cliHome(s, "made-up"), 4, "", &.{ "watch", "WEB" });
}

const upload = @import("files.zig").upload;
pub fn reader(owner: *Client, name: S) !struct { *Client, S } {
    const v = try owner.ok("POST", agents, .{ .name = name, .readOnly = true });
    try expect(flag(field(v, "agent"), "readOnly"));
    return .{ owner.server.withKey(str(v, "key")), id(field(v, "agent")) };
}

pub fn TestReadOnlyAccess() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const cl, const key = try reader(owner, "Watcher");
    const b = try board(owner, "Plans");
    const card = try add(owner, lid(b, 0), "Write it down");
    try say(owner, card, "Hello");
    _, const file = try upload(owner, card, "", "notes.txt", "some text");
    const boardUrl = cat(boards ++ "/", bid(b));
    const cardUrl = cat(cards, card);
    const before = num(try get(owner, boardUrl), "seq");
    const stream = try cl.follow("");
    for ([_]S{ boards, boardUrl, cat(boardUrl, "/activity"), cardUrl, cat(cardUrl, "/history"), "/api/v1/cards?text=write", "/api/v1/archive" }) |at| _ = try get(cl, at);
    const download = try cl.send("GET", path("/api/v1/attachments/", id(file), "/file"), null);
    try expect(download.status == 200);
    try equal("some text", download.body);
    try expect(flag(try get(cl, "/api/v1/session"), "readOnly"));

    // Include new write endpoints and tools automatically.
    const paths = field(try get(cl, "/api/openapi.json"), "paths").object;
    var tried: usize = 0;
    for (paths.keys(), paths.values()) |url, methods| {
        var at = url;
        while (std.mem.findScalar(u8, at, '{')) |start| {
            const end = std.mem.findScalarPos(u8, at, start, '}').?;
            at = path(at[0..start], card, at[end + 1 ..]);
        }
        for (methods.object.keys()) |method| {
            const verb = try std.ascii.allocUpperString(h.a, method);
            if (eq(verb, "GET")) continue;
            tried += 1;
            try expect(has(try cl.fails(403, verb, at, empty), noChanges));
        }
    }
    try expect(tried >= 40);
    try expect((try upload(cl, card, "", "more.txt", "more"))[0] == 403);
    for (versions) |version| {
        const m = try mcpAs(cl, "codex-mcp-client", version);
        _ = try m.call("list_boards", empty);
        _ = try m.call("get_board", .{ .boardId = bid(b) });
        _ = try m.call("get_card", .{ .cardId = card });
        _ = try m.call("find_cards", .{ .text = "write" });
        _ = try m.call("assigned_cards", empty);
        try equal("some text", (try m.invoke("get_attachment", .{ .attachmentId = id(file) }))[1]);
        var reads: usize = 0;
        var changes: usize = 0;
        for (try m.tools()) |tool| {
            const name = str(tool, "name");
            if (flag(field(tool, "annotations"), "readOnlyHint")) {
                reads += 1;
                _, const text = try m.invoke(name, .{ .historyId = card, .cardId = card, .boardId = bid(b), .attachmentId = id(file) });
                try expect(!has(text, noChanges));
            } else {
                changes += 1;
                try m.fails(noChanges, name, empty);
            }
        }
        try expect(reads >= 7 and changes >= 20);
    }
    const all = list(try get(owner, agents));
    try expect(all.len == 1 and eq(str(all[0], "icon"), "codex") and flag(all[0], "readOnly"));
    try expect(num(try get(owner, boardUrl), "seq") == before + 1);
    const url = cat(agents ++ "/", key);
    _ = try cl.fails(403, "PATCH", url, .{ .readOnly = false });
    _ = try owner.ok("PATCH", url, .{ .readOnly = false });
    const m = try mcp(cl, versions[0]);
    _ = try m.call("add_comment", .{ .cardId = card, .text = "Hi" });
    _ = try cl.ok("PATCH", cardUrl, .{ .title = "Written" });
    _ = try owner.ok("PATCH", url, .{ .name = "Looker" });
    _ = try cl.ok("PATCH", cardUrl, .{ .title = "Written down" });
    _ = try owner.ok("PATCH", url, .{ .readOnly = true });
    try m.fails(noChanges, "add_comment", .{ .cardId = card, .text = "Hi" });
    _ = try cl.fails(403, "PATCH", cardUrl, .{ .title = "Written" });
    while (!eq((try stream.next()).event, "change")) {}
}

pub fn TestAskingForReadOnlyAccess() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent = s.from(h.outside);
    const key = try register(agent, &.{local});
    var last: V = .null;
    const Case = struct { S, ?bool, bool, bool };
    for ([_]Case{
        .{ "", null, false, false },   .{ "openid offline_access", null, false, false }, .{ "read write", null, false, false },
        .{ "read", null, true, true }, .{ "read", false, true, false },                  .{ "write", true, false, true },
        .{ "read", null, true, true },
    }, 1..) |test_case, n| {
        const scope, const answer, const asked, const got = test_case;
        const verifier = fresh();
        const at = try requestPath(owner, ask(s, key, &.{ .{ "scope", scope }, .{ "code_challenge", challenge(verifier) } }));
        try expect(flag(try get(owner, at), "readOnly") == asked);
        var body = parse(json(.{ .approve = true, .name = cat("Agent ", repeat("I", n)) }));
        if (answer) |v| try body.object.put(h.a, "readOnly", .{ .bool = v });
        const q = try query(str(try owner.ok("POST", at, body), "url"));
        const status, const tokens = try exchange(agent, key, str(q, "code"), verifier);
        try expect(status == 200);
        last = tokens;
        const m = try mcp(s.withKey(str(tokens, "access_token")), versions[1]);
        const r, const text = try m.invoke("create_board", .{ .name = "Mine" });
        try expect(flag(r, "isError") == got and (!got or has(text, noChanges)));
    }
    const status, const renewed = try form(agent, token, &.{ .{ "grant_type", "refresh_token" }, .{ "refresh_token", str(last, "refresh_token") }, .{ "client_id", key }, .{ "scope", "read write" } });
    const more = if (status == 200) renewed else (try refresh(agent, key, last))[1];
    const m = try mcp(s.withKey(str(more, "access_token")), versions[0]);
    try m.fails(noChanges, "create_board", .{ .name = "Mine" });
}

pub fn TestCodesEverywhere() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const bodies = parse(json(.{
        .@"get-board" = null,
        .@"get-activity" = null,
        .@"see-activity" = .{ .after = 0, .through = 1 },
        .@"update-board" = .{ .color = "plum" },
        .@"move-board" = .{ .first = true },
        .@"find-on-board" = null,
        .@"list-labels" = null,
        .@"update-label" = .{ .name = "bug", .color = "red" },
        .@"create-view" = .{ .name = "Beta", .labels = .{"beta"} },
        .@"update-view" = .{ .name = "More" },
        .@"delete-view" = null,
        .@"create-list" = .{ .name = "More" },
        .@"archive-board" = null,
        .@"restore-board" = null,
        .@"delete-board" = null,
        .@"get-card" = null,
        .@"update-card" = .{ .title = "New" },
        .@"show-working" = empty,
        .@"stop-working" = null,
        .@"archive-card" = null,
        .@"restore-card" = null,
        .@"delete-card" = null,
        .@"move-card" = null,
        .@"get-card-history" = null,
        .@"create-checklist" = .{ .name = "Steps" },
        .@"create-comment" = .{ .text = "Hi" },
        .@"create-link" = .{ .url = "https://example.com", .name = "Page" },
        .@"get-link-title" = .{ .url = "https://example.com" },
        .@"attach-file" = null,
        .@"share-board" = .{ .role = "write" },
        .@"unshare-board" = null,
    })).object;
    const paths = field(try get(owner, "/api/openapi.json"), "paths").object;
    var n: u8 = 0;
    for (paths.keys(), paths.values()) |url, methods| {
        const is_card = begins(url, cards ++ "{id}");
        if (!is_card and !begins(url, boards ++ "/{id}")) continue;
        for (methods.object.keys(), methods.object.values()) |method, op| {
            n += 1;
            const name = str(op, "operationId");
            const body = bodies.get(name) orelse return error.MissingOperation;
            for (0..3) |i| {
                const b = try owner.ok("POST", boards, .{ .name = "Before" });
                const boardUrl = cat(boards ++ "/", id(b));
                const code = str(try owner.ok("PATCH", boardUrl, .{ .code = fmt("T{d}{c}", .{ n, 'A' + @as(u8, @intCast(i)) }) }), "code");
                const li = lid(try get(owner, boardUrl), 0);
                _ = try add(owner, li, "Card");
                const card = try add(owner, li, "Card");
                if (eq(name, "update-label")) _ = try owner.ok("PATCH", path(cards, card, ""), .{ .addLabels = .{"bug"} });
                const ref = switch (i) {
                    0 => code,
                    1 => try std.ascii.allocLowerString(h.a, code),
                    else => str(b, "code"),
                };
                if (eq(name, "restore-board") or eq(name, "delete-board")) _ = try owner.ok("POST", cat(boardUrl, "/archive"), null);
                if (eq(name, "restore-card") or eq(name, "delete-card")) _ = try owner.ok("POST", path(cards, card, "/archive"), null);
                const key = if (is_card) cat(ref, "-2") else ref;
                var at: S = try std.mem.replaceOwned(u8, h.a, url, "{id}", key);
                if (has(at, "{view}")) {
                    _ = try owner.ok("POST", cat(boardUrl, "/views"), .{ .name = "Mine", .people = .{"me"} });
                    at = try std.mem.replaceOwned(u8, h.a, at, "{view}", "mine");
                }
                if (has(at, "{person}")) {
                    const person = field(try owner.ok("POST", "/api/v1/invites", .{ .name = cat("Linda ", code) }), "person");
                    at = try std.mem.replaceOwned(u8, h.a, at, "{person}", id(person));
                    if (eq(name, "unshare-board")) _ = try owner.ok("PUT", at, .{ .role = "read" });
                }
                if (eq(name, "find-on-board")) at = fmt("{s}?text=card", .{at});
                if (eq(name, "attach-file")) {
                    const status, const file = try upload(owner, key, "", "a.txt", "hello");
                    try expect(status < 300 and eq(str(file, "cardId"), card));
                    continue;
                }
                const verb = try std.ascii.allocUpperString(h.a, method);
                const r = if (eq(name, "move-card")) try owner.send(verb, at, .{ .after = cat(ref, "-1"), .listId = li }) else if (body == .null) try owner.send(verb, at, null) else try owner.send(verb, at, body);
                try expect(r.status < 300);
                try expect(!has(r.body, cat("\"cardId\":\"", key)) and !has(r.body, cat("\"boardId\":\"", key)));
            }
        }
    }
    try expect(n == bodies.count());
    const events = try owner.ok("POST", boards, .{ .name = "Events", .code = "live" });
    const stream = try owner.follow("?board=LIVE");
    _ = try owner.ok("PATCH", boards ++ "/live", .{ .name = "Still" });
    try equal(id(events), str(parse((try stream.next()).data), "boardId"));
    const stranger = s.from(h.outside);
    try equal((try stranger.send("GET", "/b/LIVE", null)).body, (try stranger.send("GET", "/b/NOPE", null)).body);
}

fn neighbors() !struct { *Client, *Client } {
    const s = try h.start(&.{});
    const sam = s.from(h.home);
    _ = try sam.ok("POST", "/api/v1/setup/skip", null);
    _ = try sam.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
    const linda = s.from("192.168.1.30");
    _ = try linda.ok("POST", "/api/v1/people", .{ .name = "Linda", .color = "rose" });
    return .{ sam, linda };
}
fn personId(cl: *Client) !S {
    return id(field(try get(cl, "/api/v1/session"), "person"));
}
fn membership(b: V, person: S) S {
    return fmt(boards ++ "/{s}/people/{s}", .{ bid(b), person });
}
fn sign(st: *h.Stream, who: S, on: S) !V {
    const event = try st.next();
    try equal("working", event.event);
    try equal("", event.id);
    const data = parse(event.data);
    try equal(who, str(field(data, "who"), "name"));
    try equal(on, str(data, "on"));
    return data;
}
fn changed(st: *h.Stream, kind: S) !void {
    const event = try st.next();
    try equal("change", event.event);
    try equal(kind, str(parse(event.data), "type"));
}

pub fn TestShowingWhoIsWorking() !void {
    const sam, const linda = try neighbors();
    const b = try board(sam, "Plans");
    const other = try board(sam, "Private");
    const card = try sam.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Write it down" });
    const hidden = path(cards, try add(sam, lid(other, 0), "Secret"), "/working");
    const people = membership(b, try personId(linda));
    _ = try sam.ok("PUT", people, .{ .role = "write" });
    const script, const key = try sam.server.agent(sam, "Script");
    const at = cat(cards, id(card));
    const working = cat(at, "/working");
    const url = cat(boards ++ "/", bid(b));
    const before = num(try get(sam, url), "seq");
    const mine = try sam.follow("");
    const hers = try linda.follow(cat("?board=", bid(b)));
    _ = try linda.ok("POST", working, .{ .on = "comment" });
    const first = try sign(mine, "Linda", "comment");
    try equal(id(card), str(first, "cardId"));
    try equal(bid(b), str(first, "boardId"));
    try expect(str(field(first, "who"), "personId").len > 0);
    _ = try linda.ok("POST", working, .{ .on = "comment" });
    _ = try linda.ok("POST", path(cards, str(card, "code"), "/working"), .{ .on = "description" });
    _ = try sign(mine, "Linda", "description");
    _ = try linda.ok("DELETE", working, null);
    _ = try sign(mine, "Linda", "");

    _ = try sam.ok("POST", hidden, empty);
    _ = try script.ok("POST", hidden, empty);
    _ = try sign(mine, "Script", "thinking");
    _ = try script.ok("POST", working, .{ .on = "thinking" });
    _ = try sign(mine, "Script", "thinking");
    const seen = try sign(hers, "Script", "thinking");
    try equal(id(card), str(seen, "cardId"));
    try equal("Sam", str(field(seen, "who"), "for"));
    try equal(key, str(field(seen, "who"), "agentId"));
    try expect(before == num(try get(sam, url), "seq"));
    _ = try sign(try linda.follow(""), "Script", "thinking");

    _ = try linda.ok("PATCH", at, .{ .title = "Written down" });
    try changed(hers, "card.updated");
    try say(script, id(card), "Done");
    try changed(hers, "comment.created");
    _ = try sign(hers, "Script", "");
    _ = try script.ok("POST", working, empty);
    _ = try sign(hers, "Script", "thinking");
    _ = try script.ok("PATCH", at, .{ .title = "Written" });
    try changed(hers, "card.updated");
    _ = try sign(hers, "Script", "");

    _ = try sam.ok("POST", working, .{ .on = "comment" });
    _ = try sign(hers, "Sam", "comment");
    _ = try sam.ok("PATCH", at, .{ .description = "New" });
    try changed(hers, "card.updated");
    try say(sam, id(card), "Yes");
    try changed(hers, "comment.created");
    _ = try sign(hers, "Sam", "");
    _ = try sam.ok("POST", working, .{ .on = "comment", .seconds = 1 });
    _ = try sign(hers, "Sam", "comment");
    _ = try sign(hers, "Sam", "");
    _ = try script.ok("POST", working, empty);
    _ = try sign(hers, "Script", "thinking");
    _ = try sam.ok("PATCH", cat(agents ++ "/", key), .{ .paused = true });
    _ = try sign(hers, "Script", "");

    _ = try sam.ok("PUT", people, .{ .role = "read" });
    try changed(hers, "board.shared");
    _ = try linda.fails(403, "POST", working, empty);
    _ = try linda.fails(404, "POST", hidden, empty);
    _ = try sam.ok("POST", working, .{ .on = "description" });
    _ = try sign(hers, "Sam", "description");
    _ = try sam.fails(422, "POST", working, .{ .on = "lunch" });
    _ = try sam.fails(422, "POST", working, .{ .seconds = 1801 });
    _ = try sam.ok("POST", cat(at, "/archive"), null);
    try changed(hers, "card.archived");
    _ = try sign(hers, "Sam", "");
    _ = try sam.fails(409, "POST", working, empty);
}

pub fn TestWorkingForAgents() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    const st = try f.you.follow("");
    const own = try f.script.follow("");
    try expect(has(try worked(f.env, "", &.{ "card", "working", "WEB-1", "--for", "20m" }), "One"));
    _ = try sign(st, "Script", "thinking");
    // The key that shows a sign doesn't hear of it, only of what comes next.
    _ = try f.you.ok("POST", path(cards, "WEB-1", "/working"), .{ .on = "comment" });
    const you = str(field(try get(f.you, "/api/v1/session"), "person"), "name");
    _ = try sign(own, you, "comment");
    _ = try f.you.ok("DELETE", path(cards, "WEB-1", "/working"), null);
    _ = try sign(own, you, "");
    _ = try worked(f.env, "", &.{ "card", "working", "WEB-1", "--stop" });
    _ = try sign(st, "Script", "");
    try refused(f.env, 1, "", &.{ "card", "working", "WEB-1", "--for", "31m" });
    try refused(f.env, 3, "", &.{ "card", "working", "WEB-9" });
    const m = try mcp(f.script, versions[0]);
    const tool = "working_on_card";
    _ = try m.call(tool, .{ .cardId = "WEB-1" });
    _ = try sign(st, "Script", "thinking");
    _ = try m.call(tool, .{ .cardId = "WEB-1", .on = "description", .minutes = 30 });
    _ = try sign(st, "Script", "description");
    _ = try m.call(tool, .{ .cardId = "WEB-1", .stop = true });
    _ = try sign(st, "Script", "");
    for ([_]i64{ 31, 1 << 53 }) |minutes| try m.fails("up to 30 minutes", tool, .{ .cardId = "WEB-1", .minutes = minutes });
    try m.fails("thinking, comment, or description", tool, .{ .cardId = "WEB-1", .on = "lunch" });
}

fn ring(st: *h.Stream, ended: bool) !void {
    const data = try sign(st, "Script", "card");
    try expect((field(data, "ended") == .bool) == ended);
}

pub fn TestWorkingOnACard() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    const at = path(cards, "WEB-1", "");
    const working = cat(at, "/working");
    const other = try board(f.you, "Garden");
    const st = try f.you.follow("");
    const on = .{ .on = "card" };
    const tool = "working_on_card";
    const m = try mcp(f.script, versions[0]);

    // Only whoever has the card, and only agents and scripts.
    _ = try f.script.fails(409, "POST", working, on);
    try m.fails("isn’t assigned to you", tool, .{ .cardId = "WEB-1", .on = "card" });
    _ = try f.you.ok("PATCH", at, .{ .assignee = "me" });
    try changed(st, "card.assigned");
    _ = try f.you.fails(422, "POST", working, on);
    _ = try f.script.ok("PATCH", at, .{ .assignee = "me" });
    try changed(st, "card.assigned");

    // It stays next to what comes next, and when that is done.
    _ = try m.call(tool, .{ .cardId = "WEB-1", .on = "card", .minutes = 30 });
    try ring(st, false);
    _ = try m.call(tool, .{ .cardId = "WEB-1" });
    _ = try sign(st, "Script", "thinking");
    try say(f.script, "WEB-1", "Half of it");
    try changed(st, "comment.created");
    _ = try sign(st, "Script", "");
    _ = try f.script.ok("PATCH", at, .{ .title = "Two" });
    try changed(st, "card.updated");
    try ring(try f.you.follow(""), false);
    _ = try m.call(tool, .{ .cardId = "WEB-1", .stop = true, .on = "thinking" });
    _ = try m.call(tool, .{ .cardId = "WEB-1", .stop = true, .on = "card" });
    try ring(st, true);

    _ = try f.script.ok("POST", working, .{ .on = "card", .seconds = 1 });
    try ring(st, false);
    try ring(st, true);

    try expect(has(try worked(f.env, "", &.{ "card", "working", "WEB-1", "--on", "card", "--for", "20m" }), "Your face on Two"));
    try ring(st, false);
    _ = try worked(f.env, "", &.{ "card", "working", "WEB-1", "--on", "card", "--stop" });
    try ring(st, true);
    _ = try f.script.fails(422, "DELETE", cat(working, "?on=lunch"), null);

    // Somebody else gets the card, and then it goes to another board.
    _ = try f.script.ok("POST", working, on);
    try ring(st, false);
    _ = try f.you.ok("PATCH", at, .{ .assignee = "" });
    try changed(st, "card.assigned");
    try ring(st, true);
    _ = try f.script.ok("PATCH", at, .{ .assignee = "me" });
    try changed(st, "card.assigned");
    _ = try f.script.ok("POST", working, on);
    try ring(st, false);
    _ = try f.you.ok("POST", cat(at, "/move"), .{ .boardId = bid(other), .listId = lid(other, 0) });
    try changed(st, "card.moved");
    try changed(st, "card.moved");
    try ring(st, true);
}

pub fn TestWatchWaitsForWriters() !void {
    const f = try Flow.start();
    try f.create("Ideas", "One");
    try f.create("Ideas", "Two");
    const w = try watch(f.env, &.{ "WEB", "--only", "comments", "--by", "people", "--quiet", "1", "--once", "--json" });
    defer w.stop();
    try w.ready();
    try say(f.you, "WEB-1", "First");
    for ([_]S{ "WEB-1", "WEB-2" }) |card| _ = try f.you.ok("POST", path(cards, card, "/working"), .{ .on = "comment" });
    h.sleep(2500);
    try equal("", try h.read(w.p.out));
    try say(f.you, "WEB-1", "Second");
    _ = try w.result("comment.created WEB-1, comment.created WEB-1");
}

pub fn TestSignsStopWithTheAccess() !void {
    const sam, const linda = try neighbors();
    const first = try board(sam, "Plans");
    const second = try board(sam, "Garden");
    const person = try personId(linda);
    var urls: [2]S = undefined;
    for ([_]V{ first, second }, &urls) |b, *url| {
        url.* = path(cards, try add(sam, lid(b, 0), "Card"), "/working");
        _ = try sam.ok("PUT", membership(b, person), .{ .role = "write" });
    }
    const hers = try linda.follow("");
    // Revoke membership without publishing the event.
    _ = try sam.server.sql(fmt("DELETE FROM board_people WHERE board_id='{s}' AND person_id='{s}'", .{ bid(first), person }));
    for (urls) |at| _ = try sam.ok("POST", at, .{ .on = "comment" });
    try equal(bid(second), str(try sign(hers, "Sam", "comment"), "boardId"));
}

const Assignment = struct {
    owner: *Client,
    boardUrl: S,
    at: S,
    fn check(self: Assignment, want: S) !void {
        const b = try get(self.owner, self.boardUrl);
        const one = try get(self.owner, self.at);
        const found = try get(self.owner, "/api/v1/cards?text=tiles");
        for ([_]V{ rows(b, "cards")[0], field(one, "card"), rows(found, "cards")[0] }) |card| {
            const who = field(card, "assignee");
            try equal(want, if (who == .null) "nobody" else str(who, "name"));
        }
    }
    fn past(self: Assignment, want: S) !void {
        try equal(want, str(rows(try get(self.owner, self.at), "history")[0], "text"));
    }
    fn assign(self: Assignment, cl: *Client, to: S) !void {
        _ = try cl.ok("PATCH", self.at, .{ .assignee = to });
    }
};

pub fn TestAssigning() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const person = try personId(linda);
    const b = try board(owner, "Plans");
    const member = membership(b, person);
    _ = try owner.ok("PUT", member, .{ .role = "write" });
    const codex, const codexId = try s.agent(linda, "Codex");
    const claude, const claudeId = try s.agent(owner, "Claude");
    const card = try owner.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Tiles", .assignee = "linda" });
    const who = field(card, "assignee");
    try equal(person, str(who, "personId"));
    try equal("Linda", str(who, "name"));
    try equal("rose", str(who, "color"));
    const at = cat(cards, id(card));
    const a = Assignment{ .owner = owner, .boardUrl = cat(boards ++ "/", bid(b)), .at = at };
    try a.check("Linda");
    try a.past("assigned this card to Linda");
    const heard = try linda.follow("");
    try a.assign(owner, "Claude");
    try a.check("Claude");
    try a.past("assigned this card to Claude");
    const e = parse((try heard.next()).data);
    try equal("card.assigned", str(e, "type"));
    try equal(claudeId, str(field(e, "assignee"), "agentId"));
    try equal("Sam", str(field(e, "assignee"), "for"));
    try a.assign(linda, "me");
    try a.past("took this card");
    try a.assign(linda, "");
    try a.check("nobody");
    try a.past("left this card");
    try a.assign(linda, codexId);
    try a.check("Codex");
    try a.assign(owner, "");
    try a.past("removed Codex for Linda from this card");

    for ([_]S{ "Codex", "Nobody", codexId }) |name| try expect(has(try owner.fails(404, "PATCH", at, .{ .assignee = name }), "It can be: Sam, Linda, Claude."));
    _ = try s.agent(owner, "Linda");
    try expect(has(try owner.fails(409, "PATCH", at, .{ .title = "New", .assignee = "Linda" }), person));
    try expect(rows(try get(owner, "/api/v1/cards?text=new"), "cards").len == 0);
    const updated = try owner.ok("PATCH", at, .{ .title = "Tiles, new", .assignee = person });
    try equal("Tiles, new", str(updated, "title"));
    try expect(field(updated, "assignee") != .null);
    _ = try owner.ok("POST", cat(at, "/move"), .{ .listId = "Done" });
    try a.check("Linda");
    const hers = try get(linda, cards ++ "assigned");
    try expect(rows(hers, "cards").len == 0 and rows(hers, "done").len == 1 and num(rows(hers, "done")[0], "count") == 1);
    _ = try claude.ok("PATCH", "/api/v1/cards", .{ .cards = .{.{ .cardId = id(card), .listId = "Doing", .comment = "Which *one*?" }} });
    const open = rows(try get(codex, cards ++ "assigned?person=true"), "cards");
    try expect(open.len == 1);
    try equal("Doing", str(open[0], "listName"));
    try equal("Which one?", str(field(open[0], "lastComment"), "text"));
    const told = rows(try (try mcp(codex, versions[0])).call("assigned_cards", .{ .person = true }), "cards");
    try expect(told.len == 1);
    try equal("Plans", str(told[0], "board"));
    try equal("Claude for Sam", str(field(told[0], "lastComment"), "author"));
    _ = try owner.ok("POST", cat(at, "/move"), .{ .listId = "Done" });

    const m = try mcp(codex, versions[0]);
    const alone = try board(linda, "Garden");
    try equal("Linda", str(try m.call("list_boards", null), "person"));
    const whose = try m.call("get_board", .{ .boardId = bid(alone) });
    try equal("Linda", str(whose, "person"));
    try expect(field(whose, "people") == .null);
    const code = str(updated, "code");
    _ = try m.call("update_cards", .{ .cards = .{.{ .cardId = code, .assignee = str(whose, "person"), .comment = "Which color?" }} });
    try equal("Linda", str(try m.call("get_card", .{ .cardId = code }), "assignee"));
    _ = try m.call("update_card", .{ .cardId = code, .assignee = "me" });
    try equal("Codex", str(try m.call("get_card", .{ .cardId = code }), "assignee"));
    try equal("Codex for Linda", str(try (try mcp(claude, versions[0])).call("get_card", .{ .cardId = code }), "assignee"));

    _ = try linda.ok("DELETE", cat(agents ++ "/", codexId), null);
    try a.check("nobody");
    try a.past("removed Codex from this card");
    const replacement, _ = try s.agent(linda, "Codex");
    try a.assign(replacement, "me");
    _ = try owner.ok("DELETE", member, null);
    try a.check("nobody");
    try a.past("removed Codex for Linda from this card");
    _ = try owner.ok("PUT", member, .{ .role = "read" });
    try a.assign(owner, person);
    _ = try linda.fails(403, "PATCH", at, .{ .assignee = "" });
    _ = try owner.ok("POST", cat(at, "/archive"), null);
    _ = try owner.ok("DELETE", cat("/api/v1/people/", person), null);
    _ = try owner.ok("POST", cat(at, "/restore"), null);
    try a.check("nobody");
}

/// What a search finds, where it says the words are, what is in the archive, and what others don't see.
pub fn TestFindingCards() !void {
    const owner, const linda = try neighbors();
    const find = "/api/v1/cards?text=";
    const home = try owner.ok("POST", boards, .{ .name = "Home", .code = "HOME" });
    const work = try owner.ok("POST", boards, .{ .name = "Work", .code = "WORK" });
    const in = try get(owner, boards ++ "/HOME");
    const out = try get(owner, boards ++ "/WORK");
    const to = path(lists, lid(in, 0), "/cards");
    const roof = try owner.ok("POST", to, .{ .title = "Fix the Roof", .description = "## Plan\n\nFirst call **everybody** who knows about this, and then buy\n\n- [TILES](https://example.com/shop) for it" });
    const shed = try owner.ok("POST", to, .{ .title = "Shed", .description = "A new one" });
    const late = try owner.ok("POST", path(lists, lid(out, 0), "/cards"), .{ .title = "Roof tiles, \u{c9}mile" });
    const steps = try owner.ok("POST", cat(cat(cards, id(shed)), "/checklists"), .{ .name = "Steps" });
    _ = try owner.ok("POST", path("/api/v1/checklists/", id(steps), "/items"), .{ .text = "Measure the floor" });
    _ = try owner.ok("POST", cat(cat(cards, id(shed)), "/comments"), .{ .text = "No tiles on `this` roof" });

    // All words in the title is best, and the board that was asked for still comes first.
    var found = rows(try get(owner, find ++ "ROOF+tile"), "cards");
    try expect(found.len == 3);
    try equal("WORK-1", str(found[0], "code"));
    try expect(field(found[0], "found") == .null);
    try equal("HOME-2", str(found[1], "code"));
    try expect(str(found[0], "listColor").len > 0);
    found = rows(try get(owner, find ++ "roof+tiles&first=home"), "cards");
    try equal("HOME-2", str(found[0], "code"));
    try equal("WORK-1", str(found[2], "code"));
    const comment = field(found[0], "found");
    try equal("comment", str(comment, "in"));
    try equal("No tiles on this roof", str(comment, "text"));
    try equal("Sam", str(field(comment, "author"), "name"));
    const description = field(found[1], "found");
    try equal("description", str(description, "in"));
    try equal("\u{2026} this, and then buy TILES for it", str(description, "text"));
    try expect(field(description, "author") == .null);
    const item = field(rows(try get(owner, find ++ "floor"), "cards")[0], "found");
    try equal("item", str(item, "in"));
    try equal("Measure the floor", str(item, "text"));

    try expect(rows(try get(owner, find ++ "%C3%A9mile"), "cards").len == 1);
    try expect(rows(try get(owner, find ++ "emile"), "cards").len == 0);
    try expect(rows(try get(owner, find ++ "roof+nowhere"), "cards").len == 0);
    for ([_]S{ "100%25", "_", "%22", "%5C" }) |odd| try expect(rows(try get(owner, cat(find, odd)), "cards").len == 0);
    // A whole code finds its card, and half of one nothing.
    try equal(id(shed), id(rows(try get(owner, find ++ "home-2"), "cards")[0]));
    try expect(rows(try get(owner, find ++ "home-"), "cards").len == 0);

    // The archive has archived cards, and all cards of an archived list, but not those of an archived board.
    _ = try owner.ok("POST", cat(cat(cards, id(roof)), "/archive"), null);
    _ = try owner.ok("POST", path(lists, lid(out, 0), "/archive"), null);
    var answer = try get(owner, find ++ "roof+tiles");
    try expect(rows(answer, "cards").len == 1 and num(answer, "archived") == 2);
    answer = try get(owner, find ++ "roof+tiles&archived=true&first=HOME");
    try expect(rows(answer, "cards").len == 2 and field(answer, "archived") == .null);
    try equal(id(roof), id(rows(answer, "cards")[0]));
    try equal(id(late), id(rows(answer, "cards")[1]));
    try expect(num(try get(owner, find ++ "roof+tiles&board=WORK"), "archived") == 1);
    _ = try owner.ok("POST", path(boards ++ "/", id(work), "/archive"), null);
    try expect(num(try get(owner, find ++ "roof+tiles"), "archived") == 1);
    _ = try owner.fails(422, "GET", find ++ "roof&archived=perhaps", null);
    _ = try owner.fails(404, "GET", find ++ "roof&first=NOPE", null);

    // Somebody else finds nothing, not even how many there are, until the board is shared with them.
    const person = try personId(linda);
    answer = try get(linda, find ++ "roof");
    try expect(rows(answer, "cards").len == 0 and field(answer, "archived") == .null);
    _ = try linda.fails(404, "GET", find ++ "roof&first=HOME", null);
    _ = try owner.ok("PUT", path(boards ++ "/", id(home), cat("/people/", person)), .{ .role = "read" });
    answer = try get(linda, find ++ "roof");
    try expect(rows(answer, "cards").len == 1 and num(answer, "archived") == 1);
}

/// Finding cards by what filters know, on all boards, and how many there are of each kind.
pub fn TestFindingByFilter() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const find = "/api/v1/cards?today=2027-01-16&";
    const home = try owner.ok("POST", boards, .{ .name = "Home", .code = "HOME" });
    _ = try owner.ok("POST", boards, .{ .name = "Work", .code = "WORK" });
    const in = try get(owner, boards ++ "/HOME");
    const out = try get(owner, boards ++ "/WORK");
    const to = path(lists, lid(in, 0), "/cards");
    const person = try personId(linda);
    _ = try owner.ok("PUT", path(boards ++ "/", id(home), cat("/people/", person)), .{ .role = "read" });
    const roof = try owner.ok("POST", to, .{ .title = "Roof", .labels = .{ "Bug:roof", "beta" }, .due = "2027-01-15", .assignee = person });
    _ = try owner.ok("POST", to, .{ .title = "Shed", .labels = .{"bug"}, .due = "2027-01-20", .assignee = "me" });
    _ = try owner.ok("POST", to, .{ .title = "Shed roof" });
    _ = try owner.ok("POST", path(lists, lid(out, 0), "/cards"), .{ .title = "Roof at work", .labels = .{"BETA"}, .due = "2027-01-01" });
    const done = try owner.ok("POST", path(lists, lid(in, 0), "/cards"), .{ .title = "Done roof", .labels = .{"bug:roof"}, .due = "2027-01-02" });
    _ = try owner.ok("PATCH", cat(lists, lid(in, 2)), .{ .done = true });
    _ = try owner.ok("POST", cat(cat(cards, id(done)), "/move"), .{ .listId = lid(in, 2) });

    for ([_]struct { S, usize }{
        .{ "label=bug", 3 },
        .{ "label=BUG:Roof", 2 },
        .{ "label=beta", 2 },
        .{ "label=beta&label=bug", 4 },
        .{ "label=beta&label=bug&labels=all", 1 },
        .{ "label=beta&board=work", 1 },
        .{ "board=work", 1 },
        .{ "board=work&board=home", 5 },
        .{ "person=me", 1 },
        .{ "person=linda", 1 },
        .{ "person=nobody", 3 },
        .{ cat("person=me&person=", person), 2 },
        .{ "due=late", 2 },
        .{ "due=soon", 1 },
        .{ "due=late&due=soon&person=nobody", 1 },
        .{ "text=roof&label=bug", 2 },
        .{ "text=roof&label=nope", 0 },
    }) |x| {
        const n = rows(try get(owner, cat(find, x[0])), "cards").len;
        if (n != x[1]) std.debug.print("{s}: {d}, not {d}\n", .{ x[0], n, x[1] });
        try expect(n == x[1]);
    }
    for ([_]S{ "due=never", "labels=some&label=bug", "" }) |odd| _ = try owner.fails(422, "GET", cat(find, odd), null);
    _ = try owner.fails(422, "GET", "/api/v1/cards?today=x&due=late", null);
    _ = try owner.fails(404, "GET", find ++ "person=nobody+at+all", null);
    _ = try owner.fails(404, "GET", find ++ "label=bug&board=NOPE", null);

    // The numbers are for the words, whatever else is asked.
    var answer = try get(owner, find ++ "text=roof&label=beta&counts=true");
    try expect(rows(answer, "cards").len == 2);
    var n: i64 = 0;
    for (rows(answer, "counts")) |x| n += num(x, "cards");
    try expect(n == 4 and rows(answer, "counts").len == 4 and rows(answer, "assignees").len == 2);
    try expect(rows(answer, "labels").len > 0);
    answer = try get(owner, find ++ "counts=true");
    try expect(rows(answer, "cards").len == 0 and field(answer, "more") == .bool and !field(answer, "more").bool);
    // Linda only sees one of the boards.
    answer = try get(linda, find ++ "counts=true&due=late");
    try expect(rows(answer, "cards").len == 1);
    for (rows(answer, "counts")) |x| try equal(id(home), str(x, "boardId"));
    try expect(rows(try get(linda, find ++ "person=me"), "cards").len == 1);

    _ = try owner.ok("POST", cat(cat(cards, id(roof)), "/archive"), null);
    try expect(num(try get(owner, find ++ "label=bug:roof"), "archived") == 1);
    try expect(field(try get(owner, find ++ "label=work"), "archived") == .null);
    try expect(rows(try get(owner, find ++ "label=beta&archived=true"), "cards").len == 1);

    const codex, _ = try s.agent(owner, "Codex");
    _ = try owner.ok("PATCH", cat(cards, id(done)), .{ .assignee = "Codex" });
    const m = try mcp(codex, versions[0]);
    for ([_][2]S{ .{ "me", "Done roof" }, .{ "codex", "Done roof" }, .{ "Sam", "Shed" } }) |x| {
        const found = rows(try m.call("find_cards", .{ .people = .{x[0]} }), "cards");
        try expect(found.len == 1);
        try equal(x[1], str(found[0], "title"));
    }
    try expect(rows(try m.call("find_cards", .{ .text = "roof", .labels = .{"beta"}, .boardId = "WORK" }), "cards").len == 1);
    try m.fails("Say what to find", "find_cards", .{ .boardId = "WORK" });
    try m.fails("late, soon", "find_cards", .{ .due = .{"never"} });
}

pub fn TestDueDates() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const b = try board(owner, "Party");
    const settings = cat(boards ++ "/", bid(b));
    _ = try owner.ok("PUT", membership(b, try personId(linda)), .{ .role = "write" });
    const card = try owner.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Balloons", .due = " 2027-01-15 " });
    const at = cat(cards, id(card));
    try equal("2027-01-15", str(card, "due"));
    try equal("2027-01-15", str(rows(try get(owner, settings), "cards")[0], "due"));
    for ([_]S{ "2027-02-29", "2027-1-5", "tomorrow", "1000-01-01" }) |due| try expect(has(try owner.fails(422, "PATCH", at, .{ .title = "New", .due = due }), "such as 2027-01-15"));

    // Nobody has it, so it is there for everyone on the board, and for no agent.
    for ([_]*Client{ owner, linda }) |who| {
        const all = rows(try get(who, cards ++ "assigned"), "cards");
        try expect(all.len == 1);
        try equal("2027-01-15", str(all[0], "due"));
        try expect(field(all[0], "assignee") == .null);
    }
    const codex, _ = try s.agent(linda, "Codex");
    try expect(rows(try get(codex, cards ++ "assigned"), "cards").len == 0);
    const m = try mcp(codex, versions[0]);
    const told = rows(try m.call("assigned_cards", .{ .person = true }), "cards");
    try expect(told.len == 1 and flag(told[0], "unassigned"));
    // Not once somebody has it, or it is done.
    _ = try owner.ok("PATCH", at, .{ .assignee = "me" });
    try expect(rows(try get(linda, cards ++ "assigned"), "cards").len == 0);
    _ = try owner.ok("PATCH", at, .{ .assignee = "" });
    _ = try owner.ok("POST", cat(at, "/move"), .{ .listId = "Done" });
    const done = try get(linda, cards ++ "assigned");
    try expect(rows(done, "cards").len == 0 and rows(done, "done").len == 0);
    try expect(rows(try get(linda, cat(cards ++ "assigned?list=", lid(b, 2))), "cards").len == 0);

    const heard = try linda.follow("");
    const code = str(card, "code");
    _ = try m.call("update_card", .{ .cardId = code, .due = "9999-12-01" });
    const e = (try heard.next()).data;
    try expect(has(e, "\"card.updated\"") and has(e, "\"set the due date to December 1, 9999\"") and has(e, "\"due\":\"9999-12-01\""));
    try equal("9999-12-01", str(try m.call("get_card", .{ .cardId = code }), "due"));
    try equal("9999-12-01", str(rows(try m.call("find_cards", .{ .text = "balloons" }), "cards")[0], "due"));
    _ = try m.call("update_cards", .{ .cards = .{.{ .cardId = code, .due = "" }} });
    const without = try get(owner, at);
    try equal("removed the due date", str(rows(without, "history")[0], "text"));
    try expect(field(field(without, "card"), "due") == .null);

    // What the front of the cards shows, for everyone on the board
    const first = field(b, "board");
    try equal("-description checklist comments -attachments due", str(first, "cardFront"));
    try expect(num(first, "dueSoon") == 7);
    _ = try owner.ok("PATCH", settings, .{ .cardFront = "due  description -checklist comments attachments", .dueSoon = 14 });
    const seen = field(try get(linda, settings), "board");
    try equal("due description -checklist comments attachments", str(seen, "cardFront"));
    try expect(num(seen, "dueSoon") == 14);
    for (list(try get(linda, boards))) |x| if (eq(str(x, "id"), bid(b))) try expect(num(x, "dueSoon") == 14);
    for ([_]S{ "due", "", "due due due due due" }) |front| _ = try owner.fails(422, "PATCH", settings, .{ .cardFront = front });
    for ([_]u8{ 0, 61 }) |days| _ = try owner.fails(422, "PATCH", settings, .{ .dueSoon = days });
    _ = try linda.fails(403, "PATCH", settings, .{ .dueSoon = 3 });
}

pub fn TestLabels() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const b = try board(owner, "Party");
    const settings = cat(boards ++ "/", bid(b));
    const names = cat(settings, "/labels");
    _ = try owner.ok("PUT", membership(b, try personId(linda)), .{ .role = "write" });
    const card = try owner.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Balloons", .labels = .{ "milestone : beta", "Bug", "bug" } });
    const at = cat(cards, id(card));
    try hasLabels(card, &.{ "Bug", "milestone:beta" });
    try hasLabels(rows(try get(owner, settings), "cards")[0], &.{ "Bug", "milestone:beta" });
    for ([_]S{ "", ":beta", "bug:a+b", &@as([61]u8, @splat('l')) }) |x| _ = try owner.fails(422, "PATCH", at, .{ .title = "New", .addLabels = .{x} });

    // Each name has a color of its own.
    var all = rows(field(try get(linda, settings), "board"), "labels");
    try expect(all.len == 2);
    try equal("milestone", str(all[0], "name"));
    try equal("blue", str(all[0], "color"));
    try equal("green", str(all[1], "color"));

    const codex, _ = try s.agent(linda, "Codex");
    const m = try mcp(codex, versions[0]);
    const code = str(card, "code");
    const heard = try owner.follow("");
    _ = try m.call("update_card", .{ .cardId = code, .addLabels = .{ "MILESTONE:1.0", "urgent" }, .removeLabels = .{"BUG"} });
    var e = (try heard.next()).data;
    try expect(has(e, "\"board.updated\"") and has(e, "\"urgent\""));
    e = (try heard.next()).data;
    try expect(has(e, "changed the label milestone:beta to milestone:1.0") and has(e, "added the label urgent") and has(e, "removed the label Bug"));
    try hasLabels(try m.call("get_card", .{ .cardId = code }), &.{ "milestone:1.0", "urgent" });
    try hasLabels(rows(try m.call("find_cards", .{ .text = "balloons" }), "cards")[0], &.{ "milestone:1.0", "urgent" });
    // With a value, only that one comes off.
    _ = try m.call("update_cards", .{ .cards = .{.{ .cardId = code, .removeLabels = .{ "milestone:beta", "urgent" } }} });
    try hasLabels(field(try get(owner, at), "card"), &.{"milestone:1.0"});
    const used = rows(try m.call("get_board", .{ .boardId = bid(b) }), "labels");
    try expect(used.len == 1);
    try equal("milestone", str(used[0], "name"));

    // Another name, on all cards, also in the archive
    const old = try owner.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = "Old", .labels = .{ "milestone:1.0", "bug" } });
    _ = try owner.ok("POST", cat(cat(cards, id(old)), "/archive"), null);
    _ = try linda.fails(409, "PATCH", names, .{ .name = "milestone", .newName = "BUG" });
    _ = try linda.fails(404, "PATCH", names, .{ .name = "nothing", .newName = "x" });
    _ = try linda.fails(404, "PATCH", names, .{ .name = "milestone", .value = "beta", .newValue = "x" });
    _ = try linda.fails(422, "PATCH", names, .{ .name = "milestone", .newName = "a:b" });
    _ = try m.call("update_label", .{ .boardId = bid(b), .name = "Milestone", .newName = "release", .value = "1.0", .newValue = "first", .color = "red" });
    for ([_]S{ id(card), id(old) }) |x| {
        const on = rows(field(try get(owner, cat(cards, x)), "card"), "labels");
        try equal("release:first", on[on.len - 1].string);
    }
    all = list(try get(linda, names));
    try expect(all.len == 1 and num(all[0], "cards") == 1);
    try equal("release", str(all[0], "name"));
    try equal("red", str(all[0], "color"));
    try equal("first", rows(all[0], "values")[0].string);

    // On another board they have the same color, unless it is taken there.
    const other = try board(owner, "House");
    _ = try owner.ok("POST", path(lists, lid(other, 0), "/cards"), .{ .title = "Wall", .labels = .{"RELEASE:First"} });
    _ = try owner.ok("POST", cat(at, "/move"), .{ .boardId = bid(other), .listId = lid(other, 0) });
    try hasLabels(field(try get(owner, at), "card"), &.{"RELEASE:First"});
    try expect(list(try get(owner, cat(cat(boards ++ "/", bid(other)), "/labels"))).len == 1);

    try equal("under", str(field(try get(owner, settings), "board"), "labelPlace"));
    _ = try owner.ok("PATCH", settings, .{ .labelPlace = "above" });
    try equal("above", str(field(try get(linda, settings), "board"), "labelPlace"));
    _ = try owner.fails(422, "PATCH", settings, .{ .labelPlace = "left" });
    _ = try linda.fails(403, "PATCH", settings, .{ .labelPlace = "hidden" });
    _ = try owner.ok("PUT", membership(b, try personId(linda)), .{ .role = "read" });
    _ = try linda.fails(403, "PATCH", names, .{ .name = "release", .color = "blue" });
}

pub fn TestViews() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const b = try board(owner, "Party");
    const at = cat(boards ++ "/", bid(b));
    const all = cat(at, "/views");
    _ = try owner.ok("PUT", membership(b, try personId(linda)), .{ .role = "write" });
    for ([_][2]S{ .{ "Balloons", "milestone:beta" }, .{ "Cake", "milestone:1.0" }, .{ "Chairs", "bug:frontend" } }) |x|
        _ = try owner.ok("POST", path(lists, lid(b, 0), "/cards"), .{ .title = x[0], .labels = .{x[1]} });
    _ = try owner.ok("POST", path(lists, lid(b, 1), "/cards"), .{ .title = "Music", .assignee = "me", .due = "2027-01-15" });

    // Everyone who can change cards can save one, and everyone on the board hears of it.
    const heard = try owner.follow("");
    const one = "01990000-0000-7000-8000-000000000001";
    const beta = try linda.ok("POST", all, .{ .id = one, .name = " Beta  work ", .labels = .{ "MILESTONE:BETA", "Bug" } });
    try equal("Beta work", str(beta, "name"));
    try equal("beta-work", str(beta, "slug"));
    try hasLabels(beta, &.{ "milestone:beta", "bug" });
    const e = (try heard.next()).data;
    try expect(has(e, "\"board.updated\"") and has(e, "created the view “Beta work”") and has(e, "beta-work"));
    // Sent again, it is the same one.
    _ = try linda.ok("POST", all, .{ .id = one, .name = "Beta work", .labels = .{"bug"} });
    try expect(rows(field(try get(owner, at), "board"), "views").len == 1);
    try expect(has(try owner.fails(409, "POST", all, .{ .name = "BETA WORK", .labels = .{"bug"} }), "This board already has a view “Beta work”."));
    for ([_]V{
        parse("{\"name\":\"Empty\"}"),
        parse("{\"name\":\" \",\"labels\":[\"bug\"]}"),
        parse("{\"name\":\"X\",\"labels\":[\":\"]}"),
        parse("{\"name\":\"X\",\"people\":[\"\"]}"),
    }) |body| _ = try owner.fails(422, "POST", all, body);
    _ = try owner.fails(422, "PATCH", cat(all, "/beta-work"), .{ .labels = .{} });

    // Me is whoever asks.
    _ = try owner.ok("POST", all, .{ .name = "Mine", .people = .{"ME"} });
    const mine = cat(at, "?view=mine");
    try expect(rows(try get(owner, mine), "cards").len == 1 and rows(try get(linda, mine), "cards").len == 0);
    try expect(rows(try get(owner, cat(at, "?view=Beta%20work")), "cards").len == 2);
    _ = try owner.fails(404, "GET", cat(at, "?view=nope"), null);
    _ = try owner.ok("POST", all, .{ .name = "Late", .due = .{"late"} });
    try expect(rows(try get(owner, cat(at, "?view=late&today=2027-01-15")), "cards").len == 0);
    try expect(rows(try get(owner, cat(at, "?view=late&today=2027-01-16")), "cards").len == 1);

    // The list of boards has how many cards are in each, for whoever asks.
    for ([_]*Client{ owner, linda }, [_]i64{ 1, 0 }) |who, want| {
        const views = for (list(try get(who, boards ++ "?today=2027-01-16"))) |x| {
            if (eq(id(x), bid(b))) break rows(x, "views");
        } else return error.NoBoard;
        for ([_]S{ "Beta work", "Mine", "Late" }, [_]i64{ 2, want, 1 }, views) |name, cards_in, v| {
            try equal(name, str(v, "name"));
            var n: i64 = 0;
            for (rows(v, "cardsPerList")) |x| n += x.integer;
            try expect(n == cards_in);
        }
    }

    // Another order, name, and filter.
    _ = try linda.ok("PATCH", cat(all, "/late"), .{ .first = true });
    _ = try linda.ok("PATCH", cat(all, "/beta-work"), .{ .after = "mine", .name = "Beta", .labels = .{"milestone"} });
    var views = rows(field(try get(owner, at), "board"), "views");
    for ([_]S{ "Late", "Mine", "Beta" }, views) |name, v| try equal(name, str(v, "name"));
    try equal("beta", str(views[2], "slug"));
    // A label with another name has it there too.
    _ = try linda.ok("PATCH", cat(at, "/labels"), .{ .name = "milestone", .newName = "release" });
    try hasLabels(rows(field(try get(owner, at), "board"), "views")[2], &.{"release"});

    // One with words finds them wherever they are on a card, for its cards and for how many there are.
    const quiet = try owner.ok("POST", path(lists, lid(b, 1), "/cards"), .{ .title = "Quiet" });
    _ = try owner.ok("POST", path(lists, lid(b, 1), "/cards"), .{ .title = "Loud quiet" });
    _ = try owner.ok("POST", cat(cat(cards, id(quiet)), "/comments"), .{ .text = "A LOUD one" });
    const loud = try owner.ok("POST", all, .{ .name = "Loud", .text = "loud  Quiet" });
    try equal("loud Quiet", str(loud, "text"));
    try expect(rows(try get(owner, cat(at, "?view=loud")), "cards").len == 2);
    try expect(rows(try get(owner, cat(at, "/found?text=LOUD+qui")), "cards").len == 2);
    try expect(rows(try get(owner, cat(at, "/found?text=nowhere")), "cards").len == 0);
    for (list(try get(linda, boards))) |x| if (eq(id(x), bid(b))) {
        const v = rows(x, "views");
        try expect(rows(v[v.len - 1], "cardsPerList")[1].integer == 2);
    };
    _ = try owner.ok("PATCH", cat(all, "/loud"), .{ .people = .{"linda"} });
    try expect(rows(try get(owner, cat(at, "?view=loud")), "cards").len == 0);
    _ = try owner.fails(422, "PATCH", cat(all, "/loud"), .{ .text = "a b c d e f g h i j k" });
    _ = try owner.fails(422, "PATCH", cat(all, "/loud"), .{ .text = "", .people = .{} });
    _ = try owner.fails(422, "GET", cat(at, "/found"), null);
    _ = try owner.ok("DELETE", cat(all, "/loud"), null);

    const codex, _ = try s.agent(linda, "Codex");
    const m = try mcp(codex, versions[0]);
    _ = try m.call("create_view", .{ .boardId = bid(b), .name = "Frontend", .labels = .{"bug:frontend"}, .due = .{} });
    _ = try m.call("update_view", .{ .boardId = bid(b), .view = "frontend", .name = "Web", .people = .{"nobody"}, .first = true });
    const seen = try m.call("get_board", .{ .boardId = bid(b), .view = "web" });
    try equal("Web", str(rows(seen, "views")[0], "name"));
    try equal(path(s.url, path("/b/", str(field(try get(owner, at), "board"), "code"), "/web"), ""), str(rows(seen, "views")[0], "url"));
    try expect(has(json(seen), "Chairs") and !has(json(seen), "Cake"));
    try m.fails("no view", "delete_view", .{ .boardId = bid(b), .view = "nope" });
    try m.fails("late, soon", "create_view", .{ .boardId = bid(b), .name = "X", .due = .{"never"} });
    _ = try m.call("delete_view", .{ .boardId = bid(b), .view = "web" });

    _ = try owner.ok("PUT", membership(b, try personId(linda)), .{ .role = "read" });
    _ = try linda.fails(403, "POST", all, .{ .name = "No", .labels = .{"bug"} });
    _ = try linda.fails(403, "DELETE", cat(all, "/mine"), null);
    try expect(rows(try get(linda, cat(at, "?view=beta")), "cards").len == 2);
    _ = try owner.ok("DELETE", cat(all, "/mine"), null);
    views = rows(field(try get(owner, at), "board"), "views");
    try expect(views.len == 2);
}

fn hasLabels(card: V, want: []const S) !void {
    const all = rows(card, "labels");
    try expect(all.len == want.len);
    for (all, want) |x, w| try equal(w, x.string);
}

pub fn TestSeveralCards() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent, _ = try s.agent(owner, "Claude Code");
    const m = try mcp(agent, versions[0]);
    _ = try m.call("create_board", .{ .name = "Home" });
    for ([_]S{ "One", "Two", "Three" }) |title| _ = try m.call("create_card", .{ .boardId = "HOME", .listId = "to do", .title = title, .description = cat("About ", title) });
    const changes = rows(try m.call("update_cards", .{ .cards = .{
        .{ .cardId = "HOME-1", .listId = "Done", .comment = "Finished" },
        .{ .cardId = "HOME-2", .replace = .{.{ .old = "About", .new = "All about" }} },
    } }), "cards");
    try expect(changes.len == 2 and eq(str(changes[0], "list"), "Done") and rows(changes[0], "commentIds").len == 1 and eq(str(changes[1], "code"), "HOME-2"));
    const said = try m.call("update_comment", .{ .commentId = h.string(rows(changes[0], "commentIds")[0]), .text = "Finished, and tested" });
    try equal("Claude Code", str(said, "author"));
    const done = rows(try m.call("get_board", .{ .boardId = "HOME", .lists = &[_]S{"done"}, .descriptions = true, .comments = true }), "lists");
    try expect(done.len == 1 and rows(done[0], "cards").len == 1);
    const first = rows(done[0], "cards")[0];
    try equal("About One", str(first, "description"));
    try equal("Finished, and tested", str(rows(first, "commentTexts")[0], "text"));
    const found = rows(try m.call("find_cards", .{ .text = "all ABOUT" }), "cards");
    try expect(found.len == 1);
    try equal("HOME-2", str(found[0], "code"));
    try equal("To do", str(found[0], "list"));
    try equal("Home", str(found[0], "board"));
    try m.fails("HOME-2: There is no list called “Later” on this board. It has: “To do”, “Doing”, “Done”. No card was changed.", "update_cards", .{ .cards = .{ .{ .cardId = "HOME-3", .listId = "Doing" }, .{ .cardId = "HOME-2", .listId = "Later" } } });
    try m.fails("read the card again", "update_cards", .{ .cards = .{.{ .cardId = "HOME-3", .replace = .{.{ .old = "gone", .new = "" }} }} });

    const stream = try owner.follow("");
    const batch = "/api/v1/cards";
    const moved = list(try agent.ok("PATCH", batch, .{ .cards = .{ .{ .cardId = "HOME-2", .listId = "Doing" }, .{ .cardId = "HOME-3", .listId = "Doing", .first = true } } }));
    try expect(moved.len == 2 and eq(str(moved[1], "listName"), "Doing") and eq(str(field(moved[1], "card"), "code"), "HOME-3"));
    for ([_]S{ "HOME-2", "HOME-3" }) |code| {
        const e = (try stream.next()).data;
        try expect(has(e, "\"card.moved\"") and has(e, path("\"code\":\"", code, "\"")) and has(e, "\"from\":{\"id\":"));
    }
    const patch = .{ .replace = .{.{ .old = "All about", .new = "About" }} };
    _ = try agent.ok("PATCH", cards ++ "HOME-2", patch);
    _ = try agent.fails(409, "PATCH", cards ++ "HOME-2", patch);
    _ = try agent.fails(404, "PATCH", batch, .{ .cards = .{.{ .cardId = "HOME-99", .first = true }} });
    _ = try agent.fails(422, "PATCH", batch, .{ .cards = .{.{ .cardId = "HOME-2" }} });
    _ = try agent.fails(422, "PATCH", batch, .{ .cards = &[_]V{} });
    try expect(rows(try get(agent, boards ++ "/HOME?list=To+do&list=doing&include=descriptions,comments"), "lists").len == 2);
    _ = try agent.fails(422, "GET", boards ++ "/HOME?include=everything", null);
    try expect(rows(try get(agent, batch ++ "?text=about&board=home"), "cards").len == 3);
    _ = try agent.ok("POST", boards, .{ .name = "Garden", .code = "GRDN" });
    _ = try m.call("create_card", .{ .boardId = "GRDN", .listId = "to do", .title = "Dig" });
    const both = list(try agent.ok("PATCH", batch, .{ .cards = .{
        .{ .cardId = "GRDN-1", .listId = "Doing" }, .{ .cardId = "HOME-2", .listId = "Done" },
        .{ .cardId = "GRDN-1", .listId = "Done" },  .{ .cardId = "HOME-2", .listId = "Doing" },
    } }));
    try expect(both.len == 2 and eq(str(both[0], "listName"), "Done") and eq(str(both[1], "listName"), "Doing"));
    const garden = rows(try m.call("get_board", .{ .boardId = "GRDN", .lists = &[_]S{"done"} }), "lists");
    try expect(garden.len == 1 and rows(garden[0], "cards").len == 1 and eq(str(rows(garden[0], "cards")[0], "code"), "GRDN-1"));

    const env = cliHome(s, agent.key);
    try equal("Moved card Three\nMoved card One\nMoved card Two\n", try worked(env, "", &.{ "card", "move", "HOME-3", "HOME-1", "Two", "--list", "To do", "--first", "--comment", "Start\nover" }));
    const shown = try worked(env, "", &.{ "board", "show", "HOME", "--list", "to do", "--with", "descriptions,comments" });
    try expect(has(shown, "  HOME-3  Three [1 comment]\n    About Three\n") and has(shown, "      Start\n      over\n  HOME-1") and !has(shown, "Doing"));
    try refused(env, 3, "It has", &.{ "board", "show", "HOME", "--list", "later" });
    _ = try worked(env, "", &.{ "card", "edit", "HOME-3", "--replace", "About", "--with", "" });
    try refused(env, 1, "read the card again", &.{ "card", "edit", "HOME-3", "--replace", "About", "--with", "x" });
    try refused(env, 2, "missing [with]", &.{ "card", "edit", "HOME-3", "--replace", "x" });
    try equal("HOME-1  One  in To do on Home\n", try worked(env, "", &.{ "card", "find", "about one" }));
    try expect(has(try worked(env, "", &.{ "card", "find", "nothing", "--board", "Home" }), "No card"));
    _ = try worked(env, "", &.{ "card", "edit", "HOME-1", "--add-label", "big idea", "--assign", "me" });
    try equal("HOME-1  One  in To do on Home\n", try worked(env, "", &.{ "card", "find", "--label", "Big Idea", "--person", "me" }));
    try refused(env, 2, "Say what to find", &.{ "card", "find", "--board", "Home" });
    const out = parse(try worked(env, "", &.{ "card", "move", "HOME-1", "-l", "Done", "-c", "Ok", "--json" }));
    try equal("Ok", str(rows(list(out)[0], "comments")[0], "text"));
}

/// Who hears of a card that goes to another board, and as what.
fn leftFor(data: S, on: S, card: S) !void {
    const e = parse(data);
    try equal("card.moved", str(e, "type"));
    try equal(on, str(e, "boardId"));
    try equal(card, str(e, "cardId"));
    try equal("Doing", str(field(e, "from"), "name"));
}

pub fn TestMovingToAnotherBoard() !void {
    const owner, const linda = try neighbors();
    const s = owner.server;
    const agent, _ = try s.agent(owner, "Claude Code");
    const person = try personId(linda);
    _ = try owner.ok("POST", boards, .{ .name = "Beta", .code = "BETA" });
    _ = try owner.ok("POST", boards, .{ .name = "Main", .code = "MAIN" });
    const beta = try get(owner, boards ++ "/BETA");
    const main = try get(owner, boards ++ "/MAIN");
    _ = try owner.ok("PUT", membership(beta, person), .{ .role = "write" });
    _ = try add(owner, lid(main, 0), "Here already");
    const card = try owner.ok("POST", path(lists, lid(beta, 1), "/cards"), .{ .title = "Tiles", .description = "First", .assignee = "Linda", .due = "2027-02-01" });
    const old = cards ++ "BETA-1";
    _ = try owner.ok("PATCH", old, .{ .description = "Second" });
    _ = try owner.ok("POST", old ++ "/comments", .{ .text = "Blue ones" });
    _ = try owner.ok("POST", old ++ "/links", .{ .url = "https://example.com/tiles", .name = "Tiles" });
    const steps = try owner.ok("POST", old ++ "/checklists", .{ .name = "Steps" });
    _ = try owner.ok("POST", path("/api/v1/checklists/", id(steps), "/items"), .{ .text = "Order" });

    // Neither board can be reached by somebody who can't change it, and the other one isn't named.
    const move = old ++ "/move";
    const there = .{ .boardId = "main", .listId = "to do" };
    _ = try linda.fails(404, "POST", move, there);
    _ = try linda.fails(404, "POST", cards ++ "MAIN-1/move", .{ .boardId = "BETA", .listId = "To do" });
    _ = try owner.ok("PUT", membership(main, person), .{ .role = "read" });
    _ = try linda.fails(403, "POST", move, there);
    _ = try linda.fails(403, "POST", cards ++ "MAIN-1/move", .{ .boardId = "BETA", .listId = "To do" });
    _ = try owner.ok("DELETE", membership(main, person), null);
    try expect(has(try owner.fails(422, "POST", move, .{ .listId = lid(main, 0) }), "give the board too"));
    _ = try owner.fails(404, "POST", move, .{ .boardId = "MAIN", .listId = lid(beta, 0) });
    _ = try owner.fails(404, "POST", move, .{ .boardId = "NONE", .listId = "To do" });
    try expect(has(try owner.fails(422, "PATCH", "/api/v1/cards", .{ .cards = .{.{ .cardId = "BETA-1", .boardId = "MAIN" }} }), "which list"));
    try expect(has(try owner.fails(422, "POST", move, .{ .boardId = "MAIN", .listId = "To do", .after = "BETA-1" }), "in that list"));
    try equal("BETA-1", str(field(try get(owner, old), "card"), "code"));

    const mine = try owner.follow("");
    const hers = try linda.follow("");
    const moved = try agent.ok("POST", move, .{ .boardId = "main", .listId = "to do", .first = true });
    try equal("MAIN-2", str(moved, "code"));
    try equal(bid(main), str(moved, "boardId"));
    try equal(id(card), id(moved));
    try expect(field(moved, "assignee") == .null);
    const came = (try mine.next()).data;
    try leftFor(came, bid(main), id(card));
    try equal(lid(main, 0), str(parse(came), "listId"));
    for ([_]*h.Stream{ mine, hers }) |st| {
        const left = (try st.next()).data;
        try leftFor(left, bid(beta), id(card));
        try expect(!has(left, "Main") and !has(left, "MAIN") and !has(left, bid(main)) and has(left, "moved this card to another board"));
        const e = parse(left);
        try expect(field(e, "listId") == .null and field(rows(e, "changes")[0], "value") == .null);
        try equal("BETA-1", str(e, "code"));
    }

    // Everything came along, and the old code leads there.
    for ([_]S{ old, cards ++ "MAIN-2" }) |at| {
        const v = try get(owner, at);
        try equal("MAIN-2", str(field(v, "card"), "code"));
        try equal("2027-02-01", str(field(v, "card"), "due"));
        try equal("Second", str(v, "description"));
        try equal("Blue ones", str(rows(v, "comments")[0], "text"));
        try expect(rows(v, "links").len == 1 and rows(v, "items").len == 1);
        const past = rows(v, "history");
        var said: S = "";
        for (past) |x| said = path(said, str(x, "text"), "|");
        try expect(has(said, "moved this card from Beta to Main|") and has(said, "removed Linda from this card|") and has(said, "added this card|"));
    }
    try expect(has((try owner.send("GET", "/b/BETA-1", null)).body, "MAIN-2"));
    _ = try linda.fails(404, "GET", old, null);
    _ = try linda.fails(404, "GET", cards ++ "MAIN-2", null);
    try expect(rows(try get(owner, boards ++ "/BETA"), "cards").len == 0);
    const first = rows(try get(owner, boards ++ "/MAIN"), "cards")[0];
    try equal("Tiles", str(first, "title"));
    // What was said about it before is still told on the board it left.
    const told = rows(try get(linda, boards ++ "/BETA/activity?unseen=true"), "events");
    var words: S = "";
    for (told) |e| words = path(words, str(e, "excerpt"), "|");
    try expect(has(words, "Blue ones"));

    // No number is used again, a board can have another code, and back again is a move like any other.
    _ = try add(owner, lid(beta, 0), "Next");
    _ = try owner.ok("PATCH", boards ++ "/BETA", .{ .code = "TEST" });
    try equal("BETA-2 TEST-2", path("BETA-2 ", str(field(try get(owner, cards ++ "BETA-2"), "card"), "code"), ""));
    for ([_]S{ "BETA-1", "TEST-1" }) |code| try equal("MAIN-2", str(field(try get(owner, cat(cards, code)), "card"), "code"));
    const back = try owner.ok("POST", cards ++ "TEST-1/move", .{ .boardId = "BETA", .listId = "Doing", .after = null });
    try equal("TEST-3", str(back, "code"));
    for ([_]S{ "BETA-1", "MAIN-2" }) |code| try equal("TEST-3", str(field(try get(owner, cat(cards, code)), "card"), "code"));

    // Many at once over MCP: all of them, or none.
    const m = try mcp(agent, versions[0]);
    try m.fails("BETA-9", "update_cards", .{ .cards = .{ .{ .cardId = "TEST-3", .boardId = "MAIN", .listId = "Done" }, .{ .cardId = "BETA-9", .boardId = "MAIN", .listId = "Done" } } });
    try equal("TEST-3", str(try m.call("get_card", .{ .cardId = "MAIN-2" }), "code"));
    const both = rows(try m.call("update_cards", .{ .cards = .{ .{ .cardId = "TEST-3", .boardId = "MAIN", .listId = "Done", .assignee = "me", .comment = "Here now" }, .{ .cardId = "BETA-2", .boardId = bid(main), .listId = "Done" } } }), "cards");
    try expect(both.len == 2 and eq(str(both[0], "code"), "MAIN-3") and eq(str(both[1], "code"), "MAIN-4") and eq(str(both[1], "list"), "Done"));
    try equal("TEST-4", str(try m.call("move_card", .{ .cardId = "MAIN-4", .boardId = "TEST", .listId = "To do" }), "code"));
    const env = cliHome(s, agent.key);
    try refused(env, 2, "--list", &.{ "card", "move", "TEST-4", "--to", "MAIN" });
    _ = try worked(env, "", &.{ "card", "move", "TEST-4", "--to", "Main", "--list", "Doing" });
    try equal("Moved card Next\nMoved card Tiles\n", try worked(env, "", &.{ "card", "move", "MAIN-5", "Tiles", "--to", "TEST", "--list", "Done" }));
    try equal("Done", str(try m.call("get_card", .{ .cardId = "MAIN-5" }), "list"));

    // An archived board and card stay as they are, and a deleted card leaves no code behind.
    _ = try owner.ok("POST", boards ++ "/MAIN/archive", null);
    _ = try owner.fails(409, "POST", cards ++ "TEST-5/move", .{ .boardId = "MAIN", .listId = "To do" });
    _ = try owner.ok("POST", boards ++ "/MAIN/restore", null);
    _ = try owner.ok("POST", cards ++ "MAIN-5/archive", null);
    _ = try owner.fails(409, "POST", cards ++ "MAIN-5/move", .{ .boardId = "MAIN", .listId = "To do" });
    _ = try owner.ok("DELETE", cards ++ "MAIN-5", null);
    for ([_]S{ "MAIN-5", "BETA-2", "TEST-4" }) |code| _ = try owner.fails(404, "GET", cat(cards, code), null);
}

pub fn TestVeryLargeBoard() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent, _ = try s.agent(owner, "Claude Code");
    const m = try mcp(agent, versions[0]);
    _ = try m.call("create_board", .{ .name = "Home" });
    const text = repeat("é", 190_000);
    for ([_]S{ "to do", "done" }) |name| {
        for (0..7) |_| _ = try m.call("create_card", .{ .boardId = "HOME", .listId = name, .title = "Long", .description = text });
    }
    try m.fails("Choose fewer lists", "get_board", .{ .boardId = "HOME", .descriptions = true });
    _ = try owner.fails(413, "GET", boards ++ "/HOME?include=descriptions,comments", null);
    _ = try m.call("get_board", .{ .boardId = "HOME", .comments = true });
    const done = rows(try m.call("get_board", .{ .boardId = "HOME", .lists = &[_]S{"done"}, .descriptions = true }), "lists");
    try expect(done.len == 1 and rows(done[0], "cards").len == 7);
    try expect(eq(text, str(rows(done[0], "cards")[6], "description")));
    try expect(rows(try get(owner, boards ++ "/HOME?include=descriptions&list=done"), "descriptions").len == 7);
}
