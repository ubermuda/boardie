// Connections that stop halfway: they ask for something large and don't take it, or never finish
// asking. Everybody else has to get an answer meanwhile.
import { randomBytes } from 'node:crypto'
import net from 'node:net'
import { forget, megabyte, most, quiet, sleep, title, upload } from '../lib.mjs'

export const about = 'Stalled connections: do others still get an answer'

export async function run(s, { boards, full }, { short }) {
  const n = short ? 200 : 800, out = {}, head = `Host: localhost:${s.port}\r\nAuthorization: Bearer ${s.key}\r\n`
  const added = await upload(s, boards[50].cards[0], randomBytes(24 * megabyte))
  if (added.status >= 300) throw new Error(`adding a file: ${added.status} ${added.text}`)
  const measure = async (name, text) => {
    forget(s)
    const all = new Set()
    for (let i = 0; i < n; i++) {
      const c = net.connect(s.port, '127.0.0.1')
      c.on('error', () => {})
      c.pause()
      c.write(text)
      all.add(c)
      if (i % 50 === 49) await sleep(10)
    }
    await quiet(s) // this is about waiting for them, and not about the work of asking
    let slowest = 0
    const failed = (e) => { throw new Error(`${name}: somebody else got ${e.message}`) }
    for (let i = 0; i < 40; i++) {
      const t = performance.now()
      const r = i % 2 ? await s.send('GET', '/api/v1/cards/' + full, undefined, { raw: true, timeout: 10_000 }).catch(failed) : await s.send('PATCH', '/api/v1/cards/' + boards[1000].cards[i], { title: title() }, { timeout: 10_000 }).catch(failed)
      if (r.status >= 300) throw new Error(`${name}: somebody else got ${r.status}`)
      slowest = Math.max(slowest, performance.now() - t)
    }
    out[`${name}: others wait at most`] = { ms: slowest, limit: 500, rough: true }
    out[`${name}: most memory`] = { mb: most(s), limit: 400 }
    for (const c of all) c.destroy()
    await sleep(500)
  }
  await measure(`${n} who don't take a file`, `GET /api/v1/attachments/${added.json.id}/file HTTP/1.1\r\n${head}\r\n`)
  await measure(`${n} who don't take a large board`, `GET /api/v1/boards/${boards[1000].id} HTTP/1.1\r\n${head}\r\n`)
  await measure(`${n} who follow and don't listen`, `GET /api/v1/events HTTP/1.1\r\n${head}\r\n`)
  await measure(`${n} who send half a request`, `PATCH /api/v1/cards/${full} HTTP/1.1\r\n${head}Content-Type: application/json\r\nContent-Length: 1000\r\n\r\n{"title":"`)
  return out
}
