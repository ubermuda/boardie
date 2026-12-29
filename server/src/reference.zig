//! The API reference, made from the hand-edited web/openapi.json.
//! Its operations must match the server's route table in both directions.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Object = std.json.ObjectMap;
const eql = std.mem.eql;
const build = @import("build_options");
const Route = @import("main.zig").Route;

const described = @embedFile("openapi.json");
const look = look: {
    @setEvalBranchQuota(20000);
    const page = @embedFile("docs.html");
    break :look page[std.mem.find(u8, page, "<style>").? .. std.mem.find(u8, page, "</style>").? + "</style>".len];
};

/// The description, for this version. With several teams, it has nothing about the install itself.
pub fn openapi(a: Allocator, teams: bool) ![]const u8 {
    const all = if (teams) try std.json.Stringify.valueAlloc(a, try forTeams(a), .{}) else described;
    return std.mem.replaceOwned(u8, a, all, "\"version\":\"dev\"", "\"version\":\"" ++ build.version ++ "\"");
}

/// The description without the calls that aren't there with several teams, and without what only those use.
fn forTeams(a: Allocator) !Value {
    const v = try std.json.parseFromSliceLeaky(Value, a, described, .{});
    const paths = v.object.getPtr("paths").?;
    var i = paths.object.count();
    while (i > 0) {
        i -= 1;
        const calls = &paths.object.values()[i].object;
        var n = calls.count();
        while (n > 0) {
            n -= 1;
            const route = Route.described(a, calls.keys()[n], paths.object.keys()[i]) catch return error.OutOfMemory;
            if (route != null and route.?.ofInstall()) calls.orderedRemoveAt(n);
        }
        if (calls.count() == 0) paths.object.orderedRemoveAt(i);
    }
    const tags = &v.object.getPtr("tags").?.array;
    for (tags.items, 0..) |t, n| if (eql(u8, string(t.object, "name"), "New versions")) {
        _ = tags.orderedRemove(n);
        break;
    };
    var used: std.StringHashMapUnmanaged(void) = .empty;
    const schemas = &v.object.getPtr("components").?.object.getPtr("schemas").?.object;
    try follow(a, paths.*, schemas.*, &used);
    i = schemas.count();
    while (i > 0) {
        i -= 1;
        if (!used.contains(schemas.keys()[i])) schemas.orderedRemoveAt(i);
    }
    return v;
}

/// Finds the types that something uses, and those that they use.
fn follow(a: Allocator, v: Value, schemas: Object, used: *std.StringHashMapUnmanaged(void)) Allocator.Error!void {
    switch (v) {
        .array => |all| for (all.items) |x| try follow(a, x, schemas, used),
        .object => |o| for (o.keys(), o.values()) |name, x| {
            if (!eql(u8, name, "$ref") or x != .string) {
                try follow(a, x, schemas, used);
                continue;
            }
            const kind = x.string[std.mem.findScalarLast(u8, x.string, '/').? + 1 ..];
            if ((try used.getOrPut(a, kind)).found_existing) continue;
            if (schemas.get(kind)) |s| try follow(a, s, schemas, used);
        },
        else => {},
    }
}

const Page = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn add(p: *Page, comptime format: []const u8, args: anytype) Allocator.Error!void {
        try p.out.print(p.a, format, args);
    }

    fn text(p: *Page, s: []const u8) Allocator.Error!void {
        for (s) |c| switch (c) {
            '&' => try p.out.appendSlice(p.a, "&amp;"),
            '<' => try p.out.appendSlice(p.a, "&lt;"),
            '>' => try p.out.appendSlice(p.a, "&gt;"),
            '"' => try p.out.appendSlice(p.a, "&#34;"),
            '\'' => try p.out.appendSlice(p.a, "&#39;"),
            else => try p.out.append(p.a, c),
        };
    }

    /// The little Markdown that the descriptions use: paragraphs, lists, code, and blocks of it.
    fn markdown(p: *Page, s: []const u8) Allocator.Error!void {
        var blocks = std.mem.splitSequence(u8, std.mem.trim(u8, s, "\n"), "\n\n");
        while (blocks.next()) |block| {
            if (block.len == 0) continue;
            if (std.mem.startsWith(u8, block, "    ")) {
                try p.add("<pre>", .{});
                try p.text(try std.mem.replaceOwned(u8, p.a, block[4..], "\n    ", "\n"));
                try p.add("</pre>", .{});
            } else if (std.mem.startsWith(u8, block, "- ")) {
                try p.add("<ul>", .{});
                var items = std.mem.splitSequence(u8, block[2..], "\n- ");
                while (items.next()) |item| {
                    try p.add("<li>", .{});
                    try p.line(item);
                    try p.add("</li>", .{});
                }
                try p.add("</ul>", .{});
            } else {
                try p.add("<p>", .{});
                try p.line(block);
                try p.add("</p>", .{});
            }
        }
    }

    fn line(p: *Page, s: []const u8) Allocator.Error!void {
        var parts = std.mem.splitScalar(u8, s, '`');
        var code = false;
        while (parts.next()) |part| : (code = !code) {
            if (!code) {
                try p.linked(part);
                continue;
            }
            try p.add("<code>", .{});
            try p.text(part);
            try p.add("</code>", .{});
        }
    }

    /// Text with links in it, written as [words](https://address).
    fn linked(p: *Page, s: []const u8) Allocator.Error!void {
        var rest = s;
        while (std.mem.indexOf(u8, rest, "](http")) |middle| {
            const start = std.mem.lastIndexOfScalar(u8, rest[0..middle], '[') orelse break;
            const end = std.mem.indexOfScalarPos(u8, rest, middle, ')') orelse break;
            try p.text(rest[0..start]);
            try p.add("<a href=\"", .{});
            try p.text(rest[middle + 2 .. end]);
            try p.add("\">", .{});
            try p.text(rest[start + 1 .. middle]);
            try p.add("</a>", .{});
            rest = rest[end + 1 ..];
        }
        try p.text(rest);
    }

    fn row(p: *Page, name: []const u8, optional: bool, kind: Kind, doc: []const u8) Allocator.Error!void {
        try p.add("<tr><td>", .{});
        if (name.len > 0) try p.add("<code>{s}</code>{s}", .{ name, if (optional) " <small>optional</small>" else "" });
        try p.add("</td><td>", .{});
        if (kind.link) try p.add("<a href=\"#{s}\">{s}{s}</a>", .{ kind.name, kind.before, kind.name }) else try p.add("{s}{s}", .{ kind.before, kind.name });
        try p.add("</td><td>", .{});
        try p.text(doc);
        try p.add("</td></tr>", .{});
    }

    /// The properties of an object.
    fn table(p: *Page, schema: Object) Allocator.Error!void {
        try p.add("<div class=\"t\"><table>", .{});
        if (schema.get("$ref") != null or eql(u8, string(schema, "type"), "array")) {
            try p.row("", false, .of(schema), "");
        } else if (schema.get("properties")) |properties| for (try sorted(p.a, properties.object)) |name| {
            const x = properties.object.get(name).?.object;
            var doc: std.ArrayList(u8) = .empty;
            try doc.appendSlice(p.a, string(x, "description"));
            if (x.get("enum")) |all| {
                if (doc.items.len > 0) try doc.append(p.a, ' ');
                try doc.appendSlice(p.a, "One of: ");
                for (all.array.items, 0..) |v, i| if (v == .string) try doc.print(p.a, "{s}{s}", .{ if (i > 0) ", " else "", v.string });
                try doc.append(p.a, '.');
            }
            const optional = if (schema.get("required")) |all| for (all.array.items) |v| {
                if (eql(u8, v.string, name)) break false;
            } else true else true;
            try p.row(name, optional, .of(x), doc.items);
        };
        try p.add("</table></div>", .{});
    }

    fn content(p: *Page, of: Object) Allocator.Error!void {
        const kinds = of.get("content") orelse return;
        for (try sorted(p.a, kinds.object)) |kind| {
            if (kinds.object.get(kind).?.object.get("schema")) |s| try p.table(s.object);
        }
    }

    fn call(p: *Page, c: Call) Allocator.Error!void {
        try p.add("<details id=\"{s}\"><summary><span class=\"m\">{s}</span><code>{s}</code><span>", .{ string(c.about, "operationId"), c.method, c.path });
        try p.text(string(c.about, "summary"));
        try p.add("</span></summary><div class=\"in\">\n", .{});
        try p.markdown(string(c.about, "description"));
        if (c.about.get("parameters")) |all| {
            try p.add("<h4>Parameters</h4><div class=\"t\"><table>", .{});
            for (all.array.items) |v| {
                const x = v.object;
                const required = if (x.get("required")) |is| is.bool else false;
                try p.add("<tr><td><code>{s}</code> <small>{s}{s}</small></td><td>", .{ string(x, "name"), string(x, "in"), if (required) "" else ", optional" });
                try p.text(string(x, "description"));
                try p.add("</td></tr>", .{});
            }
            try p.add("</table></div>\n", .{});
        }
        if (c.about.get("requestBody")) |body| {
            try p.add("<h4>Body</h4>", .{});
            try p.content(body.object);
        }
        const answers = c.about.get("responses").?.object;
        for (try sorted(p.a, answers)) |code| if (!eql(u8, code, "default")) {
            try p.add("<h4>Answer {s}</h4>", .{code});
            try p.content(answers.get(code).?.object);
        };
        try p.add("</div></details>\n", .{});
    }
};

const Kind = struct {
    before: []const u8 = "",
    name: []const u8,
    link: bool = false,

    fn of(schema: Object) Kind {
        if (schema.get("$ref")) |ref| return .{ .name = ref.string[std.mem.findScalarLast(u8, ref.string, '/').? + 1 ..], .link = true };
        const kind = switch (schema.get("type") orelse .null) {
            .string => |s| s,
            // One that can be null has two.
            .array => |all| all.items[0].string,
            else => "",
        };
        if (eql(u8, kind, "array")) if (schema.get("items")) |items| {
            const one: Kind = .of(items.object);
            return .{ .before = "list of ", .name = one.name, .link = one.link };
        };
        const format = string(schema, "format");
        return .{ .name = if (format.len > 0) format else if (kind.len > 0) kind else "anything" };
    }
};

const Call = struct { method: []const u8, path: []const u8, about: Object };

fn string(o: Object, name: []const u8) []const u8 {
    const v = o.get(name) orelse return "";
    return if (v == .string) v.string else "";
}

fn sorted(a: Allocator, o: Object) Allocator.Error![][]const u8 {
    const names = try a.dupe([]const u8, o.keys());
    std.mem.sort([]const u8, names, {}, struct {
        fn before(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.before);
    return names;
}

fn slug(a: Allocator, name: []const u8) Allocator.Error![]const u8 {
    const s = try std.ascii.allocLowerString(a, name);
    std.mem.replaceScalar(u8, s, ' ', '-');
    return s;
}

/// The reference as a page.
pub fn html(a: Allocator, teams: bool) ![]const u8 {
    const all = (if (teams) try forTeams(a) else try std.json.parseFromSliceLeaky(Value, a, described, .{})).object;
    const info = all.get("info").?.object;
    const paths = all.get("paths").?.object;
    const schemas = all.get("components").?.object.get("schemas").?.object;
    const title = string(info, "title");
    var p: Page = .{ .a = a };
    try p.add("<!doctype html>\n<html lang=\"en\">\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>{s}</title>\n<link rel=\"icon\" href=\"/icon.svg\" type=\"image/svg+xml\">\n{s}\n<h1>{s}</h1>\n", .{ title, look, title });
    try p.markdown(string(info, "description"));
    try p.add("\n<p><a href=\"/api/openapi.json\">openapi.json</a> describes the same calls for tools. <a href=\"/\">Back to your boards</a></p>\n<nav>", .{});
    const tags = all.get("tags").?.array.items;
    for (tags) |t| try p.add("<a href=\"#{s}\">{s}</a>", .{ try slug(a, string(t.object, "name")), string(t.object, "name") });
    try p.add("<a href=\"#types\">Types</a></nav>\n", .{});
    for (tags) |t| {
        const name = string(t.object, "name");
        try p.add("<h2 id=\"{s}\">{s}</h2>", .{ try slug(a, name), name });
        try p.markdown(string(t.object, "description"));
        try p.add("\n", .{});
        for (try sorted(a, paths)) |path| {
            const calls = paths.get(path).?.object;
            for (try sorted(a, calls)) |method| {
                const about = calls.get(method).?.object;
                for ((about.get("tags") orelse continue).array.items) |x| if (eql(u8, x.string, name)) {
                    try p.call(.{ .method = try std.ascii.allocUpperString(a, method), .path = path, .about = about });
                };
            }
        }
    }
    try p.add("<h2 id=\"types\">Types</h2>\n", .{});
    for (try sorted(a, schemas)) |name| {
        try p.add("<div id=\"{s}\" class=\"in\"><h3>{s}</h3>", .{ name, name });
        try p.table(schemas.get(name).?.object);
        try p.add("</div>\n", .{});
    }
    try p.add("</html>\n", .{});
    return p.out.items;
}

/// The guide that agents read before they have access. It holds nothing but this install's address
/// and version.
pub fn guide(a: Allocator, url: []const u8, version: []const u8, commit: []const u8, teams: bool) Allocator.Error![]const u8 {
    const v: ?std.SemanticVersion = std.SemanticVersion.parse(version) catch null;
    const released = v != null and v.?.build == null;
    const skill = try std.mem.concat(a, u8, &.{ "https://raw.githubusercontent.com/ubermuda/boardie/", if (released) "v" else "", if (released) version else if (commit.len > 0) commit else "main", "/skills/boardie/SKILL.md" });
    const text = @embedFile("agents.md");
    // What isn't so with several teams.
    const start = std.mem.find(u8, text, "{{if not .Teams}}").?;
    const end = std.mem.find(u8, text, "{{end}}").?;
    const whole = try std.mem.concat(a, u8, &.{ text[0..start], if (teams) "" else text[start + "{{if not .Teams}}".len .. end], text[end + "{{end}}".len ..] });
    return std.mem.replaceOwned(u8, a, try std.mem.replaceOwned(u8, a, whole, "{{.URL}}", url), "{{.Skill}}", skill);
}

test html {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try html(a, false);
    for ([_][]const u8{ "<h3>Card</h3>", "id=\"archive\"", ">list of ", "One of: " }) |s| try t.expect(std.mem.find(u8, page, s) != null);
    const text = try openapi(a, false);
    const v = try std.json.parseFromSliceLeaky(Value, a, text, .{});
    try t.expectEqualStrings(build.version, v.object.get("info").?.object.get("version").?.string);
    const g = try guide(a, "https://b.example.com", "0.1.2", "abc", false);
    try t.expect(std.mem.find(u8, g, "{{") == null and std.mem.find(u8, g, "/v0.1.2/skills") != null);
    // With several teams, nobody who signs in runs the server.
    const theirs = try openapi(a, true);
    const w = try std.json.parseFromSliceLeaky(Value, a, theirs, .{});
    try t.expectEqual(@as(usize, 9), v.object.get("paths").?.object.count() - w.object.get("paths").?.object.count());
    for ([_][]const u8{ "New versions", "/setup", "/asks", "/pick", "\"Updates\"" }) |s| try t.expect(std.mem.find(u8, theirs, s) == null);
    try t.expect(std.mem.find(u8, theirs, "\"Session\"") != null and std.mem.find(u8, try html(a, true), "New versions") == null);
}

/// Uses the same enum that dispatches requests, including uploads and live streams.
fn checkRoutes(a: Allocator, description: Value) !void {
    var seen: std.ArrayList(Route) = .empty;
    const paths = description.object.get("paths").?.object;
    var entries = paths.iterator();
    while (entries.next()) |entry| {
        var operations = entry.value_ptr.object.iterator();
        while (operations.next()) |operation| {
            const method = operation.key_ptr.*;
            // A Path Item may also have parameters, a summary, or extensions.
            const verbs = [_][]const u8{ "get", "put", "post", "delete", "patch", "head", "options", "trace" };
            const is_method = for (verbs) |verb| {
                if (eql(u8, method, verb)) break true;
            } else false;
            if (!is_method) continue;
            if (!std.mem.startsWith(u8, entry.key_ptr.*, "/api/v1/")) return error.UnknownOperation;
            const route = try Route.described(a, method, entry.key_ptr.*) orelse return error.UnknownOperation;
            if (std.mem.findScalar(Route, seen.items, route) != null) return error.DuplicateOperation;
            try seen.append(a, route);
        }
    }
    for (std.enums.values(Route)) |route| {
        if (std.mem.findScalar(Route, seen.items, route) == null) return error.MissingOperation;
    }
}

test "OpenAPI routes match the server in both directions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const description = try std.json.parseFromSliceLeaky(Value, a, described, .{});
    try checkRoutes(a, description);

    // A documented call that nobody implements must fail.
    var extra = try std.json.parseFromSliceLeaky(Value, a, described, .{});
    const operation = try std.json.parseFromSliceLeaky(Value, a, "{\"get\":{}}", .{});
    try extra.object.getPtr("paths").?.object.put(a, "/api/v1/no-such-operation", operation);
    try std.testing.expectError(error.UnknownOperation, checkRoutes(a, extra));

    // Leaving out a real call must also fail.
    var missing = try std.json.parseFromSliceLeaky(Value, a, described, .{});
    _ = missing.object.getPtr("paths").?.object.getPtr("/api/v1/session").?.object.swapRemove("get");
    try std.testing.expectError(error.MissingOperation, checkRoutes(a, missing));
}
