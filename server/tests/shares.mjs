// One person with an agent asks for as much as they can, and somebody else has to get through.
//   node shares.mjs zig [seconds for each]
// DATABASE is the address of a PostgreSQL database with a copy of seed/boardie.db, to use that instead.
import { readFileSync } from 'node:fs'
import net from 'node:net'
import { setTimeout as sleep } from 'node:timers/promises'
import { known, start } from './lib.mjs'

const name = process.argv[2], seconds = Number(process.argv[3] ?? 4), k = known()
const s = await start(name, 8471, { env: { BOARDIE_REQUESTS_PER_MINUTE: '100000000', ...(process.env.DATABASE && { BOARDIE_DATABASE_URL: process.env.DATABASE }) } })
s.key = k.key
let wrong = 0
const problem = (...x) => { wrong++; console.log('WRONG', ...x) }
const memory = () => Math.round(Number(/VmRSS:\s+(\d+)/.exec(readFileSync(`/proc/${s.pid}/status`, 'utf8'))[1]) / 1024)
const as = async (path, body, was) => {
  const r = await s.send('POST', '/api/v1' + path, body, { headers: { Authorization: '', ...(was && { Cookie: was }) } })
  return { ...r, cookie: r.headers['set-cookie']?.map((x) => x.split(';')[0]).join('; ') }
}
const sam = await as('/session', { email: 'sam@example.com', password: 'correct horse battery' })
const invite = await as('/invites', { name: 'Kim ' + Date.now() }, sam.cookie)
const kim = await as(`/invites/${invite.json.url.split('/').pop()}/join`, { name: 'Kim ' + Date.now(), color: 'green', email: `kim${Date.now()}@example.com`, password: 'another good password' })
const made = await as('/boards', { name: 'Kim’s' }, kim.cookie)
if (!made.json?.id) problem('nobody else could join', kim.status, made.status, made.text)
const board = async (id, headers) => (await s.send('GET', '/api/v1/boards/' + id, undefined, { headers })).json
const theirs = await board(made.json.id, { Authorization: '', Cookie: kim.cookie })

const url = `http://127.0.0.1:${s.port}`
const ask = async (path, headers, options = {}) => {
  const began = Date.now()
  const r = await fetch(url + path, { ...options, headers: { ...headers, ...options.headers }, signal: AbortSignal.timeout(40_000) }).catch(() => null)
  const text = await r?.text().catch(() => '')
  return { status: r?.status, text, took: Date.now() - began }
}
const agent = { Authorization: 'Bearer ' + k.key }, person = { Cookie: sam.cookie }, other = { Cookie: kim.cookie }
const tool = (name, input) => ['/mcp', { method: 'POST', body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: input } }), headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' } }]
const large = '/api/v1/boards/' + (k.boards[5000] ?? k.boards[1000]).id

// Nearly as much text as can be read at once, of the kind that takes the most room in an answer.
const full = await board((await s.send('POST', '/api/v1/boards', { name: 'Full', lists: ['A'] })).json.id)
for (let i = 0; i < 25; i++) {
  const r = await s.send('POST', `/api/v1/lists/${full.lists[0].id}/cards`, { title: 'Card ' + i, description: '"\t\\'.repeat(66_000) })
  if (r.status !== 200 && r.status !== 201) problem('a card with much text', r.status, r.text)
}
const everything = tool('get_board', { boardId: full.board.id, descriptions: true })
const one = await ask(everything[0], agent, everything[1])
if (one.status !== 200 || one.text.length < 10e6) problem('a very large answer on its own', one.status, one.text.length, one.text.slice(0, 200))
console.log(`a very large answer on its own: ${Math.round(one.text.length / 1e6)} MB in ${one.took} ms, ${memory()} MB`)

/** What somebody else sees while this goes on. */
const during = async (about, n, headers, path, options) => {
  let over = false
  const counts = {}
  const all = Array.from({ length: n }, async () => {
    while (!over) {
      const { status } = await ask(path, headers, options)
      counts[status] = (counts[status] ?? 0) + 1
      if (status !== 200) await sleep(50)
    }
  })
  await sleep(500)
  await see(about, counts)
  over = true
  await Promise.all(all)
}
const see = async (about, counts) => {
  const took = [], end = Date.now() + seconds * 1000
  let failed = 0
  while (Date.now() < end) for (const [path, options] of [['/api/v1/boards'], ['/api/v1/boards/' + theirs.board.id], ['/api/v1/cards?text=a'], [`/api/v1/lists/${theirs.lists[0].id}/cards`, { method: 'POST', body: '{"title":"A"}', headers: { 'Content-Type': 'application/json' } }]]) {
    const r = await ask(path, other, options)
    if (r.status !== 200 && r.status !== 201) failed++
    took.push(r.took)
    await sleep(5)
  }
  took.sort((a, b) => a - b)
  console.log(`${about}: somebody else waits ${took[took.length >> 1]} ms, ${took.at(-1)} at most. ${memory()} MB`, JSON.stringify(counts))
  if (failed) problem(`${about}: ${failed} of ${took.length} requests of somebody else failed`)
}
/** Many connections that ask for something and never read it. */
const unread = async (about, n, path, headers, most) => {
  const all = []
  const answers = {}
  for (let i = 0; i < n; i++) {
    const c = net.connect(s.port, '127.0.0.1')
    c.on('error', () => {})
    c.once('data', (d) => { const x = d.toString('latin1').slice(9, 12); answers[x] = (answers[x] ?? 0) + 1; c.pause() })
    c.write(`GET ${path} HTTP/1.1\r\nHost: localhost:${s.port}\r\n${Object.entries(headers).map((h) => h.join(': ')).join('\r\n')}\r\n\r\n`)
    all.push(c)
    if (i % 100 === 99) await sleep(20)
  }
  await sleep(1000)
  await see(about, answers)
  if (most && answers[200] > most) problem(`${about}: ${answers[200]} were answered, and ${most} is the most it should be`)
  for (const c of all) c.destroy()
}

await during('nothing else', 0)
await during('40 searches at once', 40, person, '/api/v1/cards?text=a')
await during('40 searches by an agent', 40, agent, ...tool('find_cards', { text: 'a' }))
await during('100 large boards at once', 100, person, large)
await during('100 very large answers for an agent', 100, agent, ...everything)
await during('200 changes at once', 200, person, `/api/v1/cards/${k.boards[50].cards[0]}`, { method: 'PATCH', body: JSON.stringify({ description: 'a'.repeat(50_000) }), headers: { 'Content-Type': 'application/json' } })
await unread('300 large boards that nobody reads', 300, large, person)
await unread('1000 live updates', 1000, '/api/v1/events', person, 200)
await unread('1000 live updates of an agent', 1000, '/api/v1/events', agent, 200)
await s.stop()
console.log(wrong ? wrong + ' went wrong' : 'nothing went wrong')
process.exit(wrong ? 1 : 0)
