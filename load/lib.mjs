// What the load tests share: a filled install, requests, live updates, and what Linux says
// about the server.
import { cpSync, readFileSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { gunzipSync } from 'node:zlib'
import { start } from '../scripts/servers.mjs'

export { sleep }
export const account = { email: 'sam@example.com', password: 'correct horse battery' }
export const megabyte = 1 << 20

/** Starts a server, on a copy of `from` when there is one, with what a test needs to talk to it. */
export async function open(server, { from, data, ...options } = {}) {
  if (from) cpSync(from, data, { recursive: true })
  const s = await start({ server, data, ...options })
  s.agent = new http.Agent({ keepAlive: true, maxSockets: 512 })
  s.key = ''
  s.send = (...a) => send(s, ...a)
  /** Like send, for what has to work. */
  s.must = async (method, path, ...rest) => {
    const r = await send(s, method, path, ...rest)
    if (r.status >= 300) throw new Error(`${method} ${path}: ${r.status} ${r.text?.slice(0, 300)}`)
    return r.json
  }
  s.mcp = (name, args, o) => s.send('POST', '/mcp', { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }, { ...o, headers: { Accept: 'application/json, text/event-stream', ...o?.headers } })
  const { stop } = s
  s.stop = () => { s.agent.destroy(); return stop() }
  return s
}

/** One request. `raw` leaves the answer as it came, so that reading it costs little here. */
export function send(s, method, path, body, { headers = {}, raw = false, key = s.key, timeout = 60_000 } = {}) {
  return new Promise((ok, fail) => {
    const json = body !== undefined && !Buffer.isBuffer(body)
    const b = json ? JSON.stringify(body) : body
    const r = http.request({
      host: '127.0.0.1', port: s.port, method, path, agent: s.agent, timeout,
      headers: { Host: `localhost:${s.port}`, 'Accept-Encoding': 'gzip', ...(key && { Authorization: 'Bearer ' + key }), ...(b !== undefined && { 'Content-Length': Buffer.byteLength(b) }), ...(json && { 'Content-Type': 'application/json' }), ...headers },
    }, (res) => {
      const parts = []
      let size = 0
      res.on('data', (d) => { size += d.length; if (!raw) parts.push(d) })
      res.on('error', fail)
      res.on('end', () => {
        const a = { status: res.statusCode, headers: res.headers, size }
        if (!raw) {
          const bytes = Buffer.concat(parts)
          a.text = (res.headers['content-encoding'] === 'gzip' ? gunzipSync(bytes) : bytes).toString()
          try { a.json = JSON.parse(a.text) } catch {}
        }
        ok(a)
      })
    })
    r.on('timeout', () => r.destroy(new Error('no answer')))
    r.on('error', fail)
    r.end(b)
  })
}

/** Follows the live updates like an open page does. Calls `on` with each piece of text that comes in. */
export function follow(s, { board, key = s.key, after, on, open: opened }) {
  const query = new URLSearchParams({ ...(board && { board }), ...(after !== undefined && { after }) })
  const r = http.request({ host: '127.0.0.1', port: s.port, path: '/api/v1/events?' + query, agent: false, headers: { Host: `localhost:${s.port}`, Accept: 'text/event-stream', Authorization: 'Bearer ' + key } }, (res) => {
    let first = true
    res.setEncoding('utf8')
    res.on('data', (d) => { if (first) { first = false; opened?.(res.statusCode) } on?.(d) })
    res.on('error', () => {})
  })
  r.on('error', () => {})
  r.end()
  return () => r.destroy()
}

/** Follows with many at once, and comes back when all of them are connected. */
export async function followers(s, n, options = () => ({})) {
  let connected = 0, refused = 0
  const stops = []
  for (let i = 0; i < n; i++) {
    const o = options(i)
    stops.push(follow(s, { ...o, open: (status) => { status === 200 ? connected++ : refused++ } }))
    if (i % 50 === 49) await sleep(10)
  }
  for (let i = 0; connected + refused < n && i < 600; i++) await sleep(50)
  if (connected < n) throw new Error(`only ${connected} of ${n} could follow`)
  return () => stops.forEach((stop) => stop())
}

const status = (s, name) => +readFileSync(`/proc/${s.pid}/status`, 'utf8').match(new RegExp(name + ':\\s+(\\d+)'))[1] / 1024
/** Memory in MB that only the server has, without the files it reads. */
export const memory = (s) => status(s, 'RssAnon')
/** The most memory that it had since `forget`, files included. */
export const most = (s) => status(s, 'VmHWM')
export const forget = (s) => writeFileSync(`/proc/${s.pid}/clear_refs`, '5')

const processor = (s) => { const f = readFileSync(`/proc/${s.pid}/stat`, 'utf8').split(') ')[1].split(' '); return (+f[11] + +f[12]) * 10 } // ms
/** Waits until the server has done its work, for 30 seconds at most. */
export async function quiet(s) {
  for (let i = 0, last = processor(s); i < 60; i++) {
    await sleep(500)
    const now = processor(s)
    if (now - last < 50) return
    last = now
  }
}

export const at = (all, part) => all.toSorted((a, b) => a - b)[Math.min(all.length - 1, Math.floor(all.length * part))]
export const median = (all) => at(all, 0.5)

let edits = Date.now() % 1e9
/** A title that wasn't there before. With the same title nothing is saved, and it looks fast. */
export const title = () => `A change by somebody, number ${++edits}`

/** Runs `task` with many at once, and counts the answers. */
export async function many(n, task) {
  const answers = {}
  await Promise.all(Array.from({ length: n }, async (_, i) => {
    let a
    try { a = await task(i) } catch (e) { a = e.code ?? e.message }
    answers[a] = (answers[a] ?? 0) + 1
  }))
  return answers
}

export function upload(s, card, bytes, { name = 'file.bin', type = 'application/octet-stream', ...o } = {}) {
  const line = 'boardie-load-test'
  const body = Buffer.concat([Buffer.from(`--${line}\r\nContent-Disposition: form-data; name="file"; filename="${name}"\r\nContent-Type: ${type}\r\n\r\n`), bytes, Buffer.from(`\r\n--${line}--\r\n`)])
  return s.send('POST', `/api/v1/cards/${card}/attachments`, body, { ...o, headers: { 'Content-Type': 'multipart/form-data; boundary=' + line } })
}

const words = 'with a title of a normal length that sometimes needs one more line than the others do'.split(' ')

/** Makes an install with a small and a large board, and a card with a lot on it. */
export async function fill(server, options) {
  const s = await open(server, options)
  try {
    await s.must('POST', '/api/v1/setup', account)
    s.key = (await s.must('POST', '/api/v1/agents', { name: 'Robin' }, { headers: { Cookie: await signIn(s) } })).key
    const boards = {}
    for (const size of [50, 1000]) {
      const { id } = await s.must('POST', '/api/v1/boards', { name: `Board of ${size}`, lists: ['Ideas', 'Next', 'Doing', 'Review', 'Done'] })
      const lists = (await s.must('GET', '/api/v1/boards/' + id)).lists.map((l) => l.id), cards = []
      for (let i = 0; i < size; i++) cards.push((await s.must('POST', `/api/v1/lists/${lists[i % 5]}/cards`, { title: `Card ${i} ${words.slice(0, 4 + (i * 7) % 11).join(' ')}`, description: i % 3 ? 'What has to happen before this card is finished.' : '' })).id)
      boards[size] = { id, lists, cards }
    }
    const full = boards[1000].cards[7]
    await s.must('PATCH', '/api/v1/cards/' + full, { description: '## What to do\n\n' + 'Some **text** with a [link](https://example.com) in it.\n'.repeat(40) })
    const steps = await s.must('POST', `/api/v1/cards/${full}/checklists`, { name: 'Steps' })
    for (let i = 0; i < 20; i++) await s.must('POST', `/api/v1/checklists/${steps.id}/items`, { text: `Step ${i}` })
    for (let i = 0; i < 20; i++) await s.must('POST', `/api/v1/cards/${full}/comments`, { text: `A comment of a normal length, number ${i}. It says what happened, and what is next.` })
    return { key: s.key, boards, full }
  } finally {
    await s.stop()
  }
}

/** Signs in with the password, and gives the cookie. */
export async function signIn(s) {
  const r = await s.send('POST', '/api/v1/session', account, { key: '' })
  if (r.status >= 300) throw new Error(`signing in: ${r.status} ${r.text}`)
  return r.headers['set-cookie'].map((c) => c.split(';')[0]).join('; ')
}
