// Two servers on one PostgreSQL database: whoever follows one of them has to hear what happens on the
// other, once, in order, and only on their own boards.
//   POSTGRES=postgres://postgres@127.0.0.1:5432 node two.mjs zig [another server]
import { execFileSync } from 'node:child_process'
import { setTimeout as sleep } from 'node:timers/promises'
import { follow, start } from './lib.mjs'

const [one, two = one] = process.argv.slice(2), db = 'boardie_two', address = process.env.POSTGRES
const sql = (text) => execFileSync('psql', [`${address}/postgres?sslmode=disable`, '-qAtv', 'ON_ERROR_STOP=1'], { input: text, stdio: ['pipe', 'pipe', 'inherit'] })
sql(`DROP DATABASE IF EXISTS ${db} WITH (FORCE);\nCREATE DATABASE ${db};`)
const env = { BOARDIE_DATABASE_URL: `${address}/${db}?sslmode=disable` }
const a = await start(one, 8411, { env, empty: true }), b = await start(two, 8412, { env, empty: true })
const must = async (s, ...x) => { const r = await s.send(...x); if (r.status >= 300) throw new Error(`${x[0]} ${x[1]}: ${r.status} ${r.text}`); return r }
const until = async (what, fn) => { for (let i = 0; i < 500; i++) { if (fn()) return; await sleep(10) } throw new Error('not in 5 seconds: ' + what) }

const as = async (s, email) => {
  const r = await must(s, 'POST', '/api/v1/session', { email, password: 'correct horse battery' })
  return { headers: { Cookie: r.headers['set-cookie'].map((c) => c.split(';')[0]).join('; '), 'Sec-Fetch-Site': 'same-origin' } }
}
await must(a, 'POST', '/api/v1/setup', { email: 'sam@example.com', password: 'correct horse battery' })
const sam = await as(a, 'sam@example.com')
a.key = b.key = (await must(a, 'POST', '/api/v1/agents', { name: 'Robin' }, sam)).json.key

const make = async (s, name) => { const id = (await must(s, 'POST', '/api/v1/boards', { name, lists: ['One'] })).json.id; return { id, list: (await must(s, 'GET', '/api/v1/boards/' + id)).json.lists[0].id } }
const heard = {}, listen = (name, s, query) => { heard[name] = []; return follow(s, query, (e) => heard[name].push(e)) }
const seen = (name) => heard[name].filter((e) => e.event === 'change').map((e) => JSON.parse(e.data))
const ready = (name) => until(name + ' connects', () => heard[name].length > 0)

const home = await make(a, 'Home'), work = await make(b, 'Work')
for (const [n, s, q] of [['all a', a, ''], ['all b', b, ''], ['home a', a, '?board=' + home.id], ['home b', b, '?board=' + home.id]]) { listen(n, s, q); await ready(n) }

// Both at once, so that events of the two servers come mixed.
const N = 300
await Promise.all([a, b].map(async (s, i) => { for (let n = 0; n < N; n++) await must(s, 'POST', `/api/v1/lists/${n % 2 ? home.list : work.list}/cards`, { title: `${i}-${n}` }) }))
const check = (name, n, board) => {
  const all = seen(name), order = all.every((e, i) => i === 0 || e.seq > all[i - 1].seq)
  if (!order || all.length !== n || (board && all.some((e) => e.boardId !== board)) || heard[name].some((e) => e.event === 'reset')) throw new Error(`${name}: ${all.length} of ${n}, in order: ${order}`)
}
for (const n of ['all a', 'all b']) { await until(n, () => seen(n).length >= 2 * N); check(n, 2 * N) }
for (const n of ['home a', 'home b']) { await until(n, () => seen(n).length >= N); check(n, N, home.id) }

// A board that comes up on the other server, and what happens there right after.
const fresh = await make(b, 'New')
await must(b, 'POST', `/api/v1/lists/${fresh.list}/cards`, { title: 'First' })
await until('the new board', () => seen('all a').some((e) => e.boardId === fresh.id && e.type === 'card.created'))
// Catching up with the other server.
const from = seen('all a').at(-1).seq
await must(b, 'POST', `/api/v1/lists/${home.list}/cards`, { title: 'While away' })
listen('back', a, '?after=' + (from - 5))
await until('catching up', () => seen('back').some((e) => e.title === 'While away'))
if (seen('back')[0].seq !== from - 4) throw new Error('it started at ' + seen('back')[0].seq)
await sleep(200)
check('home a', N + 1, home.id)
console.log(`${one} and ${two}: ${seen('all a').length} events heard on both`)
await a.stop()
await b.stop()
sql(`DROP DATABASE ${db} WITH (FORCE);`)
process.exit(0)
