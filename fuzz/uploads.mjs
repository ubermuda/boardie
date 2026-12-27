// Attaches files of every kind: damaged pictures, damaged forms, and odd names.
import { crc32, deflateSync } from 'node:zlib'
import { damage, text } from './random.mjs'
import { Wrong } from './lib.mjs'
import { pictures } from './pictures.mjs'
import { World } from './world.mjs'

const shown = ['image/png', 'image/jpeg', 'image/gif', 'image/webp']

/** A PNG that says it has any size, with little in it. */
function png(r) {
  const piece = (name, data) => {
    const b = Buffer.concat([Buffer.from(name), data]), n = Buffer.alloc(4), c = Buffer.alloc(4)
    n.writeUInt32BE(data.length); c.writeUInt32BE(crc32(b))
    return Buffer.concat([n, b, c])
  }
  const size = () => r.pick([0, 1, 2, 480, 481, 5000, 65_535, 65_536, 2 ** 31 - 1, 2 ** 31, 2 ** 32 - 1])
  const head = Buffer.alloc(13)
  head.writeUInt32BE(size(), 0); head.writeUInt32BE(size(), 4)
  head.set([r.pick([1, 2, 4, 8, 16, 3]), r.pick([0, 2, 3, 4, 6, 1]), 0, 0, r.pick([0, 0, 1, 2])], 8)
  const rows = deflateSync(Buffer.alloc(r.pick([0, 10, 100_000, 5_000_000])))
  return Buffer.concat([Buffer.from('\x89PNG\r\n\x1a\n', 'latin1'), piece('IHDR', head), ...(r.chance(40) ? [piece('PLTE', Buffer.alloc(r.pick([0, 3, 768, 5])))] : []), piece('IDAT', r.chance(20) ? damage(r, rows) : rows), piece('IEND', Buffer.alloc(0))])
}

const files = (r) => r.weighted([
  [3, () => { const name = r.pick(Object.keys(pictures)); return { bytes: pictures[name], whole: name } }],
  [8, () => ({ bytes: damage(r, r.pick(Object.values(pictures))) })],
  [3, () => ({ bytes: png(r) })],
  [2, () => ({ bytes: Buffer.from(r.pick(['<html><script>alert(1)</script>', '<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>', '%PDF-1.7', '\ufeff<!doctype html>', 'GIF89a', '\x00\x00\x01\x00', 'RIFF\x10\x00\x00\x00WEBPVP8 ', '', 'a'.repeat(511), text(r)])) })],
  [1, () => ({ bytes: Buffer.concat([r.pick(Object.values(pictures)), Buffer.from('<script>alert(1)</script>')]) })],
])()

export async function round(r, servers) {
  const w = await new World(r, servers).begin()
  // Each server reads a damaged form in its own way, so those go on a board that isn't compared.
  const other = await new World(r, servers).begin()
  for (let i = 0; i < 12; i++) {
    const { bytes, whole } = files(r), id = r.id()
    const name = Buffer.from(r.pick([text(r), 'photo.jpg', '../../etc/passwd', 'C:\\x\\y.png', 'a"b.png', "a';b.html", '%0d%0aX-Bad: 1', '.', '..', '/', 'é.png', 'x'.repeat(300) + '.png', 'a.' + 'b'.repeat(300)]))
    const edge = r.pick(['x', '----WebKitFormBoundary7MA4YWxkTrZu0gW'])
    // A form can't carry control characters in a name, and Go takes a \ at the end for part of the quote after it.
    const quoted = Buffer.from(name.toString().replace(/[\x00-\x09\x0b\x0c\x0e-\x1f\x7f]|\\+$/g, '').replace(/["\r\n]/g, (c) => ({ '"': '%22', '\r': '%0D', '\n': '%0A' })[c]) || 'x')
    let form = Buffer.concat([Buffer.from(`--${edge}\r\nContent-Disposition: form-data; name="id"\r\n\r\n${id}\r\n--${edge}\r\nContent-Disposition: form-data; name="file"; filename="`), quoted, Buffer.from('"\r\nContent-Type: text/html\r\n\r\n'), bytes, Buffer.from(`\r\n--${edge}--\r\n`)])
    const broken = r.chance(25)
    if (broken) form = r.pick([
      () => damage(r, form), () => form.subarray(0, r.int(form.length)), () => Buffer.concat([form, form]),
      () => Buffer.from(form.toString('latin1').replaceAll('\r\n', '\n'), 'latin1'),
      () => Buffer.from(form.toString('latin1').replace('filename=', r.pick(["filename*=utf-8''%ff%00", 'FileName=', 'filename="a"; filename=', 'x='])), 'latin1'),
    ])()
    const a = await servers.ask(broken ? 'attach a damaged form' : 'attach a file', {
      method: 'POST', path: `/api/v1/cards/${(broken ? other : w).ids.card[0]}/attachments`, body: form, same: !broken && whole !== undefined && whole !== 'moving.webp', who: r.pick(['agent', 'person']),
      headers: { 'Content-Type': `multipart/form-data; boundary=${edge}` },
    })
    if (a.status >= 300) {
      if (!broken) throw new Wrong(`a file is refused with ${a.status}: ${a.text}`)
      continue
    }
    // The library in the Go server doesn't read moving WebP pictures.
    if (whole && !broken && whole !== 'moving.webp' && !a.json.hasPreview) throw new Wrong(`the good picture ${whole} gets no preview`)
    if (!a.json.name || /[\x00-\x1f\x7f/\\]/.test(a.json.name) || [...a.json.name].length > 200) throw new Wrong(`this isn’t a good name for a file: ${JSON.stringify(a.json.name)}`)
    if (broken) { if (servers.all.length === 1) await look(a.json); continue }
    if (a.json.size !== bytes.length) throw new Wrong(`a file of ${bytes.length} bytes has ${a.json.size}`)
    await look(a.json, bytes)
  }
  await w.end()
  await other.end(false)

  /** Downloads a file and its preview, which may never run anything. */
  async function look(file, bytes) {
    const at = `/api/v1/attachments/${file.id}/`
    const a = await servers.ask('download a file', { path: at + 'file', same: bytes !== undefined })
    if (a.status !== 200 || bytes && !a.bytes.equals(bytes)) throw new Wrong(`a file comes back changed: ${a.status}, ${a.bytes.length} bytes instead of ${bytes?.length}`)
    safe(a)
    const range = r.pick(['bytes=0-0', 'bytes=-1', 'bytes=1-', 'bytes=5-2', 'bytes=0-99999999999999999999', 'bytes=0-1,3-4', 'bytes=', 'x', 'bytes=-0'])
    const some = await servers.ask('download a part', { path: at + 'file', headers: { Range: range }, same: false })
    if (some.status === 206 && bytes && !some.headers['content-type'].startsWith('multipart') && bytes.indexOf(some.bytes) < 0) throw new Wrong(`${range} answers with something that isn’t in the file`)
    const p = await servers.ask('get a preview', { path: at + 'preview', same: false })
    if (file.hasPreview !== (p.status === 200)) throw new Wrong(`hasPreview is ${file.hasPreview}, and the preview answers ${p.status}`)
    if (p.status === 200) {
      safe(p)
      if (p.bytes.readUInt16BE() !== 0xffd8) throw new Wrong('a preview isn’t a JPEG')
    }
  }

  function safe(a) {
    const type = a.headers['content-type'], how = a.headers['content-disposition'] ?? ''
    if (a.headers['x-bad']) throw new Wrong('the name of a file adds a header')
    if (type !== 'application/octet-stream' && !shown.includes(type)) throw new Wrong(`a file is sent as ${type}`)
    if (!/^(inline|attachment)(;|$)/.test(how) || how.startsWith('inline') && !shown.includes(type)) throw new Wrong(`a file sent as ${type} opens as ${how}`)
    if (!a.headers['content-security-policy']?.includes('sandbox') || a.headers['x-content-type-options'] !== 'nosniff') throw new Wrong('a file is sent without what keeps it from running')
  }
}
