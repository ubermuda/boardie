//! Completes commands and flags. The scripts for the shells only ask the program itself, with
//! "boardie __complete board +sh": the words so far, and a + before the one that is being typed.
const std = @import("std");
const c = @import("main.zig");
const commands = @import("commands.zig").commands;
const Command = @import("commands.zig").Command;
const S = c.S;
const eq = c.eq;
const cat = c.cat;

const bash =
    \\# bash completion for boardie
    \\_boardie() {
    \\    local line IFS=$'\n'
    \\    COMPREPLY=()
    \\    while read -r line; do
    \\        [ "$line" = :files ] || COMPREPLY+=("${line%%$'\t'*}")
    \\    done < <("${COMP_WORDS[0]}" __completeplain "${COMP_WORDS[@]:1:COMP_CWORD-1}" "+${COMP_WORDS[COMP_CWORD]}" 2>/dev/null)
    \\}
    \\complete -o bashdefault -o default -F _boardie boardie
;
const zsh =
    \\#compdef boardie
    \\compdef _boardie boardie
    \\
    \\_boardie() {
    \\    local line
    \\    local -a found
    \\    for line in "${(@f)$("${words[1]}" __complete "${(@)words[2,CURRENT-1]}" "+${words[CURRENT]}" 2>/dev/null)}"; do
    \\        [[ -n $line ]] || continue
    \\        if [[ $line == :files ]]; then _files; return; fi
    \\        found+=("${line/$'\t'/:}")
    \\    done
    \\    _describe -V 'boardie' found
    \\}
    \\
    \\# Only when it is loaded by itself, and not with source.
    \\if [ "$funcstack[1]" = "_boardie" ]; then _boardie; fi
;
const fish =
    \\# fish completion for boardie
    \\function __boardie_complete
    \\    set -l words (commandline -opc)
    \\    set -l program $words[1]
    \\    set -e words[1]
    \\    set -l typed (commandline -ct)
    \\    set -l found (command $program __complete $words "+$typed" 2>/dev/null)
    \\    if test "$found[1]" = :files
    \\        __fish_complete_path "$typed"
    \\    else if set -q found[1]
    \\        printf '%s\n' $found
    \\    end
    \\end
    \\complete -c boardie -e
    \\complete -c boardie -f -a '(__boardie_complete)'
;
const powershell =
    \\# PowerShell completion for boardie
    \\Register-ArgumentCompleter -Native -CommandName 'boardie' -ScriptBlock {
    \\    param($typed, $ast, $cursor)
    \\    $words = @($ast.CommandElements | Select-Object -Skip 1 | Where-Object { $_.Extent.EndOffset -lt $cursor } | ForEach-Object { $_.ToString() })
    \\    $program = $ast.CommandElements[0].ToString()
    \\    & $program __complete @words "+$typed" 2>$null | Where-Object { $_ -and $_ -ne ':files' } | ForEach-Object {
    \\        $name, $about = $_ -split "`t", 2
    \\        if (-not $about) { $about = $name }
    \\        [System.Management.Automation.CompletionResult]::new($name, $name, 'ParameterValue', $about)
    \\    }
    \\}
;

pub fn script(shell: S, descriptions: bool) !void {
    const text: S = if (eq(shell, "bash")) bash else if (eq(shell, "zsh")) zsh else if (eq(shell, "fish")) fish else powershell;
    try c.line("{s}", .{if (descriptions) text else try std.mem.replaceOwned(u8, c.a, text, "__complete ", "__completeplain ")});
}

/// Prints each choice on a line, with a tab and what it does behind it, or ":files".
pub fn answer(words: []const [:0]const u8, descriptions: bool) !void {
    const out = try choices(words);
    if (out.len == 1 and eq(out[0], ":files")) return c.line(":files", .{});
    for (out) |x| {
        const name = std.mem.sliceTo(x, '\t');
        try c.line("{s}", .{if (descriptions and name.len + 1 < x.len) x else name});
    }
}

const Flag = struct { name: S, short: S, boolean: bool };
fn flagsOf(cmd: Command) []const Flag {
    var out: std.ArrayList(Flag) = .empty;
    var all = std.mem.tokenizeScalar(u8, cat(&.{ cmd.flags, " help:h? json?" }), ' ');
    while (all.next()) |raw| {
        var names = std.mem.splitScalar(u8, std.mem.trimEnd(u8, raw, "?"), ':');
        out.append(c.a, .{ .name = names.next().?, .short = names.next() orelse "", .boolean = raw[raw.len - 1] == '?' }) catch @panic("out of memory");
    }
    return out.items;
}
fn choices(words: []const [:0]const u8) ![]const S {
    var out: c.Strings = .empty;
    if (words.len == 0 or words[words.len - 1].len == 0) return out.items;
    const typed: S = words[words.len - 1][1..];
    const files: []const S = &.{":files"};
    var cmd = commands[0];
    var given: usize = 0;
    var i: usize = 0;
    while (i < words.len - 1) : (i += 1) {
        const w: S = words[i];
        if (eq(w, "--")) return if (eq(cmd.path, "file add")) files else out.items;
        if (w.len > 1 and w[0] == '-') {
            const long = w[1] == '-';
            for (flagsOf(cmd)) |f| {
                if (f.boolean or !eq(if (long) w[2..] else w[1..], if (long) f.name else f.short)) continue;
                i += 1;
                // bash gives the = in --list=Done as a word of its own.
                if (i + 1 < words.len and eq(words[i], "=")) i += 1;
                if (i == words.len - 1) return if (eq(f.name, "remember") or eq(f.name, "output")) files else out.items;
                break;
            }
            continue;
        }
        if (cmd.path.len == 0 and eq(w, "help")) continue;
        if (!cmd.group) {
            given += 1;
            continue;
        }
        const want = if (cmd.path.len == 0) w else cat(&.{ cmd.path, " ", w });
        cmd = for (commands) |x| (if (eq(x.path, want)) break x) else return out.items;
    }
    if (typed.len > 0 and typed[0] == '-') {
        for (flagsOf(cmd)) |f| {
            const name = cat(&.{ "--", f.name });
            if (std.mem.startsWith(u8, name, typed)) try out.append(c.a, cat(&.{ name, "\t", about(cmd.help, name) }));
        }
    } else if (cmd.group) {
        for (commands) |x| {
            if (x.path.len == 0) continue;
            const name = if (cmd.path.len == 0) x.path else if (std.mem.startsWith(u8, x.path, cat(&.{ cmd.path, " " }))) x.path[cmd.path.len + 1 ..] else continue;
            if (std.mem.findScalar(u8, name, ' ') != null or !std.mem.startsWith(u8, name, typed)) continue;
            try out.append(c.a, cat(&.{ name, "\t", std.mem.sliceTo(x.help, '\n') }));
        }
    } else if (eq(cmd.path, "file add") and given == 1) return files;
    return out.items;
}
/// What the help says about a flag.
fn about(help: S, name: S) S {
    var lines = std.mem.splitScalar(u8, help, '\n');
    while (lines.next()) |l| {
        const at = std.mem.find(u8, l, name) orelse continue;
        if (at > 6 or at + name.len >= l.len or (l[at + name.len] != ' ' and l[at + name.len] != '[')) continue;
        const x = std.mem.findLast(u8, l, "   ") orelse continue;
        if (x > at) return l[x + 3 ..];
    }
    return "";
}

test "commands and flags are completed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    c.a = arena.allocator();
    const T = struct { []const [:0]const u8, S };
    for ([_]T{
        .{ &.{"+boa"}, "board\tList, show, add and change boards" },
        .{ &.{ "board", "+sh" }, "show\tShow a board, with its lists and cards" },
        .{ &.{ "help", "card", "+wor" }, "working" },
        .{ &.{ "card", "add", "Text", "--list", "Doing", "+--fi" }, "--first" },
        .{ &.{ "board", "show", "--list", "=", "x", "+--wi" }, "--with" },
        .{ &.{ "file", "add", "HT-1", "+" }, ":files" },
        .{ &.{ "watch", "--remember", "+x" }, ":files" },
        .{ &.{ "completion", "+z" }, "zsh\tPrint the script for zsh" },
    }) |t| {
        const got = try choices(t[0]);
        try std.testing.expectEqual(@as(usize, 1), got.len);
        const full = std.mem.findScalar(u8, t[1], '\t') != null;
        try std.testing.expectEqualStrings(t[1], if (full) got[0] else std.mem.sliceTo(got[0], '\t'));
    }
    for ([_][]const [:0]const u8{ &.{}, &.{""}, &.{ "nothing", "+" }, &.{ "card", "add", "--list", "+" }, &.{ "card", "show", "+x" }, &.{ "board", "=" } }) |words| _ = try choices(words);
    try std.testing.expectEqual(@as(usize, 0), (try choices(&.{ "card", "add", "--list", "+" })).len);
    // Each flag has a description in the help.
    for (commands) |cmd| for (flagsOf(cmd)) |f| {
        if (about(cmd.help, cat(&.{ "--", f.name })).len == 0) {
            std.debug.print("{s} --{s}\n", .{ cmd.path, f.name });
            return error.NoDescription;
        }
    };
}
