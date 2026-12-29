//! HTML for the admin page. Static fragments are literals. Every value from a
//! request, database, or another server is escaped before it goes on the page.
const std = @import("std");
const pages = @import("admin_pages.zig");
const invites = @import("admin_invites.zig");
const store = @import("store.zig");
const Config = @import("config.zig").Config;
const R = *@import("rules.zig").Request;
const E = @import("rules.zig").Request.Error;
const S = []const u8;
const mb = pages.mb;
const percent = pages.percent;
const day = pages.day;
const size = pages.size;

fn icon(comptime name: S, comptime width: usize) S {
    @setEvalBranchQuota(100000);
    for (@import("admin_files").files) |f| {
        if (!std.mem.eql(u8, "icons/" ++ name ++ ".svg", f.name)) continue;
        const start = std.mem.find(u8, f.bytes, "<svg").?;
        const body = f.bytes[std.mem.findScalarPos(u8, f.bytes, start, '>').? + 1 ..];
        return std.fmt.comptimePrint("<svg width=\"{d}\" height=\"{d}\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\">{s}", .{ width, width, std.mem.trim(u8, body, " \n\r\t") });
    }
    @compileError("Missing icon " ++ name);
}

pub const View = struct {
    r: R,
    report: @import("admin_health.zig").Report,
    out: std.ArrayList(u8) = .empty,

    pub fn raw(v: *View, comptime text: S) E!void {
        try v.out.appendSlice(v.r.a, text);
    }
    pub fn finish(v: *View) E!S {
        try v.raw("</main></body></html>");
        return v.out.items;
    }
    fn write(v: *View, comptime text: S, args: anytype) E!void {
        comptime var tail = text;
        inline for (args) |value| {
            const at = comptime std.mem.find(u8, tail, "{}").?;
            try v.raw(tail[0..at]);
            tail = tail[at + 2 ..];
            switch (@typeInfo(@TypeOf(value))) {
                .int, .comptime_int => try v.out.print(v.r.a, "{d}", .{value}),
                else => try v.escape(value),
            }
        }
        try v.raw(tail);
    }
    fn escape(v: *View, s: S) E!void {
        for (s) |ch| switch (ch) {
            '<' => try v.raw("&lt;"),
            '>' => try v.raw("&gt;"),
            '&' => try v.raw("&amp;"),
            '"' => try v.raw("&quot;"),
            '\'' => try v.raw("&#39;"),
            else => try v.out.append(v.r.a, ch),
        };
    }

    pub fn top(v: *View, page: anytype, title: S) E!void {
        const problem = v.r.message;
        const wrong = v.report.wrong();
        try v.write("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>{} · Boardie beta</title><link rel=\"icon\" href=\"/files/bird.svg\"><link rel=\"stylesheet\" href=\"/files/admin.css\"><script src=\"/files/admin.js\" defer></script></head>\n<body><header class=\"top\"><span class=\"home\"><img src=\"/files/bird.svg\" width=\"26\" height=\"26\" alt=\"\"><span>Boardie beta</span></span><nav>\n<a href=\"/\"", .{title});
        if (page == .seats) {
            try v.raw(" aria-current=\"page\"");
        }
        try v.raw(">");
        try v.raw(comptime icon("armchair", 18));
        try v.raw("Seats</a>\n<a href=\"/teams\"");
        if (page == .teams or page == .team) {
            try v.raw(" aria-current=\"page\"");
        }
        try v.raw(">");
        try v.raw(comptime icon("users", 18));
        try v.raw("Teams</a>\n<a href=\"/health\"");
        if (page == .health) {
            try v.raw(" aria-current=\"page\"");
        }
        try v.raw(">");
        try v.raw(comptime icon("activity", 18));
        try v.raw("Health");
        if (wrong > 0) {
            try v.raw("<i class=\"dot\" role=\"img\" aria-label=\"Something to look at\"></i>");
        }
        try v.raw("</a>\n</nav></header><main class=\"wrap\">");
        if (problem.len > 0) {
            try v.write("<p class=\"problem\" role=\"alert\">{}</p>", .{problem});
        }
    }
    pub fn seats(v: *View, limited: bool, s: @import("beta.zig").Seats, waiting: []const invites.Waiting, count: usize, most: usize, sent: []const invites.Invitation, others: i64, email: S) E!void {
        const r = v.r;
        const left = s.left();
        const more = @min(count - waiting.len, 50);
        try v.raw("<section class=\"sec\">");
        if (limited) {
            try v.raw("<h1>");
            if (left == 1) {
                try v.raw("1 seat");
            } else {
                try v.write("{} seats", .{left});
            }
            try v.write(" left</h1>\n<div class=\"box pad stack\"><div class=\"bar\" role=\"img\" aria-label=\"Of {} seats, {} are taken, {} are held by invitations, and {} are left\"><i class=\"b1\" style=\"flex: {}\"></i><i class=\"b2\" style=\"flex: {}\"></i><i class=\"b3\" style=\"flex: {}\"></i></div>\n<div class=\"nums\"><div><b>{}</b><span><i class=\"b1\"></i>", .{ s.total, s.in, s.invited, left, s.in, s.invited, left, s.in });
            if (s.in == 1) {
                try v.raw("person is");
            } else {
                try v.raw("people are");
            }
            try v.write(" in</span></div><div><b>{}</b><span><i class=\"b2\"></i>invited</span></div><div><b>{}</b><span><i class=\"b3\"></i>left of {}</span></div></div>\n<details class=\"open\"><summary class=\"btn s\">", .{ s.invited, left, s.total });
            try v.raw(comptime icon("plus", 18));
            try v.raw("Add seats</summary><form class=\"formr\" method=\"post\" action=\"/seats\"><div class=\"short\"><label class=\"l\" for=\"add\">Seats to add</label><input class=\"field\" id=\"add\" name=\"seats\" type=\"number\" min=\"1\" max=\"1000000\" value=\"50\" required></div><button class=\"btn\">Add seats</button><p class=\"hint\">Everybody who watches the number sees it change.</p></form></details></div>");
        } else {
            try v.raw("<h1>No limit on seats</h1><div class=\"box pad stack\"><p>Anybody with an invite can come in. Set how many people there can be, in all teams together.</p><form class=\"formr\" method=\"post\" action=\"/seats\"><div class=\"short\"><label class=\"l\" for=\"add\">Seats</label><input class=\"field\" id=\"add\" name=\"seats\" type=\"number\" min=\"1\" max=\"1000000\" value=\"100\" required></div><button class=\"btn\">Set the seats</button></form></div>");
        }
        try v.raw("</section>\n<section class=\"sec\"><div class=\"sect adds\">");
        try v.raw(comptime icon("clock", 20));
        try v.write("<h2>Waiting list</h2><span class=\"n\">{}</span>", .{count});
        if (most > 0) {
            try v.raw("<details class=\"open\" name=\"invite\"><summary class=\"btn s m\">");
            try v.raw(comptime icon("users", 16));
            try v.write("Invite several</summary><form class=\"box pad formr\" method=\"post\" action=\"/waiting/first\" data-left=\"{}\"><div class=\"short\"><label class=\"l\" for=\"many\">How many</label><input class=\"field\" id=\"many\" name=\"many\" type=\"number\" min=\"1\" max=\"{}\" value=\"{}\" required></div><button class=\"btn\"><span>Invite the first <span data-n>ones</span></span></button><p class=\"hint\">Those who wait longest go first. <span data-then>{} seats are left.</span></p></form></details>", .{ left, most, @min(5, most), left });
        }
        try v.raw("<details class=\"open\" name=\"invite\"");
        if (email.len > 0) {
            try v.raw(" open");
        }
        try v.raw("><summary class=\"btn s m\">");
        try v.raw(comptime icon("at-sign", 16));
        try v.write("Invite an address</summary><form class=\"box pad formr\" method=\"post\" action=\"/invitations\"><div class=\"mail\"><label class=\"l\" for=\"mail\">Email address</label><input class=\"field\" id=\"mail\" name=\"email\" type=\"email\" value=\"{}\" placeholder=\"linda@example.com\" required></div><button class=\"btn\">Send the invitation</button><p class=\"hint full\">They get a link that works for 7 days", .{email});
        if (limited) {
            try v.raw(", and it takes a seat now");
        }
        try v.raw(".</p></form></details></div>");
        if (waiting.len > 0) {
            try v.raw("<div class=\"box\"><div class=\"scroll\"><table class=\"t\"><thead><tr><th scope=\"col\" style=\"width: 48%\">Email address</th><th scope=\"col\" style=\"width: 24%\">Waiting since</th><th scope=\"col\" style=\"width: 28%\"><span class=\"hide\">What to do</span></th></tr></thead><tbody>");
            for (waiting) |i| {
                try v.write("<tr><th scope=\"row\"><span class=\"strong\">{}</span></th><td data-l=\"Waiting since\"><span class=\"soft\">{}</span></td><td><div class=\"end-c\"><form method=\"post\" action=\"/waiting/{}/invite\"><button class=\"btn s m\" aria-label=\"Invite {}\">Invite</button></form><button type=\"button\" class=\"btn s m x\" popovertarget=\"w{}\" aria-label=\"Remove {} from the list\">", .{ i.email, try day(r, i.at, false), i.id, i.email, i.id, i.email });
                try v.raw(comptime icon("x", 16));
                try v.write("</button></div>\n<div class=\"dlg\" id=\"w{}\" popover role=\"dialog\" aria-label=\"Remove from the list\"><form method=\"post\" action=\"/waiting/{}/remove\"><h2>Remove {} from the list?</h2><p>Their address is deleted, and they aren’t told. They can ask for a spot again.</p><div class=\"acts\"><button type=\"button\" class=\"btn s\" popovertarget=\"w{}\" popovertargetaction=\"hide\" autofocus>Cancel</button><button class=\"btn\">Remove</button></div></form></div></td></tr>", .{ i.id, i.id, i.email, i.id });
            }
            try v.raw("</tbody></table></div>");
            if (more > 0) {
                try v.write("<a class=\"more\" href=\"/?show={}\">Show {} more</a>", .{ waiting.len + 50, more });
            }
            try v.raw("</div>");
        } else {
            try v.raw("<div class=\"box pad\"><p>");
            if (limited) {
                try v.raw("Nobody is waiting.");
            } else {
                try v.raw("People can ask for a spot once there is a limit on seats.");
            }
            try v.raw("</p></div>");
        }
        try v.raw("</section>\n<section class=\"sec\"><div class=\"sect\">");
        try v.raw(comptime icon("mail", 20));
        try v.write("<h2>Invitations not used yet</h2><span class=\"n\">{}</span></div>", .{sent.len});
        if (sent.len > 0 or others > 0) {
            try v.raw("<div class=\"box\">");
            if (sent.len > 0) {
                try v.raw("<div class=\"scroll\"><table class=\"t\"><thead><tr><th scope=\"col\" style=\"width: 40%\">Email address</th><th scope=\"col\" style=\"width: 14%\">Sent</th><th scope=\"col\" style=\"width: 20%\">Works until</th><th scope=\"col\" style=\"width: 26%\"><span class=\"hide\">What to do</span></th></tr></thead><tbody>");
                for (sent) |i| {
                    const who = if (i.email.len > 0) i.email else i.name;
                    try v.write("<tr><th scope=\"row\"><span class=\"strong\">{}</span>", .{who});
                    if (i.email.len == 0) {
                        try v.raw("<small>A link made with boardie add-team</small>");
                    }
                    try v.write("</th><td data-l=\"Sent\"><span class=\"soft\">{}</span></td><td data-l=\"Works until\">", .{try day(r, i.sent(), false)});
                    if (i.until.us <= r.now().us) {
                        try v.write("<span class=\"tag bad\">Ran out {}</span>", .{try day(r, i.until, true)});
                    } else {
                        try v.write("<span class=\"soft\">{}</span>", .{try day(r, i.until, false)});
                    }
                    try v.raw("</td><td><div class=\"end-c\">");
                    if (i.email.len > 0) {
                        try v.write("<form method=\"post\" action=\"/invitations/{}/again\"><button class=\"btn s m\" aria-label=\"Send the invitation to {} again\">Send again</button></form>", .{ i.id, who });
                    }
                    try v.write("<button type=\"button\" class=\"btn s m x\" popovertarget=\"i{}\" aria-label=\"Withdraw the invitation to {}\">", .{ i.id, who });
                    try v.raw(comptime icon("x", 16));
                    try v.write("</button></div>\n<div class=\"dlg\" id=\"i{}\" popover role=\"dialog\" aria-label=\"Withdraw the invitation\"><form method=\"post\" action=\"/invitations/{}/withdraw\"><h2>Withdraw the invitation to {}?</h2><p>The link stops working, and they aren’t told.", .{ i.id, i.id, who });
                    if (i.until.us > r.now().us) {
                        try v.raw(" Their seat is free again.");
                    }
                    try v.write("</p><div class=\"acts\"><button type=\"button\" class=\"btn s\" popovertarget=\"i{}\" popovertargetaction=\"hide\" autofocus>Cancel</button><button class=\"btn\">Withdraw</button></div></form></div></td></tr>", .{i.id});
                }
                try v.raw("</tbody></table></div>");
            }
            if (others > 0) {
                try v.raw("<p class=\"more\">");
                if (sent.len > 0) {
                    try v.write("{} more ", .{others});
                    if (others == 1) {
                        try v.raw("was");
                    } else {
                        try v.raw("were");
                    }
                } else if (others == 1) {
                    try v.raw("1 was");
                } else {
                    try v.write("{} were", .{others});
                }
                try v.raw(" sent by people who are in, to somebody for their own team.</p>");
            }
            try v.raw("</div>");
        } else {
            try v.raw("<div class=\"box pad\"><p>There are none.</p></div>");
        }
        try v.raw("</section>");
    }
    pub fn teams(v: *View, c: Config, total: usize, filter: S, shown: []const pages.Team, count: usize) E!void {
        const r = v.r;
        const more = @min(count - shown.len, 50);
        try v.write("<section class=\"sec\"><div class=\"sect\"><h1>Teams</h1><span class=\"n\">{}</span><form class=\"end find\" action=\"/teams\" role=\"search\"><input class=\"field\" type=\"search\" name=\"find\" value=\"{}\" aria-label=\"Find a person or an email address\" placeholder=\"Find a person or an address\"></form></div>\n<p class=\"soft\">", .{ total, filter });
        if (c.team_files_mb > 0 and c.team_text_mb > 0) {
            try v.write("Each can store {} MB of files and {} MB of text. ", .{ c.team_files_mb, c.team_text_mb });
        }
        try v.raw("What is on their boards isn’t shown here.</p>");
        if (shown.len > 0) {
            try v.raw("<div class=\"box\"><div class=\"scroll\"><table class=\"t\"><thead><tr><th scope=\"col\" style=\"width: 32%\">Owner</th><th scope=\"col\" style=\"width: 11%\">People</th><th scope=\"col\" style=\"width: 19%\">Files</th><th scope=\"col\" style=\"width: 17%\">Text</th><th scope=\"col\" style=\"width: 21%\">Last active</th></tr></thead><tbody>");
            for (shown) |t| {
                try v.write("<tr><th scope=\"row\"><a class=\"strong\" href=\"/teams/{}\">{}</a><small>{}</small></th><td data-l=\"People\">{}</td>\n<td data-l=\"Files\"><span class=\"use", .{ t.owner, t.first().name, t.first().email, t.joined });
                if (percent(t.files, c.team_files_mb) >= 95) {
                    try v.raw(" bad");
                }
                try v.write("\">{} MB", .{mb(t.files)});
                if (c.team_files_mb > 0) {
                    try v.write("<u><i style=\"width: {}%\"></i></u>", .{percent(t.files, c.team_files_mb)});
                }
                try v.raw("</span></td>\n<td data-l=\"Text\"><span class=\"use");
                if (percent(t.text, c.team_text_mb) >= 95) {
                    try v.raw(" bad");
                }
                try v.write("\">{} MB", .{mb(t.text)});
                if (c.team_text_mb > 0) {
                    try v.write("<u><i style=\"width: {}%\"></i></u>", .{percent(t.text, c.team_text_mb)});
                }
                try v.raw("</span></td>\n<td data-l=\"Last active\">");
                if (t.pause != null) {
                    try v.raw("<span class=\"tag\">");
                    try v.raw(comptime icon("pause", 13));
                    try v.write("Paused {}</span>", .{try day(r, t.pause.?.at, true)});
                } else {
                    try v.write("<span class=\"soft\">{}</span>", .{try day(r, t.last, false)});
                }
                try v.raw("</td></tr>");
            }
            try v.raw("</tbody></table></div>");
            if (more > 0) {
                try v.write("<a class=\"more\" href=\"/teams?find={}&amp;show={}\">Show {} more</a>", .{ try @import("oidc.zig").escaped(r, filter), shown.len + 50, more });
            }
            try v.raw("</div>");
        } else if (filter.len > 0) {
            try v.write("<div class=\"box pad\"><p>Nobody here has “{}” in their name or address.</p></div>", .{filter});
        } else {
            try v.raw("<div class=\"box pad\"><p>There are no teams yet. One is here once its first person came in.</p></div>");
        }
        try v.raw("</section>");
    }
    pub fn team(v: *View, c: Config, t: pages.Team, title: S) E!void {
        const r = v.r;
        const command = try pages.command(r, t.first().email, t.owner);
        try v.raw("<section class=\"sec\"><div><a class=\"back\" href=\"/teams\">");
        try v.raw(comptime icon("arrow-left", 18));
        try v.write("All teams</a><h1>{}</h1><p class=\"soft\">", .{title});
        if (t.first().email.len > 0) {
            try v.write("{} · ", .{t.first().email});
        }
        if (t.pause != null) {
            try v.write("Paused {}", .{try day(r, t.pause.?.at, true)});
        } else {
            try v.write("Last active {}", .{try day(r, t.last, true)});
        }
        try v.write(" · {} ", .{t.agents});
        if (t.agents == 1) {
            try v.raw("agent or script");
        } else {
            try v.raw("agents and scripts");
        }
        try v.raw("</p></div></section>\n<section class=\"sec\"><div class=\"sect\">");
        try v.raw(comptime icon("users", 20));
        try v.write("<h2>People</h2><span class=\"n\">{}</span></div><div class=\"box\"><div class=\"scroll\"><table class=\"t\"><thead><tr><th scope=\"col\">Name</th><th scope=\"col\">Invited by</th><th scope=\"col\">Invited</th>", .{t.joined});
        if (c.terms != null) {
            try v.raw("<th scope=\"col\">Accepted the terms</th>");
        }
        try v.raw("<th scope=\"col\">Last active</th></tr></thead><tbody>");
        for (t.people.items) |p| {
            if (p.joined) {
                try v.write("<tr><th scope=\"row\"><span class=\"strong\">{}</span><small>{}</small></th><td data-l=\"Invited by\">{}</td><td data-l=\"Invited\">{}</td>", .{ p.name, p.email, t.by(p), try day(r, p.created, false) });
                if (c.terms != null) {
                    try v.raw("<td data-l=\"Accepted the terms\">");
                    {
                        const terms = t.accepted.get(p.id) orelse store.Agreed{ .version = "", .at = .{ .us = 0 } };
                        if (terms.version.len > 0) {
                            try v.write("Version {}, {}", .{ terms.version, try day(r, terms.at, true) });
                        } else {
                            try v.raw("Not yet");
                        }
                    }
                    try v.raw("</td>");
                }
                try v.write("<td data-l=\"Last active\">{}</td></tr>", .{try day(r, p.last, false)});
            }
        }
        try v.raw("</tbody></table></div>");
        for (t.people.items) |p| {
            if (p.joined or p.until == null or p.until.?.us <= r.now().us) continue;
            try v.write("<p class=\"more\">{} has an open invitation from {}, until {}.</p>", .{ if (p.name.len == 0) p.invite_email else p.name, t.by(p), try day(r, p.until, true) });
        }
        try v.raw("</div></section>\n<section class=\"sec\"><div class=\"sect\">");
        try v.raw(comptime icon("hard-drive", 20));
        try v.raw("<h2>Storage</h2></div><div class=\"box pad two\">\n<span class=\"use big");
        if (percent(t.files, c.team_files_mb) >= 95) {
            try v.raw(" bad");
        }
        try v.write("\"><span><b>{} MB</b> ", .{mb(t.files)});
        if (c.team_files_mb > 0) {
            try v.write("of {} MB ", .{c.team_files_mb});
        }
        try v.raw("of files</span>");
        if (c.team_files_mb > 0) {
            try v.write("<u><i style=\"width: {}%\"></i></u>", .{percent(t.files, c.team_files_mb)});
        }
        try v.raw("</span>\n<span class=\"use big");
        if (percent(t.text, c.team_text_mb) >= 95) {
            try v.raw(" bad");
        }
        try v.write("\"><span><b>{} MB</b> ", .{mb(t.text)});
        if (c.team_text_mb > 0) {
            try v.write("of {} MB ", .{c.team_text_mb});
        }
        try v.raw("of text</span>");
        if (c.team_text_mb > 0) {
            try v.write("<u><i style=\"width: {}%\"></i></u>", .{percent(t.text, c.team_text_mb)});
        }
        try v.raw("</span></div></section>");
        if (t.pause != null) {
            try v.raw("<section class=\"sec\"><div class=\"sect\">");
            try v.raw(comptime icon("pause", 20));
            try v.raw("<h2>This team is paused</h2></div><div class=\"box pad line\"><div class=\"mid\"><p>Nobody on it can open their boards, and their agents and scripts stop, until you resume it.</p>");
            if (t.pause.?.message) |message| {
                try v.write("<p class=\"said\">{}</p>", .{message});
            }
            try v.write("</div><form method=\"post\" action=\"/teams/{}/resume\"><button class=\"btn\">Resume team</button></form></div></section>", .{t.owner});
        } else {
            try v.raw("<section class=\"sec\"><div class=\"sect\">");
            try v.raw(comptime icon("pause", 20));
            try v.write("<h2>Pause this team</h2></div><div class=\"box pad line\"><p class=\"mid\">Nobody on it can open their boards, and their agents and scripts stop, until you resume it. Nothing is deleted.</p><button type=\"button\" class=\"btn s\" popovertarget=\"pause\">Pause team</button></div></section>\n<div class=\"dlg\" id=\"pause\" popover role=\"dialog\" aria-labelledby=\"pt\"><form method=\"post\" action=\"/teams/{}/pause\"><h2 id=\"pt\">Pause {}?</h2><p>", .{ t.owner, title });
            if (t.joined == 1) {
                try v.raw("1 person");
            } else {
                try v.write("{} people", .{t.joined});
            }
            try v.raw(" can’t open their boards");
            if (t.agents > 0) {
                try v.raw(", and their ");
                if (t.agents == 1) {
                    try v.raw("agent or script stops");
                } else {
                    try v.write("{} agents and scripts stop", .{t.agents});
                }
            }
            try v.raw(". Their seats stay taken. You can resume the team at any time.</p><div><label class=\"l\" for=\"why\">What they read <span class=\"soft\">(optional)</span></label><textarea class=\"field\" id=\"why\" name=\"message\" rows=\"3\" maxlength=\"500\" autofocus></textarea></div><div class=\"acts\"><button type=\"button\" class=\"btn s\" popovertarget=\"pause\" popovertargetaction=\"hide\">Cancel</button><button class=\"btn\">Pause team</button></div></form></div>");
        }
        try v.raw("<section class=\"sec\"><div class=\"sect\">");
        try v.raw(comptime icon("trash-2", 20));
        try v.write("<h2>Delete this team</h2></div><div class=\"box pad stack\"><p>There is no button for this. This command on the server first shows who is on the team, and only deletes with <code>--yes</code>:</p><div class=\"cmd\"><code>{}</code><button type=\"button\" class=\"btn s m\" data-copy=\"{}\" hidden>", .{ command, command });
        try v.raw(comptime icon("copy", 16));
        try v.raw("<span>Copy</span></button></div></div></section>");
    }
    pub fn health(v: *View) E!void {
        const r = v.r;
        const wrong = v.report.wrong();
        try v.raw("<section class=\"sec\"><h1>");
        if (wrong == 0) {
            try v.raw("Everything works");
        } else if (wrong == 1) {
            try v.raw("One thing to look at");
        } else {
            try v.write("{} things to look at", .{wrong});
        }
        try v.raw("</h1><div class=\"box h\">");
        for (v.report.lines) |line| {
            try v.raw("<div>");
            try v.sign(line.ok);
            try v.write("<span class=\"strong\">{}</span><span>{}</span><span class=\"soft\">{}</span></div>", .{ line.name, line.text, line.more });
        }
        if (v.report.disk) |d| {
            try v.raw("<div>");
            try v.sign(d.ok);
            try v.raw("<span class=\"strong\">Disk</span>");
            if (d.all > 0) {
                try v.raw("<span class=\"use big");
                if (!d.ok) {
                    try v.raw(" bad");
                }
                try v.write("\"><span>{} of {} used</span><u><i style=\"width: {}%\"></i></u>", .{ try size(r, d.used), try size(r, d.all), d.percent() });
                if (d.teams > 0) {
                    try v.raw("<span class=\"hint\">If ");
                    if (d.teams == 1) {
                        try v.raw("the one team was");
                    } else {
                        try v.write("all {} teams were", .{d.teams});
                    }
                    try v.write(" full: {}</span>", .{try size(r, d.full)});
                }
                try v.write("</span><span class=\"soft\">{} free</span>", .{try size(r, d.free)});
            } else {
                try v.raw("<span>Can’t be read</span><span></span>");
            }
            try v.raw("</div>");
        }
        try v.raw("</div><p class=\"hint\">Checked when you opened this page.</p></section>");
    }
    fn sign(v: *View, ok: bool) E!void {
        if (ok) {
            try v.raw("<span class=\"good\" role=\"img\" aria-label=\"Good\">");
            try v.raw(comptime icon("circle-check", 22));
            try v.raw("</span>");
        } else {
            try v.raw("<span class=\"bad\" role=\"img\" aria-label=\"Look at this\">");
            try v.raw(comptime icon("triangle-alert", 22));
            try v.raw("</span>");
        }
    }
};
