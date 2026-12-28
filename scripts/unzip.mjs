// Reads what a download of somebody's data has, to compare two servers.
import { createHash } from 'node:crypto'
import { crc32, inflateRawSync } from 'node:zlib'

/** The name, the way it is packed, and the text of each file in a zip, as its list at the end has them. */
export function unzip(b) {
  const end = b.lastIndexOf('PK\x05\x06'), all = []
  for (let i = 0, at = b.readUInt32LE(end + 16); i < b.readUInt16LE(end + 10); i++) {
    const [how, sum, packed, size, name, extra, note, from] = [b.readUInt16LE(at + 10), b.readUInt32LE(at + 16), b.readUInt32LE(at + 20), b.readUInt32LE(at + 24), b.readUInt16LE(at + 28), b.readUInt16LE(at + 30), b.readUInt16LE(at + 32), b.readUInt32LE(at + 42)]
    const start = from + 30 + b.readUInt16LE(from + 26) + b.readUInt16LE(from + 28), part = b.subarray(start, start + packed), text = how ? inflateRawSync(part) : part
    if (text.length !== size || crc32(text) !== sum) throw new Error('a file in a zip is damaged')
    const called = b.toString('utf8', at + 46, at + 46 + name)
    // Each server makes pictures smaller in its own way.
    // They also differ in which characters they escape in JSON.
    all.push([called, how, called.endsWith('.json') ? JSON.stringify(JSON.parse(text)) : /\.(md|txt)$/.test(called) ? text.toString().replace(/\d{4}-\d\d-\d\d \d\d:\d\d UTC/g, 'THEN') : called === 'picture.jpg' ? 'a picture' : createHash('sha256').update(text).digest('hex')])
    at += 46 + name + extra + note
  }
  return all
}
