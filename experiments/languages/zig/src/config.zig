//! The server's settings, from the environment. The names are those of the Go server.
const std = @import("std");
const Allocator = std.mem.Allocator;
const network = @import("address").network;
const Titles = @import("outside").titles.Which;

pub const Config = struct {
    /// The address people open, without a slash at the end.
    url: []const u8,
    https: bool,
    /// The host in that address, with its port and without.
    host: []const u8,
    hostname: []const u8,
    database: []const u8,
    listen: []const u8,
    proxies: []const network.Range,
    only_local: bool,
    /// Several teams share the server, each with its own owner and people. Nobody sees anything of another
    /// team, and new ones are added from the command line.
    teams: bool,
    /// The most people on one board, with whoever made it. 0 is no limit.
    board_people: u32,
    /// Only for a hosted beta: how many people everybody on a team can invite. With 0, only its owner can,
    /// without a limit.
    beta_invites_each: u32,
    /// Which pages the server asks for their title when somebody adds a link.
    link_titles: Titles,
    /// A folder, or s3://bucket with its settings.
    files: []const u8,
    max_upload_mb: u32,
    /// The most that one team can store, or everybody on an install without teams. 0 is no limit.
    team_files_mb: u32,
    team_text_mb: u32,
    requests: u32,
    /// What answers with the latest release.
    releases: []const u8,
    /// Has pictures of people by the hash of their email address.
    gravatar: []const u8,
    /// Another address with the files of the web app, such as a CDN, or empty.
    assets: []const u8,
    smtp: ?Smtp,
    terms: ?Terms,
    oidc: ?Oidc,

    pub const Oidc = struct { issuer: []const u8, id: []const u8, secret: []const u8, name: []const u8 };

    pub const Smtp = struct { host: []const u8, port: u16, username: []const u8, password: []const u8, from: []const u8 };

    /// What people agree to before they come in, on a server for several teams. They are asked again when the
    /// version changes, which is any text, such as a date.
    pub const Terms = struct { version: []const u8, url: []const u8, privacy: []const u8 };

    pub const Error = error{ WrongSetting, OutOfMemory };

    pub fn load(a: Allocator, env: *const std.process.Environ.Map) Error!Config {
        const url = std.mem.trimEnd(u8, try required(env, "BOARDIE_URL"), "/");
        const wrong_url = "BOARDIE_URL must be a full address such as https://boardie.example.com";
        const uri = std.Uri.parse(url) catch return wrong(wrong_url, .{});
        const https = std.mem.eql(u8, uri.scheme, "https");
        if (!https and !std.mem.eql(u8, uri.scheme, "http")) return wrong(wrong_url, .{});
        const host = url[(std.mem.find(u8, url, "://") orelse return wrong(wrong_url, .{})) + 3 ..];
        if (host.len == 0) return wrong(wrong_url, .{});
        if (std.mem.findAny(u8, host, "/?#@") != null) return wrong("BOARDIE_URL can’t have a path: the app needs its own host name", .{});

        var ranges: std.ArrayList(network.Range) = .empty;
        var it = std.mem.splitScalar(u8, env.get("BOARDIE_TRUSTED_PROXIES") orelse "", ',');
        while (it.next()) |x| {
            const s = std.mem.trim(u8, x, " \t");
            if (s.len == 0) continue;
            try ranges.append(a, network.Range.parse(s) orelse return wrong("BOARDIE_TRUSTED_PROXIES: \"{s}\" is not an IP address or range", .{s}));
        }

        const assets = std.mem.trimEnd(u8, env.get("BOARDIE_ASSETS_URL") orelse "", "/");
        if (assets.len > 0 and !usable(assets)) return wrong("BOARDIE_ASSETS_URL must be a full address such as https://files.example.com", .{});

        const issuer = env.get("BOARDIE_OIDC_ISSUER") orelse "";
        const id = env.get("BOARDIE_OIDC_CLIENT_ID") orelse "";
        if (issuer.len > 0 and id.len == 0) return wrong("BOARDIE_OIDC_CLIENT_ID is needed for OpenID Connect", .{});
        const only_local = on(env, "BOARDIE_ONLY_LOCAL");
        const teams = on(env, "BOARDIE_TEAMS");
        if (teams and only_local) return wrong("BOARDIE_ONLY_LOCAL can't be used with BOARDIE_TEAMS, where everybody signs in", .{});
        const invites = try limit(env, "BOARDIE_BETA_INVITES_EACH");
        if (invites > 0 and !teams) return wrong("BOARDIE_BETA_INVITES_EACH is for BOARDIE_TEAMS, and can't be below 0", .{});
        const mail = env.get("BOARDIE_SMTP_HOST") orelse "";
        if (teams and mail.len == 0) return wrong("BOARDIE_SMTP_HOST is needed with BOARDIE_TEAMS, to check that an email address belongs to whoever adds it", .{});
        const terms: Terms = .{ .version = env.get("BOARDIE_TERMS_VERSION") orelse "", .url = env.get("BOARDIE_TERMS_URL") orelse "", .privacy = env.get("BOARDIE_TERMS_PRIVACY_URL") orelse "" };
        const some_terms = terms.version.len + terms.url.len + terms.privacy.len > 0;
        if (some_terms) {
            if (!teams) return wrong("BOARDIE_TERMS_URL is for BOARDIE_TEAMS, where people agree to them when they come in", .{});
            if (terms.version.len == 0 or terms.version.len > 100) return wrong("BOARDIE_TERMS_VERSION is needed with BOARDIE_TERMS_URL, such as the date they are from", .{});
            const full = " must be a full address such as https://example.com/terms";
            if (!isPage(terms.url)) return wrong("BOARDIE_TERMS_URL" ++ full, .{});
            if (!isPage(terms.privacy)) return wrong("BOARDIE_TERMS_PRIVACY_URL" ++ full, .{});
        }
        const link_titles = std.meta.stringToEnum(Titles, given(env, "BOARDIE_LINK_TITLES", "public")) orelse return wrong("BOARDIE_LINK_TITLES must be public, all, or off", .{});
        if (teams and link_titles == .all) return wrong("BOARDIE_LINK_TITLES can't be all with BOARDIE_TEAMS, or everybody could read titles from the network of the server", .{});
        const from = env.get("BOARDIE_SMTP_FROM") orelse "";
        if (mail.len > 0 and from.len == 0) return wrong("BOARDIE_SMTP_FROM is needed to send email", .{});
        return .{
            .url = url,
            .https = https,
            .host = host,
            .hostname = network.withoutPort(host),
            .database = try required(env, "BOARDIE_DATABASE_URL"),
            .listen = given(env, "BOARDIE_LISTEN", ":8080"),
            .proxies = ranges.items,
            .only_local = only_local,
            .teams = teams,
            .board_people = try limit(env, "BOARDIE_BOARD_PEOPLE"),
            .beta_invites_each = invites,
            .link_titles = link_titles,
            .files = given(env, "BOARDIE_FILES", "/data/files"),
            .releases = given(env, "BOARDIE_RELEASES_URL", "https://api.github.com/repos/ubermuda/boardie/releases/latest"),
            .gravatar = std.mem.trimEnd(u8, given(env, "BOARDIE_GRAVATAR_URL", "https://gravatar.com/avatar/"), "/"),
            .assets = assets,
            .smtp = if (mail.len == 0) null else .{
                .host = mail,
                .port = std.math.cast(u16, try number(env, "BOARDIE_SMTP_PORT", 587)) orelse return wrong("BOARDIE_SMTP_PORT must be a port", .{}),
                .username = env.get("BOARDIE_SMTP_USERNAME") orelse "",
                .password = env.get("BOARDIE_SMTP_PASSWORD") orelse "",
                .from = from,
            },
            .terms = if (some_terms) terms else null,
            .max_upload_mb = try number(env, "BOARDIE_MAX_UPLOAD_MB", 25),
            .team_files_mb = try limit(env, "BOARDIE_TEAM_FILES_MB"),
            .team_text_mb = try limit(env, "BOARDIE_TEAM_TEXT_MB"),
            .requests = try number(env, "BOARDIE_REQUESTS_PER_MINUTE", 3000),
            .oidc = if (issuer.len == 0) null else .{
                .issuer = issuer,
                .id = id,
                .secret = env.get("BOARDIE_OIDC_CLIENT_SECRET") orelse "",
                .name = env.get("BOARDIE_OIDC_NAME") orelse "OpenID Connect",
            },
        };
    }

    /// Whether something is the whole address of a page.
    fn isPage(address: []const u8) bool {
        const uri = std.Uri.parse(address) catch return false;
        if (!std.mem.eql(u8, uri.scheme, "https") and !std.mem.eql(u8, uri.scheme, "http")) return false;
        const host = uri.host orelse return false;
        return !host.isEmpty();
    }

    test isPage {
        const t = std.testing;
        for ([_][]const u8{ "https://example.com/terms", "http://localhost:8000/a?b#c" }) |s| try t.expect(isPage(s));
        for ([_][]const u8{ "", "example.com/terms", "javascript:alert(1)", "https://", "https:///terms", "/terms" }) |s| try t.expect(!isPage(s));
    }

    /// Whether pages can load files from an address. It goes into their code and headers.
    fn usable(address: []const u8) bool {
        for (address) |c| if (c <= ' ' or c >= 0x7f or std.mem.findScalar(u8, "\"'<>;,?#\\", c) != null) return false;
        const uri = std.Uri.parse(address) catch return false;
        var b: [std.Io.net.HostName.max_len]u8 = undefined;
        const host = (std.Io.net.HostName.fromUri(uri, &b) catch return false).bytes;
        if (std.mem.eql(u8, uri.scheme, "https")) return true;
        return std.mem.eql(u8, uri.scheme, "http") and (std.mem.eql(u8, host, "localhost") or std.mem.eql(u8, host, "127.0.0.1"));
    }

    test usable {
        const t = std.testing;
        for ([_][]const u8{ "https://files.example.com", "https://example.com:8443/boardie", "http://localhost:9000", "http://127.0.0.1" }) |s| try t.expect(usable(s));
        for ([_][]const u8{ "files.example.com", "http://files.example.com", "https://", "https://x.example/?a", "https://x.example/#a", "https://x.example;script-src *", "https://x.example/\"", "https://x.example/a b", "https://x.example/\r\nx" }) |s| try t.expect(!usable(s));
    }

    fn given(env: *const std.process.Environ.Map, comptime name: []const u8, default: []const u8) []const u8 {
        const v = env.get(name) orelse "";
        return if (v.len > 0) v else default;
    }

    fn limit(env: *const std.process.Environ.Map, comptime name: []const u8) Error!u32 {
        return std.fmt.parseInt(u32, given(env, name, "0"), 10) catch wrong(name ++ " must be a number, or 0 for no limit", .{});
    }

    fn on(env: *const std.process.Environ.Map, comptime name: []const u8) bool {
        return std.mem.eql(u8, env.get(name) orelse "", "true");
    }

    fn wrong(comptime format: []const u8, args: anytype) Error {
        std.log.err(format, args);
        return error.WrongSetting;
    }

    fn required(env: *const std.process.Environ.Map, comptime name: []const u8) Error![]const u8 {
        const v = env.get(name) orelse "";
        return if (v.len > 0) v else wrong(name ++ " is required", .{});
    }

    fn number(env: *const std.process.Environ.Map, comptime name: []const u8, default: u32) Error!u32 {
        const v = env.get(name) orelse "";
        if (v.len == 0) return default;
        const n = std.fmt.parseInt(u32, v, 10) catch 0;
        return if (n > 0) n else wrong(name ++ " must be a number of at least 1", .{});
    }
};
