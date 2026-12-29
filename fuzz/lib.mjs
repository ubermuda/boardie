// Sends the same requests to one server or two, checks every answer, and compares them.
import { unzip } from '../scripts/unzip.mjs'
import http from 'node:http'
import net from 'node:net'
import { setTimeout as sleep } from 'node:timers/promises'
import { gunzipSync } from 'node:zlib'
import { check as fitsSchema } from './schema.mjs'

/** Something that shouldn't happen. The round ends, and the next one goes on. */
export class Wrong extends Error {}
/** The other server takes something it shouldn't. Shown, but not counted as wrong. */
export class Looser extends Wrong {}

const slowest = 5000 // milliseconds
const token = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z|\bkb_[\w-]{40}|\bapp_[\w-]{20,}|(?<=\/join\/)[\w-]{10,}|(?<=\/approve\?request=)\w+/g
const agent = new http.Agent({ keepAlive: true, maxSockets: 64 })

/** One request, exactly as given. */
export function send(server, { method = 'GET', path, body, headers = {} }) {
  return new Promise((ok, fail) => {
    const bytes = body === undefined ? undefined : Buffer.isBuffer(body) ? body : Buffer.from(body)
    const r = http.request({ host: '127.0.0.1', port: server.port, method, path, agent, headers: { Host: `localhost:${server.port}`, ...(bytes && { 'Content-Length': bytes.length }), ...headers } }, (res) => {
      const parts = []
      res.on('data', (d) => parts.push(d)).on('error', fail).on('end', () => {
        const all = Buffer.concat(parts)
        ok({ status: res.statusCode, headers: res.headers, bytes: res.headers['content-encoding'] === 'gzip' ? gunzipSync(all) : all })
      })
    })
    r.setTimeout(slowest * 4, () => r.destroy(new Error('no answer')))
    r.on('error', fail).end(bytes)
  })
}

/** Sends bytes over a connection of its own, and returns what comes back. */
export const raw = (server, bytes, quiet = 150) => new Promise((ok) => {
  const c = net.connect(server.port, '127.0.0.1'), got = []
  const done = () => { c.destroy(); ok(Buffer.concat(got).toString('latin1')) }
  c.setTimeout(quiet, done)
  c.on('data', (d) => got.push(d)).on('error', done).on('close', done)
  c.write(bytes)
})

const sorted = (v) => Array.isArray(v) ? v.map(sorted) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted(v[k])])) : v
const strict = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
const compared = ['content-type', 'content-disposition', 'cache-control', 'content-security-policy', 'x-content-type-options', 'content-range', 'allow']

/** The servers of a run, which all get the same requests. The first one's answers lead. */
export class Servers {
  constructor(all, api) {
    this.all = all
    this.api = api
    this.first = all[0]
    this.sent = 0
    this.worked = new Map() // how often each kind of request was asked, and worked
    this.begin()
  }

  /** Before each round. */
  begin() { this.trace = [] }

  /** Sends a request as `who`: agent, person, or nobody. */
  async ask(what, { method = 'GET', path, body, who = 'agent', headers = {}, kind, same = true, answer }) {
    const json = body !== undefined && !Buffer.isBuffer(body) && typeof body !== 'string'
    if (json) body = JSON.stringify(body)
    this.trace.push(`${who}: ${method} ${path} ${body === undefined ? '' : Buffer.isBuffer(body) ? 'base64:' + body.toString('base64') : body}`)
    this.sent++
    const answers = await Promise.all(this.all.map(async (s) => {
      const theirs = (t) => !s.names.size || t === undefined ? t
        : Buffer.isBuffer(t) ? Buffer.from(theirs(t.toString('latin1')), 'latin1') // damaged JSON can still name a list
        : t.replace(token, (x) => s.names.get(x) ?? x)
      const began = performance.now()
      const as = who === 'agent' ? { Authorization: `Bearer ${s.key}` } : who === 'person' ? { Cookie: s.cookie } : {}
      const r = await send(s, { method, path: theirs(path), body: theirs(body), headers: { ...(typeof body === 'string' && { 'Content-Type': 'application/json' }), ...as, ...headers } })
        .catch(async (e) => {
          await Promise.race([s.ended, sleep(500)])
          throw new Wrong(`${s.server} ended the connection: ${e.message}${s.exited ? `, and is gone (${s.exited.signal ?? s.exited.code})` : ''}`)
        })
      const took = performance.now() - began
      if (r.status >= 500) throw new Wrong(`${s.server} answers ${r.status}: ${r.bytes.toString().slice(0, 300)}`)
      if (took > slowest) throw new Wrong(`${s.server} takes ${Math.round(took)} ms`)
      this.look(s, r, path)
      return r
    }))
    const [a, ...others] = this.answers = answers
    const w = this.worked.get(kind ?? what) ?? [0, 0]
    w[0]++
    if (a.status < 400) w[1]++
    this.worked.set(kind ?? what, w)
    if (a.json !== undefined && answer && a.status < 300) {
      const problem = fitsSchema(answer, a.json, this.api.components.schemas)
      if (problem) throw new Wrong(`the answer isn’t what the API describes: ${problem}`)
    }
    others.forEach((b, i) => { if (same) this.compare(a, b, this.all[i + 1], Buffer.isBuffer(body)) })
    return a
  }

  /** What holds for every answer. */
  look(s, r, path) {
    const type = r.headers['content-type'] ?? ''
    if (/json|text|html/.test(type)) {
      try { r.text = strict.decode(r.bytes) } catch { throw new Wrong(`${s.server} sends text that isn’t UTF-8`) }
    }
    if (/json/.test(type) && r.bytes.length) {
      try { r.json = JSON.parse(r.text) } catch { throw new Wrong(`${s.server} sends JSON that can’t be read: ${r.text.slice(0, 200)}`) }
    }
    // The library for HTTP refuses these before the API sees them, in plain text.
    if (path.startsWith('/api/v1/') && r.status >= 400 && r.text !== '400 Bad Request' && r.status !== 416) {
      if (typeof r.json?.detail !== 'string') throw new Wrong(`${s.server} answers ${r.status} without saying why: ${r.text?.slice(0, 200)}`)
      if (/sql|constraint|goroutine|panic|\.go:|error\.\w+|errno/i.test(r.json.detail.replace(/[“"].*[”"]/s, ''))) throw new Wrong(`${s.server} tells how it is built: ${r.json.detail}`)
    }
  }

  compare(a, b, other, loose) {
    const names = `${this.first.server} and ${other.server} differ`
    // When more than one thing is wrong, each server can name another.
    const refused = [a, b].every((x) => x.status >= 400 && x.status < 500)
    const signedIn = [a, b].every((x) => x.status !== 401)
    if (refused && (loose || signedIn)) return
    // Both allow the same number of requests in a while, but one can be a moment ahead.
    if (a.status === 429 || b.status === 429) return
    // Zig reads at most 64 KB from whoever isn't signed in.
    if (a.status === 401 && b.status === 413) return
    // Zig's JSON library takes a few things that the description of the API doesn't.
    if (a.json?.errors && b.status < 300) throw new Looser(`${other.server} takes what ${this.first.server} refuses: ${a.text.slice(0, 200)}`)
    if (a.status !== b.status) throw new Wrong(`${names}: ${a.status} ${a.text?.slice(0, 200) ?? ''}\n  and ${b.status} ${b.text?.slice(0, 200) ?? ''}`)
    for (const h of compared) if (a.headers[h] !== b.headers[h]) throw new Wrong(`${names} in ${h}: ${a.headers[h]}\n  and ${b.headers[h]}`)
    const x = this.plain(a, this.first), y = this.plain(b, other)
    const from = x.match(token) ?? [], to = y.match(token) ?? []
    if (from.length === to.length) from.forEach((t, i) => { if (!other.names.has(t)) other.names.set(t, to[i]) })
    const mapped = x.replace(token, (t) => other.names.get(t) ?? t)
    if (mapped === y) return
    // Times are taken at different moments, and can be equal in one of them.
    const timeless = (t) => t.replace(/\d{4}-\d\d-\d\dT[\d:.]+Z/g, 'TIME')
    const p = timeless(mapped), q = timeless(y)
    if (p === q) return
    let at = 0
    while (p[at] === q[at]) at++
    throw new Wrong(`${names}: …${p.slice(Math.max(0, at - 80), at + 160)}…\n  and …${q.slice(Math.max(0, at - 80), at + 160)}…`)
  }

  /** An answer without what belongs to one server: its port, and how many events it has had. */
  plain(r, s) {
    const seq = (v) => v && typeof v === 'object' ? (Array.isArray(v) ? v.map(seq) : Object.fromEntries(Object.entries(v).map(([k, x]) => [k, k === 'seq' && typeof x === 'number' ? 0 : k === 'version' && typeof x === 'string' ? '' : k === 'keyEnding' ? '' : seq(x)]))) : v
    // Go writes what somebody sent with escapes, such as \u200b.
    if (r.status >= 400 && r.json?.detail) return r.json.detail.replace(/"(.*)"/s, '""')
    if (r.headers['content-type'] === 'application/zip') return JSON.stringify(unzip(r.bytes)).replace(/(keyEnding\\":\\")[\w-]{4}/g, '$1').replaceAll(`localhost:${s.port}`, 'HOST')
    const page = r.text === undefined ? r.bytes.toString('latin1') : r.json === undefined ? r.text : JSON.stringify(seq(sorted(r.json)))
    return page.replaceAll(`localhost:${s.port}`, 'HOST')
  }
}
