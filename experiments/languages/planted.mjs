// A fuzz test that never finds anything can be a good sign, or a bad test. This puts one mistake at a time in
// a copy of the Zig server's code, and checks that its fuzz test finds it.
//   node planted.mjs [part of a name]
import { spawn } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { availableParallelism, tmpdir } from 'node:os'
import { join } from 'node:path'

const here = join(import.meta.dirname, 'zig')
/** The module, the fuzz test that has to find it, the file, what is there, and the mistake. */
const mistakes = [
  ['text', 'fuzz text', 'text.zig', '    if (n > s.len) return 0;\n', ''],
  ['text', 'fuzz text', 'text.zig', 'if (seen == n) return i;', 'if (seen == n) return i + 1;'],
  ['address', 'fuzz links', 'url.zig', 'if (i + 2 >= s.len) return error.BadAddress;', 'if (i + 2 > s.len) return error.BadAddress;'],
  ['address', 'fuzz links', 'url.zig', '            if (path.len > 0 and path[0] != ', '            if (path[0] != '],
  ['address', 'fuzz addresses', 'network.zig', 'std.mem.findScalar(u8, host, \']\') orelse host.len', 'std.mem.findScalar(u8, host, \']\') orelse host.len + 1'],
  // Adding to a size before looking at it.
  ['body', 'fuzz what comes with a request', 'body.zig', ['digits.len > 15', 'b.left = try size(try line(in));'], ['digits.len > 16', 'b.left = try size(try line(in)) + 2 - 2;']],
  ['body', 'fuzz what comes with an answer', 'body.zig', '            if (b.left > b.most) {\n                b.too_large = true;\n                return error.ReadFailed;\n            }\n', ''],
  ['request', 'fuzz headers', 'head.zig', 'if (x.len > name.len and x[name.len]', 'if (x[name.len]'],
  ['request', 'fuzz queries', 'query.zig', 'pair[@min(eq + 1, pair.len)..]', 'pair[eq + 1 ..]'],
  ['request', 'fuzz the end of a request', 'scan.zig', 's.at = got.len -| 3;', 's.at = got.len;'],
  ['request', 'fuzz the end of a request', 'scan.zig', 'if (std.mem.findPos(u8, got, line, "\\r\\n\\r\\n") != null) return .ready;', 'if (got.len > line) return .ready;'],
  ['request', 'fuzz forms', 'form.zig', 'at orelse (b.len + 1) -| mark.len;', 'at orelse b.len;'],
  ['request', 'fuzz broken forms', 'form.zig', ' and to + 1 < header.len and ', ' and '],
  ['pictures', 'fuzz PNG', 'pictures.zig', 'if (at > b.len - 2) return null;', 'if (at > b.len) return null;'],
  ['pictures', 'fuzz PNG', 'pictures.zig', '                if (x.data.len > 256) return error.BadImage;\n', ''],
  ['pictures', 'fuzz GIF', 'pictures.zig', 'if (@as(usize, i) * 3 >= list.len)', 'if (@as(usize, i) * 3 > list.len)'],
  ['pictures', 'fuzz GIF', 'pictures.zig', '                if (x > clear) return error.BadImage;\n', ''],
  ['pictures', 'fuzz damaged pictures', 'pictures.zig', 'while (i + 9 <= b.len)', 'while (i + 4 <= b.len)'],
  ['passes', 'fuzz sessions', 'gob.zig', '        if (n > x.rest.len) return error.NotGob;\n', ''],
  ['passes', 'fuzz descriptions', 'description.zig', 'if (l.len == 0 or l[0]', 'if (l[0]'],
  ['passes', 'fuzz where a browser may go', 'url.zig', '        for (unsafe_schemes) |s| if (u.is(s)) return false;\n', '        _ = unsafe_schemes;\n'],
  ['passes', 'fuzz how long to keep', 'lasts.zig', 'part[@min(eq + 1, part.len)..]', 'part[eq + 1 ..]'],
  ['passes', 'fuzz tokens', 'token.zig', 'signature) catch continue;', 'signature) catch {};'],
  ['passes', 'fuzz keys', 'token.zig', '    if (n.len > 0 and n[0] == 1) return error.WrongKey;\n', ''],
  ['outside', 'fuzz answers', 'fetch.zig', 'if (e == error.WriteFailed) error.TooLarge else e;', 'if (e == error.WriteFailed) unreachable else e;'],
  ['outside', 'fuzz titles in answers', 'titles.zig', 'else => return .{ .title = "" },\n        }', 'else => unreachable,\n        }'],
  ['outside', 'fuzz pages', 'page.zig', 'if (s.len > 2 and s[1] == \'#\')', 'if (s.len > 1 and s[1] == \'#\')'],
  ['outside', 'fuzz pages', 'page.zig', 'if (x <= 0x10ffff) x = x * base + d;', 'x = x * base + d;'],
  ['outside', 'fuzz lists of S3', 's3.zig', '+ x.len - @intFromPtr(rest.ptr) ..]', '+ x.len + 12 - @intFromPtr(rest.ptr) ..]'],
  ['outside', 'fuzz mail servers', 'smtp.zig', '            if (line.len < 4) return error.WrongAnswer;\n', ''],
  ['outside', 'fuzz the other process', 'apart.zig', '        if (n > max_piece) return error.NoUsefulAnswer;\n', ''],
]

const look = async ([module, test, file, was, now]) => {
  const to = mkdtempSync(join(tmpdir(), 'planted-'))
  try {
    cpSync(join(here, 'build.zig'), join(to, 'build.zig'))
    cpSync(join(here, 'src'), join(to, 'src'), { recursive: true })
    const path = join(to, 'src', module, file)
    let text = readFileSync(path, 'utf8')
    ;[was].flat().forEach((x, i) => {
      if (text.split(x).length !== 2) throw new Error(`${file} doesn't have this once: ${x}`)
      text = text.replace(x, () => [now].flat()[i])
    })
    writeFileSync(path, text)
    const start = Date.now()
    const zig = spawn('zig', ['build', `test-${module}`, `-Donly=${test}`, `-Dlibraries=${join(here, '../out/libraries')}`, '--fuzz=1M'], { cwd: to })
    let said = ''
    for (const s of [zig.stdout, zig.stderr]) s.on('data', (x) => (said += x))
    await new Promise((ok) => zig.on('close', ok))
    if (said.includes('compilation errors')) throw new Error(said)
    const why = /panic: (.*)|failed with (.*)/.exec(said)
    return why && `${Math.round((Date.now() - start) / 1000)} s, ${why[1] ?? why[2]}`
  } finally {
    rmSync(to, { recursive: true, force: true })
  }
}

const todo = mistakes.filter((x) => x.slice(0, 3).some((s) => s.includes(process.argv[2] ?? '')))
let missed = 0
await Promise.all(Array.from({ length: Math.max(1, Math.floor(availableParallelism() * 0.75)) }, async () => {
  for (let x; (x = todo.shift());) {
    const found = await look(x)
    if (!found) missed++
    console.log(found ? 'found ' : 'MISSED', x[1], 'in', x[2], found ? `(${found})` : `: ${x[4]}`)
  }
}))
console.log(missed ? `${missed} missed` : 'all found')
process.exit(missed ? 1 : 0)
